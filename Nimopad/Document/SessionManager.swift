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
    /// Tabs whose file couldn't be reopened (e.g. on a drive that isn't connected). They stay
    /// in the session so they come back once the file is there again (for up to 30 days).
    private(set) var unavailableTabs: [SessionTab] = []
    static let unavailableTabLifetime: TimeInterval = 30 * 24 * 3600

    /// The last write failed: unsaved text may exist only in memory. While this is true,
    /// quitting asks to save like any Mac app, and writes are retried.
    private(set) var lastWriteFailed = false
    /// After a failure every edited tab's text is written again, not only changed ones.
    private var rewriteAllSnapshots = false
    private var warnedAboutFailure = false
    private var retryTask: Task<Void, Never>?
    /// Shows a write failure (tests replace it).
    var onWriteFailure: (String) -> Void = { message in SessionManager.showWriteFailure(message) }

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

    /// Something other than text changed (save, encoding, tab order…).
    func stateDidChange() { scheduleWrite() }

    /// Only the cursor moved: saved a few seconds later (with other cursor moves), not 300 ms
    /// after every arrow key — with hundreds of tabs each write is the whole tab list.
    func selectionDidChange() {
        guard isEnabled, !isTerminating, pendingWrite == nil, pendingSelectionWrite == nil else { return }
        pendingSelectionWrite = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.selectionSaveDelay)
            guard !Task.isCancelled, let self else { return }
            self.pendingSelectionWrite = nil
            self.writeNow(synchronously: false)
        }
    }
    private var pendingSelectionWrite: Task<Void, Never>?
    static var selectionSaveDelay: Duration = .seconds(3)
    var hasPendingSelectionSave: Bool { pendingSelectionWrite != nil }
    /// The state last written to the backup copy (without cursors).
    private var lastBackedUp: SessionState?

    func documentWillClose(_ document: TextDocument) {
        guard isEnabled, !isTerminating else { return }
        dirty.remove(ObjectIdentifier(document))
        hadSnapshot[document.sessionID] = nil
        let id = document.sessionID
        ioQueue.async { [store] in store.deleteSnapshot(for: id) }
        scheduleWrite()
    }

    /// Called when the app is about to quit: write everything now and keep it. Returns
    /// false if that failed — then quitting must ask to save instead of relying on it.
    @discardableResult
    func prepareForTermination() -> Bool {
        // Only once: AppKit closes the documents while quitting, and a second write would
        // record an empty tab list.
        guard isEnabled, !isTerminating else { return true }
        guard writeNow(synchronously: true) == nil else { return false }
        isTerminating = true
        return true
    }

    private func scheduleWrite() {
        guard isEnabled, !isTerminating else { return }
        pendingWrite?.cancel()
        pendingWrite = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.pendingWrite = nil
            self?.writeNow(synchronously: false)
        }
    }

    // MARK: Writing

    /// Writes the tab list and any changed snapshots. When `synchronously`, returns the
    /// failure (nil = written); otherwise failures are reported when the write finishes.
    @discardableResult
    func writeNow(synchronously: Bool) -> String? {
        pendingWrite?.cancel()
        pendingWrite = nil
        pendingSelectionWrite?.cancel()
        pendingSelectionWrite = nil
        let documents = orderedDocuments()
        var tabs: [SessionTab] = []
        var snapshotWrites: [(UUID, String?)] = []   // nil text = delete the snapshot

        for document in documents {
            // A private tab's text is never written: an untitled one isn't kept at all, a
            // file comes back as it is on disk.
            if document.isPrivate && document.fileURL == nil {
                if hadSnapshot.removeValue(forKey: document.sessionID) == true { snapshotWrites.append((document.sessionID, nil)) }
                continue
            }
            let edited = document.isDocumentEdited && !document.isPrivate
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
                selectionLength: selection.length,
                isPinned: document.isPinned ? true : nil,
                languageID: document.languageIsManual ? document.language.id : nil,
                diskModificationDate: document.fileURL == nil ? nil : document.fileModificationDate,
                hasInvalidBytes: document.fileURL == nil ? nil : document.hadInvalidBytes))

            let key = ObjectIdentifier(document)
            if edited && (dirty.contains(key) || hadSnapshot[document.sessionID] != true || rewriteAllSnapshots) {
                snapshotWrites.append((document.sessionID, document.textStorage.string))
            } else if !edited && hadSnapshot[document.sessionID] == true {
                snapshotWrites.append((document.sessionID, nil))
            }
            hadSnapshot[document.sessionID] = edited
        }
        dirty.removeAll()
        rewriteAllSnapshots = false
        // Unavailable files stay listed (unless one has been opened again meanwhile).
        let openPaths = Set(documents.compactMap { $0.fileURL?.standardizedFileURL.path })
        unavailableTabs.removeAll { tab in tab.filePath.map { openPaths.contains(URL(fileURLWithPath: $0).standardizedFileURL.path) } ?? false }
        tabs += unavailableTabs

        let windows = WorkspaceWindowController.windowsInOrder
        let workspace = windows.first
        let folderBookmarks = workspace?.folders.compactMap(\.bookmark) ?? []
        // Windows besides the first: which tabs are in each.
        let extraWindows = windows.dropFirst().map { window in
            let bookmarks = window.folders.compactMap(\.bookmark)
            return SessionWindow(tabIDs: window.tabs.map(\.sessionID),
                                 selectedTabID: window.activeDocument?.sessionID,
                                 splitTabID: window.otherSideDocument?.sessionID,
                                 selectedTabOnRight: window.isActiveOnRight ? true : nil,
                                 folderBookmarks: bookmarks.isEmpty ? nil : bookmarks,
                                 frame: window.window.map { NSStringFromRect($0.frame) },
                                 sidebarVisible: window.isSidebarVisible ? true : nil)
        }
        let state = SessionState(tabs: tabs, selectedTabID: workspace?.activeDocument?.sessionID,
                                 folderBookmarks: folderBookmarks.isEmpty ? nil : folderBookmarks,
                                 sidebarWidth: workspace.map { Double($0.sidebarWidth) },
                                 splitTabID: workspace?.otherSideDocument?.sessionID,
                                 selectedTabOnRight: workspace?.isActiveOnRight == true ? true : nil,
                                 windows: extraWindows.isEmpty ? nil : extraWindows)
        let keep = Set(tabs.filter(\.hasSnapshot).map(\.id))
        let writes = snapshotWrites   // immutable copy for the background queue
        stateWrites += 1
        let structure = state.ignoringSelections
        let backup = structure != lastBackedUp
        lastBackedUp = structure
        let work: @Sendable () -> String? = { [store] in
            var failure: String?
            for (id, text) in writes {
                if let text {
                    do { try store.writeSnapshot(text, for: id) } catch { failure = failure ?? error.localizedDescription }
                } else {
                    store.deleteSnapshot(for: id)
                }
            }
            do { try store.saveState(state, backup: backup) } catch { failure = failure ?? error.localizedDescription }
            if failure == nil { store.pruneSnapshots(keeping: keep) }
            return failure
        }
        if synchronously {
            let failure = ioQueue.sync(execute: work)
            writeFinished(failure: failure)
            return failure
        }
        ioQueue.async { [weak self] in
            let failure = work()
            Task { @MainActor [weak self] in self?.writeFinished(failure: failure) }
        }
        return nil
    }

    /// How many times the tab list was written (for tests).
    private(set) var stateWrites = 0

    private func writeFinished(failure: String?) {
        guard let failure else {
            lastWriteFailed = false
            warnedAboutFailure = false
            return
        }
        Log.session.error("Writing the session failed: \(failure, privacy: .public)")
        lastWriteFailed = true
        rewriteAllSnapshots = true
        lastBackedUp = nil   // write the backup again too
        if !warnedAboutFailure {
            warnedAboutFailure = true
            onWriteFailure(failure)
        }
        // Try again in a while (the disk may have space again, the folder be fixed…).
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.lastWriteFailed, !self.isTerminating else { return }
            self.writeNow(synchronously: false)
        }
    }

    /// "Nimopad can't keep your unsaved text": a sheet on the workspace window.
    static func showWriteFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Nimopad can't keep your unsaved changes right now")
        alert.informativeText = String(localized: "Saving them for the next launch failed: \(message)\n\nNimopad keeps trying. Until it works, save your files yourself (⌘S); quitting will ask about unsaved changes.")
        if let window = WorkspaceWindowController.shared.window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Waits until queued background writes are done (used by tests).
    func flush() { ioQueue.sync {} }

    /// Documents in tab order (documents not yet in a tab come last).
    private func orderedDocuments() -> [TextDocument] {
        var result = WorkspaceWindowController.allTabs
        var seen = Set(result.map(ObjectIdentifier.init))
        for case let document as TextDocument in NSDocumentController.shared.documents
        where seen.insert(ObjectIdentifier(document)).inserted {
            result.append(document)
        }
        return result
    }

    // MARK: Restoring

    /// What happened while bringing the last session back (for a message at launch).
    struct RestoreReport {
        var restoredCount = 0
        /// Tabs whose file couldn't be reopened; they're kept for later.
        var unavailable: [SessionTab] = []
        var recoveredFromCorruption = false
        var restoredFromBackup = false
        var needsMessage: Bool { !unavailable.isEmpty || recoveredFromCorruption }
    }

    /// Reopens every tab of the last session. Returns how many tabs came back.
    @discardableResult
    func restore() async -> Int { await restoreSession().restoredCount }

    func restoreSession() async -> RestoreReport {
        var report = RestoreReport()
        guard isEnabled else { return report }
        let loaded = store.loadState()
        let state = loaded.state
        report.recoveredFromCorruption = loaded.recoveredFromCorruption
        report.restoredFromBackup = loaded.restoredFromBackup
        unavailableTabs = []
        // Every tab opens in the first window; tabs of other windows move there afterwards.
        let workspace = WorkspaceWindowController.firstWindow
        WorkspaceWindowController.openingTarget = workspace
        for bookmark in state.folderBookmarks ?? [] {
            // An out-of-date ("stale") bookmark still opens the folder; a fresh one is made for next time.
            if let (url, stale) = Self.resolveWithStaleness(bookmark) {
                workspace.openFolder(url, bookmark: stale ? nil : bookmark)
            }
        }
        var restored: [UUID: TextDocument] = [:]
        workspace.beginTabUpdates()   // one tab-bar update at the end, only the front tab shown
        for tab in state.tabs {
            if let document = await restore(tab) {
                restored[tab.id] = document
                if tab.isPinned == true && !document.isPinned { workspace.togglePin(document) }
                if let id = tab.languageID, let language = Language.with(id: id) { document.setLanguage(language) }
            } else if !tab.isUntitled, !tab.hasSnapshot {
                // A file that isn't there right now: keep its tab for later (30 days at most).
                var kept = tab
                kept.unavailableSince = tab.unavailableSince ?? Date()
                if Date().timeIntervalSince(kept.unavailableSince!) < Self.unavailableTabLifetime {
                    unavailableTabs.append(kept)
                    report.unavailable.append(kept)
                }
            }
        }
        if let id = state.selectedTabID, let document = restored[id] {
            workspace.activate(document)
        }
        workspace.endTabUpdates()
        WorkspaceWindowController.openingTarget = nil
        if let id = state.splitTabID, let other = restored[id] {
            workspace.restoreSplit(other: other, activeOnRight: state.selectedTabOnRight == true)
        }
        if let windows = state.windows, !windows.isEmpty {
            restoreWindows(windows, from: workspace, restored: restored)
        }
        writeNow(synchronously: false)
        report.restoredCount = restored.count
        Log.session.info("Restored \(restored.count) of \(state.tabs.count) tabs; unavailable \(report.unavailable.count); damaged list \(report.recoveredFromCorruption), from backup \(report.restoredFromBackup)")
        return report
    }

    /// Brings back the windows besides the first, each with its tabs (which were reopened in
    /// the first window).
    private func restoreWindows(_ windows: [SessionWindow], from first: WorkspaceWindowController,
                                restored: [UUID: TextDocument]) {
        for saved in windows {
            let documents = saved.tabIDs.compactMap { restored[$0] }.filter { document in first.tabs.contains { $0 === document } }
            guard !documents.isEmpty else { continue }
            let window = WorkspaceWindowController.makeWindow(near: first)
            if let frame = saved.frame.map(NSRectFromString), frame.width > 100, frame.height > 100 {
                window.window?.setFrame(frame, display: false)
            }
            for bookmark in saved.folderBookmarks ?? [] {
                if let (url, stale) = Self.resolveWithStaleness(bookmark) { window.openFolder(url, bookmark: stale ? nil : bookmark) }
            }
            if saved.sidebarVisible == true { window.setSidebarVisible(true, animated: false) }
            first.move(documents, to: window)
            if let id = saved.selectedTabID, let selected = restored[id] { window.activate(selected) }
            if let id = saved.splitTabID, let other = restored[id] {
                window.restoreSplit(other: other, activeOnRight: saved.selectedTabOnRight == true)
            }
        }
        // The first window ends up in front, as it was the one the session was opened in.
        if first.window?.isVisible == true { first.window?.makeKeyAndOrderFront(nil) }
    }

    /// Stops remembering the files that couldn't be reopened.
    func forgetUnavailableTabs() {
        unavailableTabs = []
        scheduleWrite()
    }

    /// The launch message: tabs that couldn't come back, or a damaged tab list.
    static func showReport(_ report: RestoreReport) {
        guard report.needsMessage else { return }
        let alert = NSAlert()
        var lines: [String] = []
        if report.recoveredFromCorruption {
            alert.messageText = String(localized: "Nimopad's list of open tabs was damaged")
            lines.append(report.restoredFromBackup
                ? String(localized: "Your tabs were brought back from a backup copy.")
                : String(localized: "Tabs with unsaved text were recovered; other files may need to be opened again."))
        }
        if !report.unavailable.isEmpty {
            if !report.recoveredFromCorruption {
                alert.messageText = report.unavailable.count == 1
                    ? String(localized: "A file couldn't be reopened") : String(localized: "\(report.unavailable.count) files couldn't be reopened")
            }
            let names = report.unavailable.prefix(8).map { "• " + ($0.filePath ?? $0.title) }
            lines.append(names.joined(separator: "\n") + (report.unavailable.count > 8 ? "\n…" : ""))
            lines.append(String(localized: "They may be on a drive that isn't connected. Their tabs come back when the files are available again."))
            alert.addButton(withTitle: String(localized: "OK"))
            alert.addButton(withTitle: String(localized: "Forget Them"))
        }
        alert.informativeText = lines.joined(separator: "\n\n")
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertSecondButtonReturn { SessionManager.shared.forgetUnavailableTabs() }
        }
        if let window = WorkspaceWindowController.shared.window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private func restore(_ tab: SessionTab) async -> TextDocument? {
        let snapshot = tab.hasSnapshot ? store.readSnapshot(for: tab.id) : nil

        // A saved file: reopen it (the bookmark grants sandbox access again).
        if let bookmark = tab.fileBookmark, let url = Self.resolve(bookmark) {
            let accessing = url.startAccessingSecurityScopedResource()
            if FileManager.default.fileExists(atPath: url.path),
               let document = WorkspaceWindowController.firstWindow.openFile(url, preview: false, reportErrors: false) {
                // (A stale file bookmark needs nothing more: the next session write makes a
                // fresh one from the document's URL.)
                if accessing { document.securityScopedURL = url }
                document.sessionID = tab.id
                if let snapshot {
                    document.restoreUnsavedText(snapshot)
                    // Unsaved format changes too (Convert to Encoding, Byte Order Mark, Line
                    // Endings): the file on disk still has the old ones.
                    if document.isTextTab {
                        document.lineEnding = tab.lineEnding
                        document.restoreEncoding(tab.encoding, hasBOM: tab.hasBOM)
                        if let invalid = tab.hasInvalidBytes { document.restoreInvalidBytes(invalid) }
                    }
                    // The edits were made on this version of the file. If the file changed
                    // since (git pull, another editor…), DiskChanges asks before anything is lost.
                    if let base = tab.diskModificationDate {
                        document.fileModificationDate = base
                    } else if let written = store.snapshotModificationDate(for: tab.id),
                              let disk = document.fileModificationDate, disk > written {
                        // A session from before 0.1.3 has no date: the file changed after the
                        // unsaved text was last written, so treat it as changed meanwhile.
                        document.fileModificationDate = written
                    }
                }
                document.restoreSelection(location: tab.selectionLocation, length: tab.selectionLength)
                return document
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        // An untitled tab, or a file that has gone missing but had unsaved text.
        guard tab.isUntitled || snapshot != nil else { return nil }
        let document = TextDocument()
        document.sessionID = tab.id
        document.restoredTitle = tab.isUntitled ? tab.title : String(localized: "\(tab.title) (file missing)")
        document.lineEnding = tab.lineEnding
        document.restoreEncoding(tab.encoding, hasBOM: tab.hasBOM)   // as chosen for it (Format ▸ Convert…)
        if let snapshot { document.restoreUnsavedText(snapshot) }
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        document.restoreSelection(location: tab.selectionLocation, length: tab.selectionLength)
        return document
    }

    private static func resolve(_ bookmark: Data) -> URL? { resolveWithStaleness(bookmark)?.0 }

    private static func resolveWithStaleness(_ bookmark: Data) -> (URL, Bool)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return (url, stale)
    }
}

/// Quitting never asks to save: forever tabs keep unsaved text for the next launch.
final class NimoDocumentController: NSDocumentController {
    /// Set by the app delegate when it has just tried to write the session and failed: the
    /// next review asks about each document without trying again.
    var sessionAlreadyFailed = false

    /// Normally false (forever tabs keep unsaved text). True while the session can't be
    /// written, so quitting asks to save like any Mac app.
    override var hasEditedDocuments: Bool {
        SessionManager.shared.lastWriteFailed ? super.hasEditedDocuments : false
    }

    /// Quitting (or logging out) asks the document controller to review unsaved documents
    /// — that would show "Do you want to save changes to report.sql?" for every edited
    /// file. Forever tabs keep the unsaved text instead, so: save the session and tell
    /// AppKit "all reviewed, go ahead".
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?,
                                         didReviewAllSelector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        let alreadyFailed = sessionAlreadyFailed
        sessionAlreadyFailed = false
        guard !alreadyFailed, SessionManager.shared.prepareForTermination() else {
            // The unsaved text couldn't be kept: ask about each document instead.
            super.reviewUnsavedDocuments(withAlertTitle: title, cancellable: cancellable, delegate: delegate,
                                         didReviewAllSelector: didReviewAllSelector, contextInfo: contextInfo)
            return
        }
        guard let target = delegate as AnyObject?, let selector = didReviewAllSelector,
              let implementation = target.method(for: selector) else { return }
        // - (void)documentController:(NSDocumentController *)c didReviewAll:(BOOL)flag contextInfo:(void *)info
        typealias DidReviewAll = @convention(c) (AnyObject, Selector, NSDocumentController, ObjCBool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(implementation, to: DidReviewAll.self)(target, selector, self, true, contextInfo)
    }

    /// Every file opens as text — even ones macOS thinks are something else (a TypeScript
    /// ".ts" file is "MPEG transport stream video" to macOS).
    override func typeForContents(of url: URL) throws -> String { TextDocument.typeName }

    /// File ▸ Open…: any file, or a folder (which opens in the sidebar).
    override func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = String(localized: "Choose files to open, or a folder to show in the sidebar.")
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                guard response == .OK else { return }
                WorkspaceWindowController.shared.open(panel.urls)
            }
        }
        if let window = WorkspaceWindowController.shared.window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            panel.begin(completionHandler: handle)
        }
    }

    /// Open Recent, Finder, Dock: route through the workspace.
    override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                               completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        let document = WorkspaceWindowController.shared.open(url)
        completionHandler(document, false, nil)
    }
}
