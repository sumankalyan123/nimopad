import Foundation

/// A version like "1.2.3" (missing parts count as 0, so "1.2" == "1.2.0").
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    /// nil for text that isn't a version ("", "beta", "1..2").
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" }
        let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var numbers: [Int] = []
        for piece in pieces {
            guard let number = Int(piece), number >= 0 else { return nil }
            numbers.append(number)
        }
        while numbers.count < 3 { numbers.append(0) }
        parts = numbers
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let count = max(a.parts.count, b.parts.count)
        for i in 0..<count {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// The part of a CHANGELOG.md for each version ("## 1.2.0 — 2026-12-20" headings).
public enum Changelog {
    public struct Entry: Equatable, Sendable {
        public let version: String
        public let date: String?
        /// The Markdown under the heading.
        public let notes: String
    }

    public static func entries(in markdown: String) -> [Entry] {
        var entries: [Entry] = []
        var current: (version: String, date: String?)?
        var lines: [String] = []
        func flush() {
            if let current {
                entries.append(Entry(version: current.version, date: current.date,
                                     notes: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            lines = []
        }
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                flush()
                let heading = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                // "1.2.0 — 2026-12-20", "1.2.0 - 2026-12-20", "v1.2.0 (2026-12-20)"
                let separators = CharacterSet(charactersIn: "—–(), \t")
                let words = heading.components(separatedBy: separators).filter { !$0.isEmpty && $0 != "-" }
                guard let first = words.first, AppVersion(first) != nil else { current = nil; continue }
                current = (first.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), words.dropFirst().first)
            } else if current != nil {
                lines.append(line)
            }
        }
        flush()
        return entries
    }

    /// Entries newer than `old` up to and including `new` (what someone who just updated missed).
    public static func entries(in markdown: String, after old: String, upTo new: String) -> [Entry] {
        guard let from = AppVersion(old), let to = AppVersion(new) else { return [] }
        return entries(in: markdown).filter { entry in
            guard let version = AppVersion(entry.version) else { return false }
            return version > from && version <= to
        }
    }
}
