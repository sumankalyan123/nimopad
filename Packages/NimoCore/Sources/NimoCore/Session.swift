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
    /// The modification date of the file version the unsaved text was based on. If the file
    /// on disk is different when the tab comes back, it changed while Nimopad was closed.
    public var diskModificationDate: Date?
    /// Set when the file couldn't be reopened (e.g. on a drive that isn't connected): the tab
    /// is kept in the list so it comes back once the file is available again.
    public var unavailableSince: Date?
    /// The file has bytes that aren't valid in `encoding` and the user hasn't converted it yet
    /// (Save stays blocked). nil in sessions from before 0.1.5: decided by reading the file.
    public var hasInvalidBytes: Bool?

    public init(id: UUID = UUID(), title: String, fileBookmark: Data? = nil, filePath: String? = nil,
                hasSnapshot: Bool, encoding: TextEncoding = .utf8, hasBOM: Bool = false,
                lineEnding: LineEnding = .lf, selectionLocation: Int = 0, selectionLength: Int = 0,
                isPinned: Bool? = nil, languageID: String? = nil, diskModificationDate: Date? = nil,
                unavailableSince: Date? = nil, hasInvalidBytes: Bool? = nil) {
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
        self.diskModificationDate = diskModificationDate
        self.unavailableSince = unavailableSince
        self.hasInvalidBytes = hasInvalidBytes
    }

    public var isUntitled: Bool { fileBookmark == nil }
}

extension SessionState {
    /// The same state without cursor positions: what matters for the backup copy.
    public var ignoringSelections: SessionState {
        var copy = self
        for index in copy.tabs.indices {
            copy.tabs[index].selectionLocation = 0
            copy.tabs[index].selectionLength = 0
        }
        return copy
    }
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
    /// Split view: the tab on the side without the focus (nil = not split).
    public var splitTabID: UUID?
    /// Split view: the selected tab is on the right side (nil = left).
    public var selectedTabOnRight: Bool?
    /// Windows besides the first, with the tabs that are in them. `tabs` still lists every
    /// tab, so a version without more windows brings them all back in one.
    public var windows: [SessionWindow]?

    public init(tabs: [SessionTab] = [], selectedTabID: UUID? = nil, folderBookmarks: [Data]? = nil,
                sidebarWidth: Double? = nil, splitTabID: UUID? = nil, selectedTabOnRight: Bool? = nil,
                windows: [SessionWindow]? = nil) {
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.folderBookmarks = folderBookmarks
        self.sidebarWidth = sidebarWidth
        self.splitTabID = splitTabID
        self.selectedTabOnRight = selectedTabOnRight
        self.windows = windows
    }
}

/// A window besides the first: which tabs are in it, and how it looked.
public struct SessionWindow: Codable, Sendable, Equatable {
    /// Its tabs, in order (ids of entries in `SessionState.tabs`).
    public var tabIDs: [UUID]
    public var selectedTabID: UUID?
    public var splitTabID: UUID?
    public var selectedTabOnRight: Bool?
    public var folderBookmarks: [Data]?
    /// The window's frame (`NSStringFromRect`), nil = placed beside the first window.
    public var frame: String?
    public var sidebarVisible: Bool?

    public init(tabIDs: [UUID], selectedTabID: UUID? = nil, splitTabID: UUID? = nil, selectedTabOnRight: Bool? = nil,
                folderBookmarks: [Data]? = nil, frame: String? = nil, sidebarVisible: Bool? = nil) {
        self.tabIDs = tabIDs
        self.selectedTabID = selectedTabID
        self.splitTabID = splitTabID
        self.selectedTabOnRight = selectedTabOnRight
        self.folderBookmarks = folderBookmarks
        self.frame = frame
        self.sidebarVisible = sidebarVisible
    }
}

/// Reads and writes the session folder:
///
///     Session/
///       session.json          tab list (order, files, cursor, encoding…)
///       session.backup.json   a second copy, used if session.json is ever damaged
///       <tab-id>.txt          unsaved text of a tab (UTF-8)
///
/// Every write is atomic (temporary file + rename), so a crash mid-write never leaves a
/// half-written file. Thread-safe: holds no mutable state.
public final class SessionStore: Sendable {
    public let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("session.json") }
    private var backupURL: URL { directory.appendingPathComponent("session.backup.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// The result of loading, including whether we had to recover from damage.
    public struct LoadResult: Sendable, Equatable {
        public var state: SessionState
        /// session.json was unreadable; it was moved aside and tabs were rebuilt from snapshots.
        public var recoveredFromCorruption: Bool
        /// …and the tab list came back from the backup copy.
        public var restoredFromBackup = false
    }

    // MARK: State

    /// Writes the tab list, and the backup copy too unless `backup` is false (when only
    /// cursor positions changed, the backup can stay a little behind).
    public func saveState(_ state: SessionState, backup: Bool = true) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: stateURL, options: .atomic)
        if backup { try data.write(to: backupURL, options: .atomic) }
    }

    public func loadState() -> LoadResult {
        guard let data = try? Data(contentsOf: stateURL) else {
            // No session.json: the backup if there is one; otherwise recover orphaned
            // snapshots if any exist (e.g. a crash happened before the first write).
            if let backup = decodedBackup() { return LoadResult(state: checked(backup), recoveredFromCorruption: false) }
            let tabs = recoveredTabs(excluding: [])
            return LoadResult(state: SessionState(tabs: tabs), recoveredFromCorruption: false)
        }
        if let state = try? JSONDecoder().decode(SessionState.self, from: data) {
            return LoadResult(state: checked(state), recoveredFromCorruption: false)
        }
        // Damaged: keep a copy for inspection, then use the backup copy, or rebuild from snapshots.
        let damaged = directory.appendingPathComponent("session.damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: stateURL, to: damaged)
        if let backup = decodedBackup() {
            return LoadResult(state: checked(backup), recoveredFromCorruption: true, restoredFromBackup: true)
        }
        return LoadResult(state: SessionState(tabs: recoveredTabs(excluding: [])), recoveredFromCorruption: true)
    }

    private func decodedBackup() -> SessionState? {
        guard let data = try? Data(contentsOf: backupURL) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: data)
    }

    /// Drops snapshot flags whose file is gone, and adds snapshots the tab list doesn't
    /// know about (they're still user text).
    private func checked(_ state: SessionState) -> SessionState {
        let known = Set(state.tabs.map(\.id))
        var fixed = state
        fixed.tabs = state.tabs.map { tab in
            var tab = tab
            tab.hasSnapshot = tab.hasSnapshot && snapshotExists(tab.id)
            return tab
        } + recoveredTabs(excluding: known)
        return fixed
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

    /// When the tab's unsaved text was last written.
    public func snapshotModificationDate(for id: UUID) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: snapshotURL(id).path))?[.modificationDate] as? Date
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
