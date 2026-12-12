import AppKit
import NimoCore

/// "Forever tabs": keeps every open tab — saved or not — on disk, and brings them all back
/// on the next launch, exactly as they were (text, order, cursor, edited state).
///
/// - Unsaved text is written ~0.3 s after typing stops, on a background queue, into the
///   app's own sandbox folder (never into your files).
/// - Quitting never asks "Save changes?" — everything is kept.
/// - Closing a tab yourself is a decision: its kept copy is deleted.
@MainActor
final class SessionManager {
    /// The app's session. Tests replace it with one that uses a temporary folder.
    static var shared = SessionManager(store: SessionStore(directory: defaultDirectory))

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nimopad/Session", isDirectory: true)
    }

    let store: SessionStore
    /// Set while the app quits: windows closing then must NOT delete kept text.
    private(set) var isTerminating = false
    /// Turned off in the unit-test host so tests never touch your real session.
    var isEnabled = true

    private let ioQueue = DispatchQueue(label: "app.nimopad.session", qos: .utility)
    private var pendingWrite: Task<Void, Never>?
    /// Documents whose text changed since their snapshot was last written.
    private var dirty = Set<ObjectIdentifier>()
    /// Whether each tab had a snapshot at the last write (to notice saves / reverts).
    private var hadSnapshot: [UUID: Bool] = [:]

    init(store: SessionStore) {
        self.store = store
    }

    /// Whether the last session has tabs to bring back.
    var hasSavedTabs: Bool { !store.loadState().state.tabs.isEmpty }

    // MARK: Change tracking

    func textDidChange(in document: TextDocument) {
        dirty.insert(ObjectIdentifier(document))
        scheduleWrite()
    }

    /// Something other than text changed (cursor, save, encoding, tab order…).
    func stateDidChange() { scheduleWrite() }

    func documentWillClose(_ document: TextDocument) {
        guard isEnabled, !isTerminating else { return }
        dirty.remove(ObjectIdentifier(document))
        hadSnapshot[document.sessionID] = nil
        let id = document.sessionID
        ioQueue.async { [store] in store.deleteSnapshot(for: id) }
        scheduleWrite()
    }

    /// Called when the app is about to quit: write everything now and keep it.
    func prepareForTermination() {
        guard isEnabled else { return }
        writeNow(synchronously: true)
        isTerminating = true
    }

    private func scheduleWrite() {
        guard isEnabled, !isTerminating else { return }
        pendingWrite?.cancel()
        pendingWrite = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.writeNow(synchronously: false)
        }
    }

    // MARK: Writing

    /// Writes the tab list and any changed snapshots.
    func writeNow(synchronously: Bool) {
        pendingWrite?.cancel()
        let documents = orderedDocuments()
        var tabs: [SessionTab] = []
        var snapshotWrites: [(UUID, String?)] = []   // nil text = delete the snapshot

        for document in documents {
            let edited = document.isDocumentEdited
            let selection = document.editorSelection
            tabs.append(SessionTab(
                id: document.sessionID,
                title: document.displayName ?? "Untitled",
                fileBookmark: document.sessionBookmark(),
                filePath: document.fileURL?.path,
                hasSnapshot: edited,
                encoding: document.encoding,
                hasBOM: document.hasBOM,
                lineEnding: document.lineEnding,
                selectionLocation: selection.location,
                selectionLength: selection.length))

            let key = ObjectIdentifier(document)
            if edited && (dirty.contains(key) || hadSnapshot[document.sessionID] != true) {
                snapshotWrites.append((document.sessionID, document.textStorage.string))
            } else if !edited && hadSnapshot[document.sessionID] == true {
                snapshotWrites.append((document.sessionID, nil))
            }
            hadSnapshot[document.sessionID] = edited
        }
        dirty.removeAll()

        let state = SessionState(tabs: tabs, selectedTabID: selectedDocument()?.sessionID)
        let keep = Set(tabs.filter(\.hasSnapshot).map(\.id))
        let writes = snapshotWrites   // immutable copy for the background queue
        let work: @Sendable () -> Void = { [store] in
            for (id, text) in writes {
                if let text { try? store.writeSnapshot(text, for: id) } else { store.deleteSnapshot(for: id) }
            }
            try? store.saveState(state)
            store.pruneSnapshots(keeping: keep)
        }
        if synchronously { ioQueue.sync(execute: work) } else { ioQueue.async(execute: work) }
    }

    /// Waits until queued background writes are done (used by tests).
    func flush() { ioQueue.sync {} }

    /// Documents in on-screen tab order.
    private func orderedDocuments() -> [TextDocument] {
        var seen = Set<ObjectIdentifier>()
        var result: [TextDocument] = []
        for window in NSApp.windows where window.windowController is EditorWindowController {
            for tab in window.tabGroup?.windows ?? [window] {
                guard let document = tab.windowController?.document as? TextDocument,
                      seen.insert(ObjectIdentifier(document)).inserted else { continue }
                result.append(document)
            }
        }
        // Documents whose window isn't up yet still count.
        for case let document as TextDocument in NSDocumentController.shared.documents
        where seen.insert(ObjectIdentifier(document)).inserted {
            result.append(document)
        }
        return result
    }

    private func selectedDocument() -> TextDocument? {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController?.document as? TextDocument
    }

    // MARK: Restoring

    /// Reopens every tab of the last session. Returns how many tabs came back.
    @discardableResult
    func restore() async -> Int {
        guard isEnabled else { return 0 }
        let state = store.loadState().state
        var restored: [UUID: TextDocument] = [:]
        for tab in state.tabs {
            if let document = await restore(tab) { restored[tab.id] = document }
        }
        if let id = state.selectedTabID, let window = restored[id]?.windowControllers.first?.window {
            window.makeKeyAndOrderFront(nil)
        }
        writeNow(synchronously: false)
        return restored.count
    }

    private func restore(_ tab: SessionTab) async -> TextDocument? {
        let snapshot = tab.hasSnapshot ? store.readSnapshot(for: tab.id) : nil

        // A saved file: reopen it (the bookmark grants sandbox access again).
        if let bookmark = tab.fileBookmark, let url = Self.resolve(bookmark) {
            _ = url.startAccessingSecurityScopedResource()
            if let (opened, _) = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true),
               let document = opened as? TextDocument {
                document.sessionID = tab.id
                if let snapshot { document.restoreUnsavedText(snapshot) }
                document.restoreSelection(location: tab.selectionLocation, length: tab.selectionLength)
                return document
            }
            url.stopAccessingSecurityScopedResource()
        }

        // An untitled tab, or a file that has gone missing but had unsaved text.
        guard tab.isUntitled || snapshot != nil else { return nil }
        let document = TextDocument()
        document.sessionID = tab.id
        document.restoredTitle = tab.isUntitled ? tab.title : "\(tab.title) (file missing)"
        document.lineEnding = tab.lineEnding
        if let snapshot { document.restoreUnsavedText(snapshot) }
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        document.restoreSelection(location: tab.selectionLocation, length: tab.selectionLength)
        return document
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

/// Quitting never asks to save: forever tabs keep unsaved text for the next launch.
final class NimoDocumentController: NSDocumentController {
    override var hasEditedDocuments: Bool { false }
}
