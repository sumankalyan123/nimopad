import Foundation

/// One tab as remembered between launches ("forever tabs").
public struct SessionTab: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// Title for untitled tabs ("Untitled 3"); for files, the file name at last save.
    public var title: String
    /// Security-scoped bookmark to the file, so the sandboxed app may reopen it. `nil` = untitled.
    public var fileBookmark: Data?
    /// Last known path, only for display when the bookmark can't be resolved.
    public var filePath: String?
    /// The tab had unsaved text, stored in the snapshot file `<id>.txt`.
    public var hasSnapshot: Bool
    public var encoding: TextEncoding
    public var hasBOM: Bool
    public var lineEnding: LineEnding
    /// Cursor / selection (UTF-16 offsets).
    public var selectionLocation: Int
    public var selectionLength: Int
    /// Pinned tabs stay first and can't be closed by accident. Optional so older sessions load.
    public var isPinned: Bool?
    /// Language chosen for syntax colouring (nil = detect automatically).
    public var languageID: String?

    public init(id: UUID = UUID(), title: String, fileBookmark: Data? = nil, filePath: String? = nil,
                hasSnapshot: Bool, encoding: TextEncoding = .utf8, hasBOM: Bool = false,
                lineEnding: LineEnding = .lf, selectionLocation: Int = 0, selectionLength: Int = 0,
                isPinned: Bool? = nil, languageID: String? = nil) {
        self.id = id
        self.title = title
        self.fileBookmark = fileBookmark
        self.filePath = filePath
        self.hasSnapshot = hasSnapshot
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
        self.selectionLocation = selectionLocation
        self.selectionLength = selectionLength
        self.isPinned = isPinned
        self.languageID = languageID
    }

    public var isUntitled: Bool { fileBookmark == nil }
}

/// All tabs, in order.
public struct SessionState: Codable, Sendable, Equatable {
    public var version = 1
    public var tabs: [SessionTab]
    public var selectedTabID: UUID?
    /// Security-scoped bookmarks of folders open in the sidebar. Optional so older sessions load.
    public var folderBookmarks: [Data]?
    /// Sidebar width in points (nil = default).
    public var sidebarWidth: Double?

    public init(tabs: [SessionTab] = [], selectedTabID: UUID? = nil, folderBookmarks: [Data]? = nil,
                sidebarWidth: Double? = nil) {
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.folderBookmarks = folderBookmarks
        self.sidebarWidth = sidebarWidth
    }
}

/// Reads and writes the session folder:
///
///     Session/
///       session.json          tab list (order, files, cursor, encoding…)
///       <tab-id>.txt          unsaved text of a tab (UTF-8)
///
/// Every write is atomic (temporary file + rename), so a crash mid-write never leaves a
/// half-written file. Thread-safe: holds no mutable state.
public final class SessionStore: Sendable {
    public let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("session.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// The result of loading, including whether we had to recover from damage.
    public struct LoadResult: Sendable, Equatable {
        public var state: SessionState
        /// session.json was unreadable; it was moved aside and tabs were rebuilt from snapshots.
        public var recoveredFromCorruption: Bool
    }

    // MARK: State

    public func saveState(_ state: SessionState) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
    }

    public func loadState() -> LoadResult {
        guard let data = try? Data(contentsOf: stateURL) else {
            // No session yet — but recover orphaned snapshots if any exist (e.g. a crash
            // happened before the first session.json write).
            let tabs = recoveredTabs(excluding: [])
            return LoadResult(state: SessionState(tabs: tabs), recoveredFromCorruption: false)
        }
        if let state = try? JSONDecoder().decode(SessionState.self, from: data) {
            // Snapshots the tab list doesn't know about are still user text: keep them.
            let known = Set(state.tabs.map(\.id))
            var fixed = state
            fixed.tabs = state.tabs.map { tab in
                var tab = tab
                tab.hasSnapshot = tab.hasSnapshot && snapshotExists(tab.id)
                return tab
            } + recoveredTabs(excluding: known)
            return LoadResult(state: fixed, recoveredFromCorruption: false)
        }
        // Damaged: keep a copy for inspection, rebuild from snapshots.
        let backup = directory.appendingPathComponent("session.damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: stateURL, to: backup)
        return LoadResult(state: SessionState(tabs: recoveredTabs(excluding: [])), recoveredFromCorruption: true)
    }

    // MARK: Snapshots

    public func writeSnapshot(_ text: String, for id: UUID) throws {
        try ensureDirectory()
        try Data(text.utf8).write(to: snapshotURL(id), options: .atomic)
    }

    public func readSnapshot(for id: UUID) -> String? {
        guard let data = try? Data(contentsOf: snapshotURL(id)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func deleteSnapshot(for id: UUID) {
        try? FileManager.default.removeItem(at: snapshotURL(id))
    }

    public func snapshotExists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: snapshotURL(id).path)
    }

    /// Deletes snapshot files of tabs that no longer exist, so the folder can't grow forever.
    public func pruneSnapshots(keeping ids: Set<UUID>) {
        for id in snapshotIDs() where !ids.contains(id) { deleteSnapshot(for: id) }
    }

    // MARK: Private

    private func snapshotURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).txt")
    }

    private func snapshotIDs() -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".txt") else { return nil }
            return UUID(uuidString: String(name.dropLast(4)))
        }
    }

    private func recoveredTabs(excluding known: Set<UUID>) -> [SessionTab] {
        snapshotIDs()
            .filter { !known.contains($0) }
            .sorted { $0.uuidString < $1.uuidString }
            .enumerated()
            .map { index, id in SessionTab(id: id, title: "Recovered \(index + 1)", hasSnapshot: true) }
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
