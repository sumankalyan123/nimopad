import AppKit
import NimoCore

/// Nimopad's single window: sidebar (Open Tabs + folders) on the left, a horizontal tab
/// bar on top, the editor, and the status bar. Nimopad manages its own tabs here.
///
/// Tabs: pinned tabs first (they survive ⌘W and "Close Other Tabs"); at most one
/// *preview* tab (opened by a single click in the folder tree, shown in italics) that the
/// next single click replaces — editing it or double-clicking makes it a normal tab.
@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    static let shared = WorkspaceWindowController()
    /// `.shared` once it exists (nil while it's being built — code that may run during
    /// its creation must use this, or it deadlocks).
    private(set) static weak var sharedIfCreated: WorkspaceWindowController?

    let sidebar = SidebarViewController()
    let content = WorkspaceContentViewController()
    private let splitViewController = NSSplitViewController()
    private var sidebarItem: NSSplitViewItem!
    /// The start screen shows folders only while the sidebar can't (it's hidden).
    private var sidebarCollapseObservation: NSKeyValueObservation?

    private(set) var tabs: [TextDocument] = []
    private(set) weak var activeDocument: TextDocument?
    private(set) weak var previewDocument: TextDocument?
    private(set) var folders: [WorkspaceFolder] = []
    /// The next document added becomes the preview tab (set by single-click opens).
    private var openNextAsPreview = false
    /// While the app quits, closing documents must not create a fresh empty tab.
    var isTerminating = false

    // Batches: opening, restoring or closing many tabs updates the tab bar and sidebar once
    // at the end, and only the tab that ends up in front is shown (and laid out).
    private var batchDepth = 0
    private var needsTabReload = false
    private var pendingActivation: TextDocument?
    var isBatching: Bool { batchDepth > 0 }

    func beginTabUpdates() { batchDepth += 1 }

    func endTabUpdates() {
        batchDepth = max(0, batchDepth - 1)
        guard batchDepth == 0 else { return }
        if let document = pendingActivation, tabs.contains(where: { $0 === document }) {
            pendingActivation = nil
            activate(document)   // also reloads
        } else {
            pendingActivation = nil
            if activeDocument == nil, let first = tabs.first { activate(first) }
            else if needsTabReload { reloadTabs() }
        }
        needsTabReload = false
        updateWindowTitle()
    }

    /// Runs `body` as one batch.
    func performTabUpdates(_ body: () -> Void) {
        beginTabUpdates()
        defer { endTabUpdates() }
        body()
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 560, height: 320)
        // Modern single-window look: no title strip — the sidebar runs to the top behind
        // the traffic lights and the tabs sit in the title bar row (like Xcode / Safari).
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed      // Nimopad draws its own tabs
        window.isRestorable = false           // forever tabs restore the workspace instead
        window.title = String(localized: "Nimopad")
        super.init(window: window)
        window.delegate = self

        // Our own split view, so the line between sidebar and editor is the theme's.
        splitViewController.splitView = WorkspaceSplitView()
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarCollapseObservation = sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
            Task { @MainActor in self?.content.refreshWelcomeIfShowing() }
        }
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 460
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 320
        contentItem.titlebarSeparatorStyle = .none
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(contentItem)
        splitViewController.splitView.autosaveName = "NimopadWorkspaceSplit"
        window.contentViewController = splitViewController
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.setFrameAutosaveName("NimopadWorkspace")
        if window.frame.origin == .zero { window.center() }

        sidebar.workspace = self
        content.tabBar.workspace = self
        content.findPanel.workspace = self
        content.onTabBarLayout = { [weak self] bottom, height, inTitleBar in
            self?.sidebar.alignWithTabBar(bottom: bottom, height: height, inTitleBar: inTitleBar)
        }

        Self.sharedIfCreated = self
    }

    /// Toolbar buttons that depend on the focused view (Save, Undo…) are re-checked as
    /// things change, like AppKit does for menu items.
    func windowDidUpdate(_ notification: Notification) {
        content.toolStrip.refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    var sidebarWidth: CGFloat { sidebar.view.frame.width }
    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }

    // MARK: Tabs

    /// Adds a document as a tab (called from TextDocument.makeWindowControllers).
    func add(_ document: TextDocument) {
        let preview = openNextAsPreview
        openNextAsPreview = false
        guard !tabs.contains(where: { $0 === document }) else { return }

        if preview, let old = previewDocument, old !== document, let index = tabs.firstIndex(where: { $0 === old }) {
            // Replace the old preview tab in place (unless it was edited — then it stays).
            if !old.isDocumentEdited {
                tabs[index] = document
                previewDocument = document
                old.close()
                reloadTabs()
                HistoryManager.shared.documentOpened(document)
        CommandLineBridge.shared.documentOpened(document)
                return
            }
            previewDocument = nil
        }
        if document.isPinned {
            tabs.insert(document, at: tabs.lastIndex(where: { $0.isPinned }).map { $0 + 1 } ?? 0)
        } else {
            tabs.append(document)
        }
        if preview { previewDocument = document }
        reloadTabs()
        HistoryManager.shared.documentOpened(document)
        CommandLineBridge.shared.documentOpened(document)
    }

    // MARK: Reopen Closed Tab (⇧⌘T)

    /// Files whose tabs were closed, most recent last.
    struct ClosedTab {
        let url: URL
        let index: Int
        let isPinned: Bool
    }
    private(set) var recentlyClosed: [ClosedTab] = []
    func forgetClosedTabs() { recentlyClosed = [] }
    private var replacingTab = false

    /// File ▸ Reopen Closed Tab: the last closed file comes back where its tab was. (A file
    /// that's gone since is skipped.)
    @objc func reopenClosedTab(_ sender: Any?) {
        while let closed = recentlyClosed.popLast() {
            guard FileManager.default.fileExists(atPath: closed.url.path) else { continue }
            if let open = openDocument(for: closed.url) { show(open); return }
            guard let document = openFile(closed.url, preview: false, reportErrors: true) else { return }
            if closed.isPinned, !document.isPinned { togglePin(document) }
            if let current = tabs.firstIndex(where: { $0 === document }), !document.isPinned {
                tabs.remove(at: current)
                let firstUnpinned = tabs.firstIndex { !$0.isPinned } ?? tabs.count
                tabs.insert(document, at: min(max(closed.index, firstUnpinned), tabs.count))
                reloadTabs()
            }
            return
        }
        NSSound.beep()
    }

    /// Puts `new` in `old`'s place (same position and pin), then closes `old`.
    func replaceTab(_ old: TextDocument, with new: TextDocument) {
        new.isPinned = old.isPinned
        NSDocumentController.shared.addDocument(new)
        new.makeWindowControllers()
        if let newIndex = tabs.firstIndex(where: { $0 === new }), let oldIndex = tabs.firstIndex(where: { $0 === old }) {
            tabs.remove(at: newIndex)
            tabs.insert(new, at: min(oldIndex, tabs.count))
        }
        replacingTab = true
        old.close()
        replacingTab = false
        show(new)
    }

    /// Shows the window with the welcome screen (no tabs open).
    func showWelcome() {
        showWindow(nil)
        if tabs.isEmpty { content.show(editor: nil) }
        updateWindowTitle()
    }

    /// Shows the window and makes `document` the visible tab.
    func show(_ document: TextDocument) {
        if !tabs.contains(where: { $0 === document }) { add(document) }
        showWindow(nil)
        activate(document)
    }

    func activate(_ document: TextDocument) {
        guard tabs.contains(where: { $0 === document }), let editor = document.editor else { return }
        if isBatching { pendingActivation = document; return }
        let previous = activeDocument
        if activeDocument !== document {
            activeDocument?.editor?.statusBar = nil
            content.show(editor: editor)
            activeDocument = document
            editor.statusBar = content.statusBar
            editor.didBecomeActive()
        }
        window?.makeFirstResponder(editor.focusView)
        updateWindowTitle()
        if needsTabReload || isTerminating || previous === document {
            reloadTabs()
        } else {
            // The tabs themselves are the same: restyle the two that changed.
            content.tabBar.updateActive(document, preview: previewDocument)
            sidebar.activeTabChanged(from: previous)
            content.toolStrip.refresh()
            window?.isDocumentEdited = document.isDocumentEdited
        }
        SessionManager.shared.stateDidChange()
    }

    /// Removes a closed document's tab (called from TextDocument.close).
    func remove(_ document: TextDocument) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        if !isTerminating, !replacingTab, let url = document.fileURL {
            recentlyClosed.append(ClosedTab(url: url, index: index, isPinned: document.isPinned))
            if recentlyClosed.count > 30 { recentlyClosed.removeFirst() }
        }
        tabs.remove(at: index)
        // The tab bar and sidebar still show the closed tab: the next activation must rebuild
        // them, not just restyle two rows (the sidebar would ask for a row that's gone).
        needsTabReload = true
        if previewDocument === document { previewDocument = nil }
        if pendingActivation === document { pendingActivation = nil }
        if isTerminating { return }   // quitting: nothing to redraw
        if activeDocument === document {
            document.editor?.statusBar = nil
            activeDocument = nil
            if tabs.isEmpty {
                content.show(editor: nil)   // the welcome screen
            } else {
                activate(tabs[min(index, tabs.count - 1)])
            }
        }
        updateWindowTitle()
        if needsTabReload { reloadTabs() }   // (activating another tab already did)
    }

    /// Asks to save if needed, then closes the tab. Pinned tabs are only closed when `force`.
    func close(_ document: TextDocument, force: Bool = false) {
        if document.isPinned && !force { NSSound.beep(); return }
        document.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if shouldClose { document.close() }
    }

    func closeOthers(than keep: TextDocument) {
        activate(keep)
        closeMany(tabs.filter { $0 !== keep && !$0.isPinned })
    }

    func closeToTheRight(of document: TextDocument) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        closeMany(tabs[(index + 1)...].filter { !$0.isPinned })
    }

    /// Unedited tabs close at once (one batch); edited ones then ask, one at a time.
    private func closeMany(_ documents: [TextDocument]) {
        performTabUpdates {
            for document in documents where !document.isDocumentEdited { document.close() }
        }
        closeInTurn(documents.filter(\.isDocumentEdited))
    }

    /// Closes tabs one after another: an edited one asks first, and the next waits for the
    /// answer (one sheet at a time). Cancel stops there and keeps the rest open.
    private func closeInTurn(_ documents: [TextDocument]) {
        guard let document = documents.first else { return }
        let rest = Array(documents.dropFirst())
        guard tabs.contains(where: { $0 === document }) else { closeInTurn(rest); return }
        let continuation = Continuation { [weak self] closed in
            if closed { self?.closeInTurn(rest) }
        }
        document.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldCloseInTurn:contextInfo:)),
                          contextInfo: Unmanaged.passRetained(continuation).toOpaque())
    }

    @objc private func document(_ document: NSDocument, shouldCloseInTurn shouldClose: Bool,
                                contextInfo: UnsafeMutableRawPointer?) {
        if shouldClose { document.close() }
        guard let contextInfo else { return }
        let continuation = Unmanaged<Continuation>.fromOpaque(contextInfo).takeRetainedValue()
        DispatchQueue.main.async { continuation.run(shouldClose) }   // after this sheet is gone
    }

    /// A callback passed through AppKit's `contextInfo` pointer.
    private final class Continuation {
        let run: (Bool) -> Void
        init(_ run: @escaping (Bool) -> Void) { self.run = run }
    }

    func togglePin(_ document: TextDocument) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        tabs.remove(at: index)
        document.isPinned.toggle()
        if previewDocument === document { previewDocument = nil }
        let pinnedCount = tabs.filter(\.isPinned).count
        tabs.insert(document, at: pinnedCount)   // pinned: end of pinned group; unpinned: first unpinned
        reloadTabs()
        SessionManager.shared.stateDidChange()
    }

    /// Moves a tab to a new position (drag in the tab bar), keeping pinned tabs first.
    func move(_ document: TextDocument, to newIndex: Int) {
        guard let index = tabs.firstIndex(where: { $0 === document }) else { return }
        tabs.remove(at: index)
        let pinnedCount = tabs.filter(\.isPinned).count
        let bounded = document.isPinned ? min(max(0, newIndex), pinnedCount) : min(max(pinnedCount, newIndex), tabs.count)
        tabs.insert(document, at: bounded)
        reloadTabs()
        SessionManager.shared.stateDidChange()
    }

    /// A preview tab becomes a normal tab.
    func makePermanent(_ document: TextDocument) {
        guard previewDocument === document else { return }
        previewDocument = nil
        reloadTabs()
    }

    /// Typing in a preview tab keeps it.
    func documentDidEdit(_ document: TextDocument) {
        if previewDocument === document { makePermanent(document) }
    }

    func isPreview(_ document: TextDocument) -> Bool { previewDocument === document }

    func reloadTabs() {
        if isBatching || isTerminating { needsTabReload = true; return }
        needsTabReload = false
        content.tabBar.reload(tabs: tabs, active: activeDocument, preview: previewDocument)
        sidebar.reloadOpenTabs()
        content.toolStrip.refresh()
        if let active = activeDocument { window?.isDocumentEdited = active.isDocumentEdited }
    }

    private func updateWindowTitle() {
        guard let window else { return }
        guard let document = activeDocument else {
            window.title = String(localized: "Nimopad")
            window.subtitle = ""
            window.representedURL = nil
            return
        }
        window.title = document.displayName ?? "Nimopad"
        window.representedURL = document.fileURL
        window.subtitle = folders.first(where: { folder in document.fileURL?.path.hasPrefix(folder.url.path + "/") == true })?.url.lastPathComponent ?? ""
        window.isDocumentEdited = document.isDocumentEdited
    }

    /// Something about a document changed (title, edited state, pin…).
    func documentStateDidChange(_ document: TextDocument) {
        if document === activeDocument { updateWindowTitle() }
        reloadTabs()
    }

    // MARK: Opening files and folders

    /// Opens a file as a text tab. A single click in the folder tree passes `preview: true`.
    /// Opens a file as a tab, or a folder in the sidebar.
    /// Several files or folders at once (Finder, the Dock, Open…).
    func open(_ urls: [URL]) {
        performTabUpdates { for url in urls { open(url) } }
    }

    @discardableResult
    func open(_ url: URL) -> TextDocument? {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            openFolder(url)
            showWindow(nil)
            showSidebar()
            return nil
        }
        return openFile(url)
    }

    /// The open document for a file, if any. (AppKit's `document(for:)` compares the URL with
    /// every open document through the file system: with hundreds of tabs, opening files
    /// took seconds.)
    func openDocument(for url: URL) -> TextDocument? {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
        let key = TextDocument.pathKey(for: url)
        if let match = documents.first(where: { $0.pathKey == key }) { return match }
        // The same file spelled differently (a case-insensitive disk): compare the files.
        let lowered = key.lowercased()
        let candidates = documents.filter { $0.pathKey?.lowercased() == lowered }
        guard !candidates.isEmpty,
              let id = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier else { return nil }
        return candidates.first { document in
            guard let other = (try? document.fileURL?.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier else { return false }
            return other.isEqual(id)
        }
    }

    /// Opens the file with its preview showing (Markdown, a CSV table, a JSON tree, an SVG).
    @discardableResult
    func openWithPreview(_ url: URL) -> TextDocument? {
        let document = openFile(url, preview: false)
        if let editor = document?.editor, editor.previewKind != nil, !editor.isShowingPreview { editor.setPreviewVisible(true) }
        return document
    }

    @discardableResult
    func openFile(_ url: URL, preview: Bool = false, reportErrors: Bool = true) -> TextDocument? {
        if let existing = openDocument(for: url) {
            if !preview { makePermanent(existing) }
            show(existing)
            return existing
        }
        do {
            let document = try NSDocumentController.shared.makeDocument(withContentsOf: url, ofType: TextDocument.typeName)
            guard let text = document as? TextDocument else { return nil }
            openNextAsPreview = preview
            NSDocumentController.shared.addDocument(text)
            text.makeWindowControllers()
            text.showWindows()
            NSDocumentController.shared.noteNewRecentDocument(text)
            return text
        } catch {
            openNextAsPreview = false
            Log.files.error("Couldn't open \(url.path, privacy: .private): \(error.localizedDescription, privacy: .public)")
            if reportErrors { presentError(error) }
            return nil
        }
    }

    /// Adds a folder to the sidebar. `bookmark` is the saved permission from a previous launch.
    @discardableResult
    func openFolder(_ url: URL, bookmark: Data? = nil) -> WorkspaceFolder? {
        if let existing = folders.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            sidebar.reveal(existing.root)
            return existing
        }
        let folder = WorkspaceFolder(url: url, bookmark: bookmark)
        folders.append(folder)
        sidebar.reloadFolders(expanding: folder.root)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        updateWindowTitle()
        content.refreshWelcomeIfShowing()
        SessionManager.shared.stateDidChange()
        return folder
    }

    func closeFolder(_ folder: WorkspaceFolder) {
        folders.removeAll { $0 === folder }
        folder.stopAccessing()
        sidebar.reloadFolders(expanding: nil)
        updateWindowTitle()
        content.refreshWelcomeIfShowing()
        SessionManager.shared.stateDidChange()
    }

    // MARK: Menu actions

    /// File ▸ Open Folder… (⇧⌘O)
    @objc func openFolderPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open Folder"
        panel.message = "Choose a folder to show in the sidebar."
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK else { return }
                for url in panel.urls { self?.openFolder(url) }
                self?.showSidebar()
            }
        }
    }

    /// File ▸ Close Tab (⌘W)
    /// ⌘W closes the tab. With no tabs it does nothing (it used to close the window, which
    /// quits Nimopad); the window's close button still quits.
    @objc func closeTab(_ sender: Any?) {
        guard let document = activeDocument else { return }
        close(document)
    }

    @objc func closeOtherTabs(_ sender: Any?) {
        if let document = activeDocument { closeOthers(than: document) }
    }

    @objc func togglePinTab(_ sender: Any?) {
        if let document = activeDocument { togglePin(document) }
    }

    /// File ▸ Private Tab: the tab's text is never written to disk by Nimopad.
    @objc func togglePrivateTab(_ sender: Any?) {
        guard let document = activeDocument else { return }
        document.isPrivate.toggle()
        if document.isPrivate { document.editor?.hideSecretsNotice() }
    }

    /// File ▸ Version History… (⌥⌘Y).
    @objc func showVersionHistory(_ sender: Any?) {
        HistoryWindowController.shared.show(for: activeDocument)
    }

    @objc func selectNextTab(_ sender: Any?) { cycle(by: 1) }
    @objc func selectPreviousTab(_ sender: Any?) { cycle(by: -1) }

    /// ⌘1 … ⌘9 (⌘9 = last tab).
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        guard !tabs.isEmpty else { return }
        activate(sender.tag == 9 ? tabs[tabs.count - 1] : tabs[min(sender.tag - 1, tabs.count - 1)])
    }

    private func cycle(by step: Int) {
        guard let active = activeDocument, let index = tabs.firstIndex(where: { $0 === active }), !tabs.isEmpty else { return }
        activate(tabs[(index + step + tabs.count) % tabs.count])
    }

    /// Tools ▸ Command Palette… (⇧⌘P)
    @objc func showCommandPalette(_ sender: Any?) {
        CommandPalette.shared.show(over: window)
    }

    // MARK: Compare

    /// Tools ▸ Compare… (⌥⌘C): the active tab against another tab.
    @objc func compareTabs(_ sender: Any?) {
        CompareWindowController.shared.compareActiveTab()
    }

    /// Tools ▸ Compare with Clipboard
    @objc func compareWithClipboard(_ sender: Any?) {
        guard let active = activeDocument else { return }
        CompareWindowController.shared.compare(.clipboard, with: .tab(active.sessionID))
    }

    /// Tools ▸ Compare with Saved Version: what changed since the last save.
    @objc func compareWithSavedVersion(_ sender: Any?) {
        guard let active = activeDocument, active.fileURL != nil else { return }
        CompareWindowController.shared.compare(.savedVersion(active.sessionID), with: .tab(active.sessionID))
    }

    // MARK: Find in Files

    /// Edit ▸ Find ▸ Find in Files… (⇧⌘F)
    @objc func showFindInFiles(_ sender: Any?) {
        showWindow(nil)
        let panel = content.findPanel
        let wasHidden = !content.isShowingFindPanel
        panel.reloadScopes()
        if wasHidden {
            // Search the open folders if there are any, else the open tabs.
            panel.select(scope: folders.isEmpty ? .openTabs : .allFolders)
        }
        content.setFindPanelVisible(true)
        var selected: String?
        if let editor = activeDocument?.editor, activeDocument?.isTextTab == true {
            let range = editor.textView.selectedRange()
            if range.length > 0, range.length < 200 { selected = (editor.textView.string as NSString).substring(with: range) }
        }
        panel.focus(prefill: selected)
    }

    /// Sidebar ▸ Find in Folder…: Find in Files, searching just that folder.
    func findInFolder(_ url: URL) {
        showFindInFiles(nil)
        content.findPanel.searchIn(folder: url)
    }

    func hideFindInFiles() {
        content.setFindPanelVisible(false)
        if let editor = activeDocument?.editor { window?.makeFirstResponder(editor.focusView) }
    }

    /// File ▸ Save All (⌥⌘S): saves every tab that has a file and unsaved changes.
    /// (Untitled tabs stay safe in the session, as always.)
    @objc func saveAllDocuments(_ sender: Any?) {
        saveInTurn(tabs.filter { $0.isDocumentEdited && $0.fileURL != nil && $0.isTextTab })
    }

    /// Saves one after another, so a problem (no permission, changed on disk…) shows one
    /// sheet at a time. A file that fails doesn't stop the others.
    private func saveInTurn(_ documents: [TextDocument]) {
        guard let document = documents.first else { return }
        let rest = Array(documents.dropFirst())
        let continuation = Continuation { [weak self] _ in self?.saveInTurn(rest) }
        document.save(withDelegate: self, didSave: #selector(document(_:didSaveInTurn:contextInfo:)),
                      contextInfo: Unmanaged.passRetained(continuation).toOpaque())
    }

    @objc private func document(_ document: NSDocument, didSaveInTurn didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard let contextInfo else { return }
        let continuation = Unmanaged<Continuation>.fromOpaque(contextInfo).takeRetainedValue()
        DispatchQueue.main.async { continuation.run(didSave) }
    }

    var hasUnsavedFiles: Bool { tabs.contains { $0.isDocumentEdited && $0.fileURL != nil } }

    /// View ▸ Filter Files… (⌥⌘O): jump to the sidebar's filter box.
    @objc func focusSidebarFilter(_ sender: Any?) {
        showSidebar()
        sidebar.focusFilter()
    }

    /// View ▸ Hide Toolbar (⌥⌘T)
    @objc func toggleToolStrip(_ sender: Any?) {
        ToolStripConfig.isVisible.toggle()
    }

    /// View ▸ Customize Toolbar…: the list of every toolbar button (the toolbar is shown first
    /// if it was hidden).
    @objc func customizeToolStrip(_ sender: Any?) {
        if !ToolStripConfig.isVisible { ToolStripConfig.isVisible = true }
        window?.contentView?.layoutSubtreeIfNeeded()
        content.toolStrip.showCustomizeMenu(sender)
    }

    @objc func toggleWorkspaceSidebar(_ sender: Any?) {
        sidebarItem.animator().isCollapsed.toggle()
    }

    func showSidebar() { if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false } }

    @objc func revealActiveInSidebar(_ sender: Any?) {
        guard let url = activeDocument?.fileURL else { return }
        showSidebar()
        sidebar.reveal(url: url)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(closeTab(_:)):
            item.title = String(localized: "Close Tab")
            return activeDocument != nil
        case #selector(togglePinTab(_:)):
            item.title = activeDocument?.isPinned == true ? String(localized: "Unpin Tab") : String(localized: "Pin Tab")
            return activeDocument != nil
        case #selector(togglePrivateTab(_:)):
            item.state = activeDocument?.isPrivate == true ? .on : .off
            return activeDocument.map { $0.isTextTab } ?? false
        case #selector(showVersionHistory(_:)):
            return activeDocument.map { $0.isTextTab } ?? false
        case #selector(reopenClosedTab(_:)):
            return !recentlyClosed.isEmpty
        case #selector(closeOtherTabs(_:)), #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return tabs.count > 1
        case #selector(saveAllDocuments(_:)):
            return hasUnsavedFiles
        case #selector(compareTabs(_:)), #selector(compareWithClipboard(_:)):
            return activeDocument.map { $0.isTextTab } ?? false
        case #selector(compareWithSavedVersion(_:)):
            return activeDocument.map { $0.isTextTab && $0.fileURL != nil } ?? false
        case #selector(toggleToolStrip(_:)):
            item.title = ToolStripConfig.isVisible ? String(localized: "Hide Toolbar") : String(localized: "Show Toolbar")
            return true
        case #selector(toggleWorkspaceSidebar(_:)):
            item.title = sidebarItem.isCollapsed ? String(localized: "Show Sidebar") : String(localized: "Hide Sidebar")
            return true
        case #selector(revealActiveInSidebar(_:)):
            return activeDocument?.fileURL != nil
        default:
            return true
        }
    }

    /// Document and editor actions (Save, Format…) reach the active tab even when the
    /// sidebar has keyboard focus.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let editor = activeDocument?.editor, editor.responds(to: action) { return editor }
        if let document = activeDocument, document.responds(to: action) { return document }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    // MARK: Window

    /// The editor's undo manager is the active document's.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        activeDocument?.undoManager
    }

    /// The red close button hides the window, as on any Mac app: Nimopad keeps running with
    /// every tab, and the Dock icon (or ⌘N, or opening a file) brings the window back. ⌘Q quits.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        SessionManager.shared.stateDidChange()
        return false
    }
}

/// A folder shown in the sidebar. Holds the sandbox permission while it's open.
@MainActor
final class WorkspaceFolder {
    let url: URL
    let root: FileNode
    let bookmark: Data?
    private var accessing = false

    init(url: URL, bookmark: Data?) {
        self.url = url
        accessing = url.startAccessingSecurityScopedResource()
        self.bookmark = bookmark ?? (try? url.bookmarkData(options: [.withSecurityScope],
                                                            includingResourceValuesForKeys: nil, relativeTo: nil))
        root = FileNode(url: url, isDirectory: true, parent: nil)
    }

    func stopAccessing() {
        if accessing { url.stopAccessingSecurityScopedResource(); accessing = false }
    }
}

/// The split view between sidebar and editor, with a divider in the theme's line colour.
final class WorkspaceSplitView: NSSplitView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isVertical = true
        dividerStyle = .thin
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override var dividerColor: NSColor { Theme.current(for: effectiveAppearance).separator }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
