import CryptoKit
import Foundation

/// One remembered version of a file or tab.
public struct HistoryVersion: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// The file as it was when Nimopad opened it.
        case opened
        /// The text as it was saved.
        case saved
        /// Unsaved text, kept every few minutes while you edit.
        case snapshot
        /// The text just before an older version was restored (so a restore can be undone later).
        case beforeRestore
    }

    /// Unique within its item; also the stored file's name.
    public var id: String
    public var date: Date
    public var kind: Kind
    /// Length in UTF-16 units (what NSString counts), for showing the size.
    public var length: Int
    /// SHA-256 of the UTF-8 text: identical versions are stored once.
    public var hash: String

    public init(id: String, date: Date, kind: Kind, length: Int, hash: String) {
        self.id = id
        self.date = date
        self.kind = kind
        self.length = length
        self.hash = hash
    }
}

/// Versions of files and tabs, kept on this Mac ("version history"):
///
///     History/
///       <item>/                 one folder per file or tab (a hash of its key)
///         index.json            the key, a title and the list of versions
///         <version-id>.lzfse    each version's text, compressed
///
/// Old versions are thinned out like Time Machine does: every version from the last hour,
/// then one per 10 minutes for a day, one a day for a month, one a week for three months.
/// Everything is written atomically. The store holds no state: callers write from one queue.
public final class HistoryStore: Sendable {
    public let directory: URL
    /// The whole history stays under this size: the oldest versions go first.
    public let maxTotalBytes: Int
    /// Texts longer than this (UTF-16 units) aren't kept.
    public static let maxTextLength = 5_000_000
    public static let maxVersionsPerItem = 200

    public init(directory: URL, maxTotalBytes: Int = 512 * 1024 * 1024) {
        self.directory = directory
        self.maxTotalBytes = maxTotalBytes
    }

    /// The key of a saved file (its standardized path).
    public static func key(forFileAt url: URL) -> String { "file:" + url.standardizedFileURL.path }
    /// The key of an untitled tab.
    public static func key(forTab id: UUID) -> String { "tab:" + id.uuidString }

    // MARK: Writing

    /// Keeps `text` as a new version, unless it's the same as the newest one (nil then).
    @discardableResult
    public func record(_ text: String, key: String, title: String, kind: HistoryVersion.Kind,
                       date: Date = Date()) throws -> HistoryVersion? {
        let length = (text as NSString).length
        guard length <= Self.maxTextLength else { return nil }
        let data = Data(text.utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var index = loadIndex(key) ?? Index(key: key, title: title, versions: [])
        index.title = title
        if index.versions.last?.hash == hash {
            try saveIndex(index)            // the title may have changed
            return nil
        }
        var id = "\(Int64((date.timeIntervalSince1970 * 1000).rounded()))-\(kind.rawValue)"
        while index.versions.contains(where: { $0.id == id }) { id += "+" }
        let folder = folderURL(key)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let compressed = try (data as NSData).compressed(using: .lzfse) as Data
        try compressed.write(to: folder.appendingPathComponent(id + ".lzfse"), options: .atomic)
        let version = HistoryVersion(id: id, date: date, kind: kind, length: length, hash: hash)
        index.versions.append(version)
        index.versions.sort { $0.date < $1.date }
        let kept = Self.thinned(index.versions, now: date)
        for gone in index.versions where !kept.contains(gone) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(gone.id + ".lzfse"))
        }
        index.versions = kept
        try saveIndex(index)
        return version
    }

    /// Forgets every version of one item.
    public func removeAll(key: String) {
        try? FileManager.default.removeItem(at: folderURL(key))
    }

    /// Removes the oldest versions (of any item) until the history fits in `maxTotalBytes`.
    public func trimToSize() {
        var all: [(key: String, version: HistoryVersion, bytes: Int)] = []
        var total = 0
        for item in items() {
            for version in versions(key: item.key) {
                let url = folderURL(item.key).appendingPathComponent(version.id + ".lzfse")
                let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                all.append((item.key, version, bytes))
                total += bytes
            }
        }
        guard total > maxTotalBytes else { return }
        var removals: [String: Set<String>] = [:]
        for entry in all.sorted(by: { $0.version.date < $1.version.date }) where total > maxTotalBytes {
            removals[entry.key, default: []].insert(entry.version.id)
            total -= entry.bytes
        }
        for (key, ids) in removals {
            guard var index = loadIndex(key) else { continue }
            for id in ids { try? FileManager.default.removeItem(at: folderURL(key).appendingPathComponent(id + ".lzfse")) }
            index.versions.removeAll { ids.contains($0.id) }
            if index.versions.isEmpty { removeAll(key: key) } else { try? saveIndex(index) }
        }
    }

    // MARK: Reading

    /// Versions of one item, oldest first.
    public func versions(key: String) -> [HistoryVersion] {
        loadIndex(key)?.versions ?? []
    }

    public func text(of version: HistoryVersion, key: String) -> String? {
        let url = folderURL(key).appendingPathComponent(version.id + ".lzfse")
        guard let data = try? Data(contentsOf: url),
              let plain = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    /// Every item with history: its key, title and newest version's date.
    public func items() -> [(key: String, title: String, latest: Date)] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
                  let index = try? JSONDecoder().decode(Index.self, from: data),
                  let latest = index.versions.last?.date else { return nil }
            return (index.key, index.title, latest)
        }
    }

    // MARK: Thinning

    /// Which versions to keep (oldest first): all from the last hour, then the newest in
    /// each 10-minute slot for a day, each day for 30 days, each week for 90 days; nothing
    /// older. The newest version is always kept, and at most `maxVersionsPerItem`.
    public static func thinned(_ versions: [HistoryVersion], now: Date) -> [HistoryVersion] {
        let sorted = versions.sorted { $0.date < $1.date }
        guard let newest = sorted.last else { return [] }
        var keptBySlot: [String: HistoryVersion] = [:]
        var recent: [HistoryVersion] = []
        for version in sorted {
            let age = now.timeIntervalSince(version.date)
            let seconds = version.date.timeIntervalSince1970
            let slot: String
            switch age {
            case ..<3600: recent.append(version); continue
            case ..<86_400: slot = "m\(Int(seconds / 600))"
            case ..<(30 * 86_400): slot = "d\(Int(seconds / 86_400))"
            case ..<(90 * 86_400): slot = "w\(Int(seconds / (7 * 86_400)))"
            default: continue
            }
            keptBySlot[slot] = version          // sorted, so the newest in the slot wins
        }
        var kept = (Array(keptBySlot.values) + recent).sorted { $0.date < $1.date }
        if !kept.contains(newest) { kept.append(newest) }
        if kept.count > maxVersionsPerItem { kept.removeFirst(kept.count - maxVersionsPerItem) }
        return kept
    }

    // MARK: Files that shouldn't be kept

    /// File names that usually hold passwords or keys (.env, private keys, …): their
    /// versions are never copied into the history.
    public static func isSensitiveFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == ".env" || lower.hasPrefix(".env.") || lower.hasSuffix(".env") { return true }
        if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: { lower.hasPrefix($0) }) { return true }
        if [".netrc", ".npmrc", ".pypirc", "credentials", ".git-credentials", ".htpasswd"].contains(lower) { return true }
        return [".pem", ".key", ".p12", ".pfx", ".keystore", ".jks", ".kdbx", ".asc", ".gpg"].contains { lower.hasSuffix($0) }
    }

    // MARK: Private

    private struct Index: Codable {
        var key: String
        var title: String
        var versions: [HistoryVersion]
    }

    private func folderURL(_ key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name, isDirectory: true)
    }

    private func loadIndex(_ key: String) -> Index? {
        guard let data = try? Data(contentsOf: folderURL(key).appendingPathComponent("index.json")),
              let index = try? JSONDecoder().decode(Index.self, from: data), index.key == key else { return nil }
        return index
    }

    private func saveIndex(_ index: Index) throws {
        let folder = folderURL(index.key)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(index).write(to: folder.appendingPathComponent("index.json"), options: .atomic)
    }
}
