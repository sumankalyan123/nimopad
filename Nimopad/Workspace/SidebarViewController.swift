import AppKit
import NimoCore

/// The left sidebar: a filter box level with the tabs, "Open Tabs" (the same tabs as the
/// tab bar, can be folded away or turned off in Settings), one section per open folder
/// (a lazily loaded file tree), and Open Folder… along the bottom.
///
/// Single click on a file → preview tab; double click → normal tab. The tree follows the
/// tab you're on. Files can be created, renamed, duplicated, moved (drag) and trashed here.
@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate,
                                   NSTextFieldDelegate {
    weak var workspace: WorkspaceWindowController?
    let outlineView = SidebarOutlineView()
    private let scrollView = NSScrollView()
    private let topBar = SidebarTopBar()
    private let filterBox = SidebarFilterBox()
    private let bottomBar = SidebarBottomBar()
    /// Filter box: typing narrows Open Tabs and shows matching files from every folder.
    var filterField: NSTextField { filterBox.field }
    private let openTabsSection = SidebarSection(title: String(localized: "Open Tabs"))
    private let noFolderPlaceholder = SidebarPlaceholder(.noFolder)
    private let noMatchesPlaceholder = SidebarPlaceholder(.noMatches)
    private let searchingPlaceholder = SidebarPlaceholder(.searching)
    private var topBarHeight: NSLayoutConstraint!
    private var filterCenter: NSLayoutConstraint!
    private var bottomBarHeight: NSLayoutConstraint!
    /// Where the tab row was last reported (to line up again when the filter box comes or goes).
    private var lastTabBarLayout: (bottom: CGFloat, height: CGFloat, inTitleBar: Bool)?
    /// The tab whose file the tree last scrolled to (so edits don't keep scrolling it).
    private weak var lastFollowedDocument: TextDocument?

    // MARK: Filter state
    /// The filter text (empty = normal tree).
    private(set) var filterQuery = ""
    /// `filterQuery` understood: words, wildcards, file types, regular expressions, exclusions.
    private var parsedQuery = FileQuery("")
    var isFiltering: Bool { !filterQuery.isEmpty }
    /// Every file of each open folder, listed once per filter session (in the background).
    private var fileLists: [ObjectIdentifier: [URL]] = [:]
    private var scanTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Matching files per folder for the current filter.
    private var filterResults: [ObjectIdentifier: [FilterMatch]] = [:]
    static let maxFilterResults = 300

    /// "Open Tabs" folded away (remembered, except in a scratch/test session).
    private static var memoryOpenTabsCollapsed = false
    static var openTabsCollapsed: Bool {
        get { AppDelegate.usesScratchSession ? memoryOpenTabsCollapsed : UserDefaults.standard.bool(forKey: "sidebarOpenTabsCollapsed") }
        set {
            if AppDelegate.usesScratchSession { memoryOpenTabsCollapsed = newValue }
            else { UserDefaults.standard.set(newValue, forKey: "sidebarOpenTabsCollapsed") }
        }
    }

    override func loadView() {
        let root = SidebarRootView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        root.onAppearanceChange = { [weak self] in self?.appearanceChanged() }

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 8, right: 0)
        scrollView.scrollerStyle = .overlay

        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        // Plain style + our own rows and chevrons: flat, on one grid, in the theme's colours.
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .regular   // drawn by SidebarRowView: readable in any state
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = SidebarMetrics.rowHeight
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.backgroundColor = .clear
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 0
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.menu = NSMenu()
        outlineView.menu?.delegate = self
        outlineView.setAccessibilityLabel(String(localized: "Open tabs and folders"))
        outlineView.registerForDraggedTypes([.fileURL])
        outlineView.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outlineView.setDraggingSourceOperationMask([.copy], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .regular
        outlineView.onMouseInsideChange = { [weak self] inside in self?.showHeaderButtons(inside) }
        outlineView.onDelete = { [weak self] in self?.trashSelection() }

        filterField.delegate = self
        filterField.toolTip = String(localized: """
            Type part of a file name (⌥⌘O). ↓ moves into the list, Return opens the first match.
            Words match together, in any order: tests image
            *.swift or a?c: wildcards · .md: a file type · docs/: a folder
            ^Image: name starts with · Tests.swift$: ends with · "two words": exactly
            /Release\\d+/: a regular expression · !test: leave those files out
            """)
        filterBox.clearButton.onPress = { [weak self] in
            self?.clearFilter()
            self?.focusFilter()
        }
        bottomBar.openFolderButton.onPress = { [weak self] in self?.workspace?.openFolderPanel(nil) }

        for subview in [topBar, scrollView, bottomBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        filterBox.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(filterBox)
        // Until the tab bar reports where it is: toolbar row (38) + tab row (36).
        topBarHeight = topBar.heightAnchor.constraint(equalToConstant: 74)
        filterCenter = filterBox.centerYAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -18)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topBarHeight,
            filterBox.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 10),
            filterBox.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            filterBox.heightAnchor.constraint(equalToConstant: SidebarMetrics.filterHeight),
            filterCenter,
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        bottomBarHeight = bottomBar.heightAnchor.constraint(equalToConstant: SidebarMetrics.bottomBarHeight)
        bottomBarHeight.isActive = true
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: EditorSettings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        outlineView.reloadData()
        expandSections()
        updateChrome()
    }

    /// Lines the filter box up with the tab row (and the list's top with the editor's).
    /// `tabBarBottom` is measured from the top of the window.
    func alignWithTabBar(bottom tabBarBottom: CGFloat, height tabBarHeight: CGFloat, inTitleBar: Bool) {
        _ = view
        lastTabBarLayout = (tabBarBottom, tabBarHeight, inTitleBar)
        guard let window = view.window, let contentHeight = window.contentView?.bounds.height else { return }
        let sidebarTop = contentHeight - view.convert(view.bounds, to: nil).maxY
        // Tabs up in the title bar (toolbar hidden), or no tab row at all: the filter box
        // gets its own row below. Without a filter box the top bar just ends with the row.
        let ownRow = inTitleBar || tabBarHeight < 1
        let filterRow: CGFloat = filterBox.isHidden ? 0 : 38
        let height = ownRow ? tabBarBottom - sidebarTop + filterRow : tabBarBottom - sidebarTop
        let center = ownRow ? 19 : tabBarHeight / 2
        let minimum = filterBox.isHidden ? 0 : SidebarMetrics.filterHeight + 8
        let target = max(height, minimum)
        guard abs(topBarHeight.constant - target) > 0.5 || abs(-filterCenter.constant - center) > 0.5 else { return }
        // Constraint changes made during a layout pass only apply in the next one.
        DispatchQueue.main.async { [self] in
            topBarHeight.constant = target
            filterCenter.constant = -center
        }
    }

    private var hasFolders: Bool { !(workspace?.folders.isEmpty ?? true) }
    private var hasTabs: Bool { !(workspace?.tabs.isEmpty ?? true) }
    /// Open Tabs shows only when there are tabs to list (and, while filtering, matching ones).
    private var showsOpenTabs: Bool { EditorSettings.sidebarShowsOpenTabs && !visibleTabs.isEmpty }
    var isShowingFilterBox: Bool { !filterBox.isHidden }
    var isShowingBottomBar: Bool { !bottomBar.isHidden }

    /// The filter box shows when there's something to filter; the bottom Open Folder… only
    /// once a folder is open (before that, the "No folder open" message has the button).
    private func updateChrome() {
        let showFilter = hasFolders || hasTabs || isFiltering
        if filterBox.isHidden == showFilter {
            if !showFilter, let editor = filterField.currentEditor(), view.window?.firstResponder === editor {
                view.window?.makeFirstResponder(nil)
            }
            filterBox.isHidden = !showFilter
            if let last = lastTabBarLayout { alignWithTabBar(bottom: last.bottom, height: last.height, inTitleBar: last.inTitleBar) }
        }
        bottomBar.isHidden = !hasFolders
        bottomBarHeight.constant = hasFolders ? SidebarMetrics.bottomBarHeight : 0
    }

    private func appearanceChanged() {
        filterBox.refresh()
        topBar.needsDisplay = true
        bottomBar.needsDisplay = true
        reloadKeepingState()
    }

    @objc private func settingsChanged() {
        guard isViewLoaded else { return }
        let showsTabs = outlineView.row(forItem: openTabsSection) >= 0
        if showsTabs != showsOpenTabs { reloadKeepingState() }
    }

    /// Picks up files added or removed outside Nimopad when you come back to the window.
    @objc private func windowBecameKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === view.window else { return }
        refreshFoldersInBackground()
    }

    /// Coming back to Nimopad: read the open folders again without blocking the window (a
    /// folder on a network drive, or a big expanded tree, can take a while).
    private var backgroundRefresh: Task<Void, Never>?

    func refreshFoldersInBackground(completion: (@MainActor () -> Void)? = nil) {
        guard isViewLoaded, !isFiltering, backgroundRefresh == nil else { completion?(); return }
        let roots = workspace?.folders.map(\.root) ?? []
        let urls = roots.flatMap(\.loadedFolderURLs)
        guard !urls.isEmpty else { completion?(); return }
        backgroundRefresh = Task { [weak self] in
            let listings = await Task.detached(priority: .userInitiated) { FileNode.listings(for: urls) }.value
            guard let self else { return }
            self.backgroundRefresh = nil
            if !self.isFiltering {
                var changed = false
                for root in roots where self.workspace?.folders.contains(where: { $0.root === root }) == true {
                    if root.refresh(using: listings) { changed = true }
                }
                if changed { self.reloadKeepingState() }
            }
            completion?()
        }
    }

    // MARK: Reloading

    func reloadOpenTabs() {
        _ = view
        let shown = outlineView.row(forItem: openTabsSection) >= 0
        if shown != showsOpenTabs { reloadKeepingState(); return }      // the section comes or goes
        if shown {
            outlineView.reloadItem(openTabsSection, reloadChildren: true)
            if !Self.openTabsCollapsed { outlineView.expandItem(openTabsSection) }
            updateHeaderCell(openTabsSection)
        }
        updateChrome()
        syncSelectionWithActiveTab()
        outlineView.refreshHover()
    }

    /// Switching tabs: only the rows of the tab you left and the one you came to change.
    func activeTabChanged(from previous: TextDocument?) {
        _ = view
        guard outlineView.row(forItem: openTabsSection) >= 0 else { syncSelectionWithActiveTab(); return }
        for document in [previous, workspace?.activeDocument].compactMap({ $0 }) where outlineView.row(forItem: document) >= 0 {
            outlineView.reloadItem(document)
        }
        syncSelectionWithActiveTab()
    }

    func reloadFolders(expanding folder: FileNode?) {
        _ = view
        // Folders changed: lists for folders that are gone are dropped, new ones get scanned.
        let current = Set((workspace?.folders ?? []).map { ObjectIdentifier($0.root) })
        for key in Array(fileLists.keys) where !current.contains(key) { fileLists[key] = nil; filterResults[key] = nil }
        if isFiltering { applyFilter(filterQuery); return }
        reloadKeepingState()
        if let folder { outlineView.expandItem(folder) }
        lastFollowedDocument = nil
        syncSelectionWithActiveTab()
    }

    /// Reloads every row, keeping open folders open (and new folder roots expanded).
    private func reloadKeepingState() {
        let expanded = expandedNodes()
        outlineView.reloadData()
        expandSections()
        for node in expanded { outlineView.expandItem(node) }
        updateChrome()
        syncSelectionWithActiveTab()
        outlineView.refreshHover()
    }

    private func expandSections() {
        // (reloadData keeps what was expanded, so folded sections are folded explicitly.)
        if Self.openTabsCollapsed { outlineView.collapseItem(openTabsSection) } else { outlineView.expandItem(openTabsSection) }
        for root in workspace?.folders.map(\.root) ?? [] {
            if collapsedRoots.contains(ObjectIdentifier(root)) { outlineView.collapseItem(root) } else { outlineView.expandItem(root) }
        }
    }

    /// Folder roots folded away by clicking their header.
    private var collapsedRoots: Set<ObjectIdentifier> = []

    private func expandedNodes() -> [FileNode] {
        var result: [FileNode] = []
        func walk(_ node: FileNode) {
            guard node.hasLoadedChildren else { return }
            for child in node.children where child.isDirectory && outlineView.isItemExpanded(child) {
                result.append(child)
                walk(child)
            }
        }
        for root in workspace?.folders.map(\.root) ?? [] { walk(root) }
        return result
    }

    /// Re-reads the open folders from disk (keeping what's expanded).
    func refreshFolders() {
        guard isViewLoaded, !isFiltering else { return }
        var changed = false
        for root in workspace?.folders.map(\.root) ?? [] where root.refresh() { changed = true }
        if changed { reloadKeepingState() }
    }

    // MARK: Selection follows the active tab

    /// Highlights the active tab's file in the folder tree (opening folders down to it), or
    /// its row in Open Tabs when the file isn't in an open folder.
    private func syncSelectionWithActiveTab() {
        guard let active = workspace?.activeDocument else {
            outlineView.deselectAll(nil)
            return
        }
        // Open folders down to the file only when you switch tabs — not on every edit, so
        // a folder you closed stays closed.
        let switched = lastFollowedDocument !== active
        if !isFiltering, EditorSettings.sidebarFollowsActiveFile, let url = active.fileURL,
           let node = node(for: url, expanding: switched) {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
                if switched { outlineView.scrollRowToVisible(row) }
                lastFollowedDocument = active
                return
            }
        }
        let row = outlineView.row(forItem: active)
        if row >= 0 {
            outlineView.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            outlineView.deselectAll(nil)
        }
        lastFollowedDocument = active
    }

    /// The tree node for `url`, loading (and optionally expanding) the folders on the way.
    private func node(for url: URL, expanding: Bool) -> FileNode? {
        let path = url.standardizedFileURL.path
        guard let folder = workspace?.folders.first(where: { path.hasPrefix($0.url.standardizedFileURL.path + "/") }),
              !collapsedRoots.contains(ObjectIdentifier(folder.root)) else { return nil }
        var node = folder.root
        let parts = path.dropFirst(folder.url.standardizedFileURL.path.count + 1).split(separator: "/").map(String.init)
        for part in parts {
            guard let child = node.child(named: part) else { return nil }
            if expanding { outlineView.expandItem(node) }
            node = child
        }
        return node
    }

    /// Expands the tree down to `url` and selects it.
    func reveal(url: URL) {
        _ = view
        if isFiltering { clearFilter() }
        if let folder = workspace?.folders.first(where: { url.standardizedFileURL.path.hasPrefix($0.url.standardizedFileURL.path + "/") }) {
            collapsedRoots.remove(ObjectIdentifier(folder.root))
            outlineView.expandItem(folder.root)
        }
        guard let node = node(for: url, expanding: true) else { return }
        reveal(node)
    }

    func reveal(_ node: FileNode) {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    // MARK: Clicks

    @objc private func rowClicked() {
        let row = outlineView.clickedRow
        guard row >= 0 else { return }
        let item = outlineView.item(atRow: row)
        if let match = item as? FilterMatch {
            openOnSingleClick(match.url)
        } else if let document = item as? TextDocument {
            workspace?.activate(document)
        } else if item is SidebarSection || (item as? FileNode)?.parent == nil && item is FileNode {
            toggleSection(item!)
        } else if let node = item as? FileNode {
            if node.isDirectory {
                if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
            } else {
                openOnSingleClick(node.url)
            }
        }
    }

    /// A single click on a file: a preview tab, a tab of its own, or (when files open on a
    /// double-click) nothing but the selection — as Settings ▸ Files says.
    func openOnSingleClick(_ url: URL) {
        switch EditorSettings.sidebarClick {
        case .preview: workspace?.openFile(url, preview: true)
        case .openTab: workspace?.openFile(url, preview: false)
        case .doubleClick: break
        }
    }

    @objc private func rowDoubleClicked() {
        // Double-click, or Return on the selected row.
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        let item = outlineView.item(atRow: row)
        if let match = item as? FilterMatch {
            workspace?.openFile(match.url, preview: false)
        } else if let node = item as? FileNode, !node.isDirectory {
            workspace?.openFile(node.url, preview: false)
        } else if let node = item as? FileNode, node.parent != nil, outlineView.clickedRow < 0 {
            // Return on a folder opens or closes it.
            if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
        } else if let document = item as? TextDocument {
            workspace?.makePermanent(document)
        }
    }

    /// Folds or unfolds Open Tabs or a folder (clicking its header).
    private func toggleSection(_ item: Any) {
        let expand = !outlineView.isItemExpanded(item)
        if expand { outlineView.animator().expandItem(item) } else { outlineView.animator().collapseItem(item) }
        if item as AnyObject === openTabsSection {
            Self.openTabsCollapsed = !expand
        } else if let root = item as? FileNode {
            if expand { collapsedRoots.remove(ObjectIdentifier(root)) } else { collapsedRoots.insert(ObjectIdentifier(root)) }
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) { updateDisclosure(notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { updateDisclosure(notification) }

    private func updateDisclosure(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] else { return }
        let row = outlineView.row(forItem: item)
        guard row >= 0 else { return }
        let expanded = outlineView.isItemExpanded(item)
        if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell {
            cell.setExpanded(expanded)
        } else if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarHeaderCell {
            cell.setExpanded(expanded)
        }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if item is SidebarSection { return true }
        if let node = item as? FileNode { return node.isDirectory }
        return false
    }

    /// The rows the filter currently shows (open tabs first, then files), for tests.
    var visibleFilterItems: [Any] {
        (0..<outlineView.numberOfRows).compactMap { outlineView.item(atRow: $0) }
            .filter { $0 is FilterMatch || $0 is TextDocument }
    }

    private var visibleTabs: [TextDocument] {
        let tabs = workspace?.tabs ?? []
        guard isFiltering else { return tabs }
        return tabs.filter { parsedQuery.match(path: filterPath(of: $0)) != nil }
    }

    /// What the filter matches a tab against: its path inside an open folder (so folder
    /// words count), else its name.
    private func filterPath(of document: TextDocument) -> String {
        let name = document.displayName ?? ""
        guard let url = document.fileURL,
              let folder = workspace?.folders.first(where: { url.standardizedFileURL.path.hasPrefix($0.url.standardizedFileURL.path + "/") })
        else { return name }
        return FolderScanner.relativePath(of: url, in: folder.url)
    }

    private func children(of item: Any?) -> [Any] {
        switch item {
        case nil:
            let folders = workspace?.folders.map(\.root) ?? []
            // While filtering, Open Tabs only shows when a tab matches.
            var items: [Any] = showsOpenTabs ? [openTabsSection] : []
            items += folders as [Any]
            if folders.isEmpty && !isFiltering { items.append(noFolderPlaceholder) }
            if isFiltering && filterResults.values.allSatisfy(\.isEmpty)
                && (visibleTabs.isEmpty || !EditorSettings.sidebarShowsOpenTabs) {
                items.append(scanTasks.isEmpty ? noMatchesPlaceholder : searchingPlaceholder)
            }
            return items
        case let section as SidebarSection where section === openTabsSection:
            return visibleTabs
        case let node as FileNode:
            if isFiltering && node.parent == nil { return filterResults[ObjectIdentifier(node)] ?? [] }
            return node.children
        default: return []
        }
    }

    private func isHeader(_ item: Any) -> Bool {
        item is SidebarSection || (item as? FileNode).map { $0.parent == nil } == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !isHeader(item) && !(item is SidebarPlaceholder)
    }

    // MARK: Rows and cells

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = SidebarRowView()
        row.isHeaderRow = isHeader(item) || item is SidebarPlaceholder
        if let node = item as? FileNode, node.parent != nil { row.guideCount = node.depth }
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if isHeader(item) { return SidebarMetrics.headerHeight }
        if let placeholder = item as? SidebarPlaceholder {
            switch placeholder.kind {
            case .noFolder: return SidebarEmptyState.height(recentCount: SidebarEmptyState.recentFolders.count)
            case .noMatches: return 74          // the message and a hint below it
            default: return 36
            }
        }
        return SidebarMetrics.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if item is SidebarSection || (item as? FileNode)?.parent == nil && item is FileNode {
            let cell = SidebarHeaderCell()
            configureHeader(cell, for: item)
            return cell
        }
        if let placeholder = item as? SidebarPlaceholder {
            switch placeholder.kind {
            case .noFolder:
                let empty = SidebarEmptyState(recent: SidebarEmptyState.recentFolders)
                empty.onOpenFolder = { [weak self] in self?.workspace?.openFolderPanel(nil) }
                empty.onOpen = { [weak self] urls in self?.workspace?.open(urls) }
                return empty
            case .noMatches:
                let detail = parsedQuery.invalidPattern.map { String(localized: "“\($0)” isn't a valid regular expression yet.") }
                    ?? String(localized: "Try *.swift, .md, two words in any order, ^start, end$, /regex/ or !word to leave files out.")
                return SidebarMessageCell(text: String(localized: "No files match “\(filterQuery)”"), detail: detail, showsButton: false, onButton: nil)
            case .searching:
                return SidebarMessageCell(text: String(localized: "Looking through your folders…"), detail: nil, showsButton: false, onButton: nil)
            }
        }

        let cell = outlineView.makeView(withIdentifier: SidebarCell.reuseIdentifier, owner: nil) as? SidebarCell ?? {
            let new = SidebarCell()
            new.identifier = SidebarCell.reuseIdentifier
            return new
        }()
        let row = outlineView.row(forItem: item)
        if let document = item as? TextDocument {
            let isActive = document === workspace?.activeDocument
            let icon = document.isPrivate
                ? NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Private")?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
                : document.isPinned
                ? NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [Theme.current(for: outlineView.effectiveAppearance).accent])))
                : FileIcon.image(for: document.fileURL ?? URL(fileURLWithPath: "/x.\(document.language.extensions.sorted().first ?? "txt")"))
            let emphasis: SidebarCell.Emphasis = workspace?.isPreview(document) == true ? .preview
                : (isActive && outlineView.selectedRow != row ? .current : .normal)
            let name = document.displayName ?? "Untitled"
            cell.configure(name: name, icon: icon, leading: document.isDocumentEdited ? .unsaved : .none, emphasis: emphasis,
                           highlights: isFiltering ? (parsedQuery.match(path: filterPath(of: document))?.highlights ?? []) : [])
            if !document.isPinned {
                cell.onClose = { [weak self, weak document] in
                    guard let document else { return }
                    self?.workspace?.close(document)
                }
            }
            cell.toolTip = document.fileURL?.path
        } else if let node = item as? FileNode {
            cell.configure(name: node.name, icon: FileIcon.image(for: node.url, isDirectory: node.isDirectory),
                           leading: node.isDirectory ? .chevron(expanded: outlineView.isItemExpanded(node)) : .none,
                           emphasis: node.isQuiet ? .quiet : .normal)
            cell.toolTip = node.url.path
        } else if let match = item as? FilterMatch {
            cell.configure(name: match.url.lastPathComponent, icon: FileIcon.image(for: match.url), leading: .none,
                           detail: match.folderPath, highlights: match.highlights)
            cell.toolTip = match.relativePath
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // The active tab's row shows as "current" only while something else is selected.
        if let active = workspace?.activeDocument, outlineView.row(forItem: active) >= 0 {
            outlineView.reloadItem(active)
        }
    }

    private func configureHeader(_ cell: SidebarHeaderCell, for item: Any) {
        let expanded = outlineView.isItemExpanded(item)
        if item as AnyObject === openTabsSection {
            cell.configure(title: openTabsSection.title, expanded: expanded, count: visibleTabs.count, buttons: [])
            cell.toolTip = String(localized: "The tabs you have open")
        } else if let root = item as? FileNode {
            cell.configure(title: root.name, expanded: expanded, count: isFiltering ? filterResults[ObjectIdentifier(root)]?.count : nil,
                           buttons: isFiltering ? [] : headerButtons(for: root))
            cell.toolTip = root.url.path
        }
        cell.showsActions = outlineView.isMouseInside
    }

    private func updateHeaderCell(_ item: Any) {
        let row = outlineView.row(forItem: item)
        guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarHeaderCell else { return }
        configureHeader(cell, for: item)
    }

    private func headerButtons(for root: FileNode) -> [SidebarButton] {
        let newFile = SidebarButton(symbol: "doc.badge.plus", help: String(localized: "New File"))
        newFile.onPress = { [weak self] in self?.newFile(in: root) }
        let newFolder = SidebarButton(symbol: "folder.badge.plus", help: String(localized: "New Folder"))
        newFolder.onPress = { [weak self] in self?.newFolder(in: root) }
        let refresh = SidebarButton(symbol: "arrow.clockwise", help: String(localized: "Refresh"))
        refresh.onPress = { [weak self] in self?.refreshFolders() }
        let collapse = SidebarButton(symbol: "rectangle.compress.vertical", help: String(localized: "Collapse Folders"))
        collapse.onPress = { [weak self] in self?.collapseAll(in: root) }
        return [newFile, newFolder, refresh, collapse]
    }

    private func showHeaderButtons(_ show: Bool) {
        for row in 0..<outlineView.numberOfRows {
            (outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarHeaderCell)?.showsActions = show
        }
    }

    func collapseAll(in root: FileNode) {
        for child in root.children where child.isDirectory { outlineView.collapseItem(child, collapseChildren: true) }
    }

    // MARK: Filter

    func controlTextDidChange(_ notification: Notification) {
        guard (notification.object as? NSTextField) === filterField else { return }
        applyFilter(filterField.stringValue)
        filterBox.refresh()
    }

    /// Shows only what matches `query` (empty = the normal tree). Folder file lists are
    /// gathered in the background the first time; `waitForScan` does it right away (tests).
    func applyFilter(_ query: String, waitForScan: Bool = false) {
        _ = view
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if filterField.stringValue != query { filterField.stringValue = query }
        filterBox.refresh()
        let wasFiltering = isFiltering
        filterQuery = trimmed
        parsedQuery = FileQuery(trimmed)
        guard isFiltering else {
            filterResults = [:]
            fileLists = [:]          // pick up new/deleted files next time
            scanTasks.values.forEach { $0.cancel() }
            scanTasks = [:]
            if wasFiltering { refreshFolders() }
            reloadKeepingState()
            lastFollowedDocument = nil
            syncSelectionWithActiveTab()
            return
        }
        for folder in workspace?.folders ?? [] {
            let key = ObjectIdentifier(folder.root)
            if fileLists[key] == nil && scanTasks[key] == nil {
                let root = folder.url
                if waitForScan {
                    fileLists[key] = FolderScanner.files(in: root, limit: 50_000)
                } else {
                    scanTasks[key] = Task { [weak self] in
                        let files = await Task.detached(priority: .userInitiated) { FolderScanner.files(in: root, limit: 50_000) }.value
                        guard let self, !Task.isCancelled else { return }
                        self.fileLists[key] = files
                        self.scanTasks[key] = nil
                        if self.isFiltering { self.applyFilter(self.filterQuery) }
                    }
                }
            }
            filterResults[key] = Self.matches(for: parsedQuery, in: fileLists[key] ?? [], root: folder.url)
        }
        outlineView.reloadData()
        outlineView.expandItem(openTabsSection)
        for root in workspace?.folders.map(\.root) ?? [] { outlineView.expandItem(root) }
        outlineView.refreshHover()
    }

    /// Best matches first (see `FileQuery` for what can be typed).
    static func matches(for query: FileQuery, in files: [URL], root: URL) -> [FilterMatch] {
        var scored: [(FilterMatch, Int)] = []
        for url in files {
            let relative = FolderScanner.relativePath(of: url, in: root)
            guard let match = query.match(path: relative) else { continue }
            scored.append((FilterMatch(url: url, relativePath: relative, highlights: match.highlights), match.score))
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.relativePath.count < $1.0.relativePath.count }
        return scored.prefix(maxFilterResults).map(\.0)
    }

    func clearFilter() {
        guard isFiltering || !filterField.stringValue.isEmpty else { return }
        applyFilter("")
    }

    /// View ▸ Filter Files… (⌥⌘O)
    func focusFilter() {
        _ = view
        guard !filterBox.isHidden else { NSSound.beep(); return }      // nothing to filter yet
        view.window?.makeFirstResponder(filterField)
    }

    /// Return opens the first match; ↓ moves into the list; Esc clears the filter.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === filterField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let first = visibleFilterItems.first {
                if let match = first as? FilterMatch { workspace?.openFile(match.url, preview: false) }
                else if let document = first as? TextDocument { workspace?.activate(document) }
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if let first = visibleFilterItems.first ?? (0..<outlineView.numberOfRows).compactMap({ outlineView.item(atRow: $0) }).first(where: { $0 is FileNode && ($0 as! FileNode).parent != nil }) {
                let row = outlineView.row(forItem: first)
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
                view.window?.makeFirstResponder(outlineView)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            clearFilter()
            if let editor = workspace?.activeDocument?.editor { view.window?.makeFirstResponder(editor.focusView) }
            return true
        default:
            return false
        }
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fillMenu(menu, for: outlineView.item(atRow: outlineView.clickedRow))
    }

    func menuItemsForTesting(_ menu: NSMenu, item: Any?) { fillMenu(menu, for: item) }

    /// The right-click menu for a row (`item` nil: the empty space below the rows).
    private func fillMenu(_ menu: NSMenu, for item: Any?) {
        guard let workspace else { return }
        func add(_ title: String, _ symbol: String? = nil, key: String = "", _ handler: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, handler: handler)
            if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            if !key.isEmpty { entry.keyEquivalent = key; entry.keyEquivalentModifierMask = [.command] }
            menu.addItem(entry)
        }
        if let document = item as? TextDocument {
            for entry in TabMenu.menu(for: document, workspace: workspace).items {
                entry.menu?.removeItem(entry)
                menu.addItem(entry)
            }
        } else if let match = item as? FilterMatch {
            add("Open") { workspace.openFile(match.url, preview: false) }
            add(String(localized: "Open in New Window"), "macwindow.badge.plus") { workspace.openInNewWindow(match.url) }
            if let kind = EditorViewController.previewKind(forFileNamed: match.url.lastPathComponent) {
                add(String(localized: "Open with \(EditorViewController.previewName(kind))"), "eye") { workspace.openWithPreview(match.url) }
            }
            add("Reveal in Folder") { [weak self] in self?.clearFilter(); self?.reveal(url: match.url) }
            menu.addItem(.separator())
            add("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([match.url]) }
            add("Copy Path") { Self.copy(match.url.path) }
            add("Copy Relative Path") { Self.copy(match.relativePath) }
        } else if let node = item as? FileNode {
            let folder = node.isDirectory ? node : (node.parent ?? node)
            let root = rootFolder(of: node)
            if !node.isDirectory {
                add("Open") { workspace.openFile(node.url, preview: false) }
                add(String(localized: "Open in New Window"), "macwindow.badge.plus") { workspace.openInNewWindow(node.url) }
                if let kind = EditorViewController.previewKind(forFileNamed: node.name) {
                    add(String(localized: "Open with \(EditorViewController.previewName(kind))"), "eye") { workspace.openWithPreview(node.url) }
                }
                menu.addItem(.separator())
            }
            add("New File…", "doc.badge.plus") { [weak self] in self?.newFile(in: folder) }
            add("New Folder…", "folder.badge.plus") { [weak self] in self?.newFolder(in: folder) }
            menu.addItem(.separator())
            if node.parent != nil {
                add("Rename…", "pencil") { [weak self] in self?.beginRename(node) }
                add("Duplicate", "plus.square.on.square") { [weak self] in self?.duplicate(node) }
                add("Move to Trash", "trash", key: "\u{8}") { [weak self] in self?.trash([node]) }
                menu.addItem(.separator())
            }
            if node.isDirectory {
                add("Find in Folder…", "magnifyingglass") { workspace.findInFolder(node.url) }
            }
            add("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
            add("Copy Path") { Self.copy(node.url.path) }
            if let root, node.parent != nil {
                add("Copy Relative Path") { Self.copy(FolderScanner.relativePath(of: node.url, in: root.url)) }
            }
            if node.parent == nil, let open = workspace.folders.first(where: { $0.root === node }) {
                menu.addItem(.separator())
                add("Refresh", "arrow.clockwise") { [weak self] in self?.refreshFolders() }
                add("Collapse Folders", "rectangle.compress.vertical") { [weak self] in self?.collapseAll(in: node) }
                menu.addItem(.separator())
                add("Close Folder") { workspace.closeFolder(open) }
            }
        } else if item == nil || item is SidebarSection || item is SidebarPlaceholder {
            add("Open Folder…", "folder.badge.plus") { workspace.openFolderPanel(nil) }
            let toggle = ClosureMenuItem(title: String(localized: "Show Open Tabs")) { EditorSettings.sidebarShowsOpenTabs.toggle() }
            toggle.state = EditorSettings.sidebarShowsOpenTabs ? .on : .off
            menu.addItem(toggle)
        }
    }

    private func rootFolder(of node: FileNode) -> FileNode? {
        var current: FileNode? = node
        while let parent = current?.parent { current = parent }
        return current
    }

    private static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    // MARK: File actions (UI)

    /// New File… — makes "untitled.txt" (or "untitled 2.txt"…) and lets you name it.
    func newFile(in folder: FileNode) {
        perform {
            let node = try createFile(in: folder)
            beginRename(node) { [weak self] in self?.workspace?.openFile(node.url, preview: false) }
        }
    }

    func newFolder(in folder: FileNode) {
        perform {
            let node = try createFolder(in: folder)
            beginRename(node)
        }
    }

    func duplicate(_ node: FileNode) {
        perform {
            let copy = try duplicateItem(node)
            beginRename(copy)
        }
    }

    func trash(_ nodes: [FileNode]) {
        perform { try moveToTrash(nodes) }
    }

    private func trashSelection() {
        let nodes = outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? FileNode }.filter { $0.parent != nil }
        if nodes.isEmpty { NSSound.beep() } else { trash(nodes) }
    }

    /// Turns a row's name into a text field. The name (not the extension) is selected.
    func beginRename(_ node: FileNode, then finished: (() -> Void)? = nil) {
        if let parent = node.parent { outlineView.expandItem(parent) }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { finished?(); return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        guard let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { finished?(); return }
        cell.beginRename(selecting: FileNaming.editableRange(of: node.name, isDirectory: node.isDirectory)) { [weak self] newName in
            guard let self else { return }
            if let newName, newName != node.name {
                self.perform { try self.rename(node, to: newName) }
            }
            finished?()
        }
    }

    /// Runs a file action, showing any error as a sheet on the window.
    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            NSSound.beep()
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    // MARK: File actions (the work; tests call these directly)

    struct FileActionError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @discardableResult
    func createFile(in folder: FileNode, named name: String = "untitled.txt") throws -> FileNode {
        let url = folder.url.appendingPathComponent(uniqueName(name, in: folder))
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            throw FileActionError(message: String(localized: "Nimopad couldn't create a file in “\(folder.name)”."))
        }
        return try nodeAfterChange(in: folder, named: url.lastPathComponent)
    }

    @discardableResult
    func createFolder(in folder: FileNode, named name: String = "New Folder") throws -> FileNode {
        let url = folder.url.appendingPathComponent(uniqueName(name, in: folder))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return try nodeAfterChange(in: folder, named: url.lastPathComponent)
    }

    @discardableResult
    func duplicateItem(_ node: FileNode) throws -> FileNode {
        guard let parent = node.parent else { throw FileActionError(message: String(localized: "A whole open folder can't be duplicated here.")) }
        let (base, ext) = Self.split(node.name)
        let proposed = node.isDirectory || ext.isEmpty ? "\(node.name) copy" : "\(base) copy.\(ext)"
        let url = parent.url.appendingPathComponent(uniqueName(proposed, in: parent))
        try FileManager.default.copyItem(at: node.url, to: url)
        return try nodeAfterChange(in: parent, named: url.lastPathComponent)
    }

    @discardableResult
    func rename(_ node: FileNode, to newName: String) throws -> FileNode {
        guard let parent = node.parent else { throw FileActionError(message: String(localized: "Rename the folder in Finder, then open it again.")) }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = FileNaming.problem(with: name) { throw FileActionError(message: problem) }
        guard name != node.name else { return node }
        let old = node.url
        let new = parent.url.appendingPathComponent(name)
        let caseOnly = name.lowercased() == node.name.lowercased()
        if !caseOnly && FileManager.default.fileExists(atPath: new.path) {
            throw FileActionError(message: String(localized: "“\(name)” already exists in “\(parent.name)”."))
        }
        let affected = tabs(at: old)        // found while the file is still there
        if caseOnly {
            // The Mac's file system ignores case: go through a temporary name.
            let temporary = parent.url.appendingPathComponent(".nimopad-rename-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: old, to: temporary)
            do {
                try FileManager.default.moveItem(at: temporary, to: new)
            } catch {
                try? FileManager.default.moveItem(at: temporary, to: old)    // never leave it hidden
                throw error
            }
        } else {
            try FileManager.default.moveItem(at: old, to: new)
        }
        node.relocate(to: new)
        retarget(affected, to: new)
        parent.refresh()
        reloadKeepingState()
        reveal(node)
        return node
    }

    /// Moves files or folders to the Trash. Their saved tabs close; a tab with unsaved
    /// changes stays open (same name, no file) so the text isn't lost — Save then asks where.
    func moveToTrash(_ nodes: [FileNode]) throws {
        var parents: [FileNode] = []
        for node in nodes {
            guard let parent = node.parent else { continue }
            let affected = tabs(at: node.url)
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
            parents.append(parent)
            for (document, _) in affected { fileWasTrashed(under: document) }
        }
        for parent in parents { parent.refresh() }
        reloadKeepingState()
    }

    /// Moves files or folders (dragged in the sidebar) into `folder`.
    func move(_ urls: [URL], into folder: FileNode) throws {
        for url in urls {
            let destination = folder.url.appendingPathComponent(url.lastPathComponent)
            guard destination.standardizedFileURL != url.standardizedFileURL else { continue }
            if FileManager.default.fileExists(atPath: destination.path) {
                throw FileActionError(message: String(localized: "“\(url.lastPathComponent)” already exists in “\(folder.name)”."))
            }
            let affected = tabs(at: url)
            try FileManager.default.moveItem(at: url, to: destination)
            retarget(affected, to: destination)
        }
        for root in workspace?.folders.map(\.root) ?? [] { root.refresh() }
        reloadKeepingState()
        outlineView.expandItem(folder)
    }

    /// Copies files dropped from Finder into `folder` (a number is added if a name is taken).
    func copy(_ urls: [URL], into folder: FileNode) throws {
        for url in urls {
            let destination = folder.url.appendingPathComponent(uniqueName(url.lastPathComponent, in: folder))
            try FileManager.default.copyItem(at: url, to: destination)
        }
        folder.refresh()
        reloadKeepingState()
        outlineView.expandItem(folder)
    }

    private func uniqueName(_ name: String, in folder: FileNode) -> String {
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? []
        return FileNaming.uniqueName(name, existing: Set(existing))
    }

    private static func split(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }

    /// Re-reads `folder`, shows it open, and returns the node called `name`.
    private func nodeAfterChange(in folder: FileNode, named name: String) throws -> FileNode {
        if !folder.hasLoadedChildren { _ = folder.children } else { folder.refresh() }
        reloadKeepingState()
        outlineView.expandItem(folder)
        if folder.parent == nil { collapsedRoots.remove(ObjectIdentifier(folder)) }
        guard let node = folder.child(named: name) else {
            throw FileActionError(message: String(localized: "“\(name)” was made but can't be shown."))
        }
        return node
    }

    /// Open tabs showing `url` or a file inside it, with their path below `url` ("" for
    /// `url` itself). Compared by where the files really are (links like /var → /private/var
    /// resolved), so call it before the files move: afterwards the old path can't be resolved.
    func tabs(at url: URL) -> [(document: TextDocument, relativePath: String)] {
        let base = Self.realPath(url)
        return (workspace?.tabs ?? []).compactMap { document in
            guard let fileURL = document.fileURL else { return nil }
            let path = Self.realPath(fileURL)
            if path == base { return (document, "") }
            if path.hasPrefix(base + "/") { return (document, String(path.dropFirst(base.count + 1))) }
            return nil
        }
    }

    static func realPath(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    /// Tabs whose file was renamed or moved follow it.
    private func retarget(_ affected: [(document: TextDocument, relativePath: String)], to new: URL) {
        for (document, relative) in affected {
            document.fileURL = relative.isEmpty ? new : new.appendingPathComponent(relative)
            workspace?.documentStateDidChange(document)
        }
    }

    private func fileWasTrashed(under document: TextDocument) {
        guard document.isDocumentEdited else { workspace?.close(document, force: true); return }
        document.markDeletedOnDisk()   // keeps the text as "name (deleted)", like a file deleted elsewhere
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        if let node = item as? FileNode, node.parent != nil { return node.url as NSURL }
        if let match = item as? FilterMatch { return match.url as NSURL }
        return nil
    }

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// The folder a drop on `item` goes into (a file's own folder), or nil for "not a folder".
    private func dropFolder(for item: Any?) -> FileNode? {
        guard let node = item as? FileNode else { return nil }
        return node.isDirectory ? node : node.parent
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        let urls = draggedURLs(info)
        guard !urls.isEmpty, !isFiltering else { return [] }
        let fromSidebar = (info.draggingSource as? NSOutlineView) === outlineView
        if let folder = dropFolder(for: item) {
            outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
            if fromSidebar {
                let target = folder.url.standardizedFileURL.path
                for url in urls {
                    let path = url.standardizedFileURL.path
                    if target == path || target.hasPrefix(path + "/") { return [] }          // into itself
                    if url.deletingLastPathComponent().standardizedFileURL.path == target { return [] }  // already there
                }
                return .move
            }
            return .copy
        }
        // Anywhere else: a folder from Finder opens in the sidebar, files open as tabs.
        guard !fromSidebar else { return [] }
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .generic
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = draggedURLs(info)
        guard !urls.isEmpty else { return false }
        let fromSidebar = (info.draggingSource as? NSOutlineView) === outlineView
        if let folder = dropFolder(for: item) {
            var ok = true
            perform {
                do {
                    if fromSidebar { try move(urls, into: folder) } else { try copy(urls, into: folder) }
                } catch {
                    ok = false
                    throw error
                }
            }
            return ok
        }
        for url in urls { workspace?.open(url) }
        return true
    }
}
