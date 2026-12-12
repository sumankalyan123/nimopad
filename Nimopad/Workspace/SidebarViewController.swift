import AppKit
import NimoCore

/// The left sidebar: "Open Tabs" (vertical list of the same tabs as the tab bar) and one
/// section per open folder (a lazily loaded file tree).
///
/// Single click on a file → preview tab; double click → normal tab.
@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate,
                                   NSSearchFieldDelegate {
    weak var workspace: WorkspaceWindowController?
    let outlineView = SidebarOutlineView()
    /// Filter box: typing narrows Open Tabs and shows matching files from every folder.
    let filterField = NSSearchField()
    private let openTabsSection = SidebarSection(title: "OPEN TABS")
    private var isUpdatingSelection = false

    // MARK: Filter state
    /// The filter text (empty = normal tree).
    private(set) var filterQuery = ""
    var isFiltering: Bool { !filterQuery.isEmpty }
    /// Every file of each open folder, listed once per filter session (in the background).
    private var fileLists: [ObjectIdentifier: [URL]] = [:]
    private var scanTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Matching files per folder for the current filter.
    private var filterResults: [ObjectIdentifier: [FilterMatch]] = [:]
    static let maxFilterResults = 300

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        // Plain style + our own row view: the source-list style forces a dark, white-text
        // selection that ignored SidebarRowView. The sidebar material still shows through.
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .regular   // drawn by SidebarRowView: readable in any state
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 26
        outlineView.intercellSpacing = NSSize(width: 0, height: 1)
        outlineView.backgroundColor = .clear
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 12
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.menu = NSMenu()
        outlineView.menu?.delegate = self
        outlineView.setAccessibilityLabel("Open tabs and folders")

        let openFolder = NSButton(title: "Open Folder…", image: NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)!,
                                  target: nil, action: #selector(WorkspaceWindowController.openFolderPanel(_:)))
        openFolder.bezelStyle = .accessoryBarAction
        openFolder.isBordered = true
        openFolder.showsBorderOnlyWhileMouseInside = true
        openFolder.imagePosition = .imageLeading
        openFolder.contentTintColor = .secondaryLabelColor
        openFolder.font = .systemFont(ofSize: 12)
        openFolder.toolTip = "Show a folder's files in the sidebar (⇧⌘O)"
        openFolder.translatesAutoresizingMaskIntoConstraints = false

        filterField.placeholderString = "Filter files"
        filterField.controlSize = .regular
        filterField.font = .systemFont(ofSize: 12)
        filterField.sendsSearchStringImmediately = true
        filterField.sendsWholeSearchString = false
        filterField.delegate = self
        filterField.target = self
        filterField.action = #selector(filterChanged(_:))
        filterField.toolTip = "Type part of a file name (⌥⌘O). ↓ moves into the list, Return opens the first match."
        filterField.setAccessibilityLabel("Filter files")
        filterField.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(filterField)
        root.addSubview(scrollView)
        root.addSubview(openFolder)
        NSLayoutConstraint.activate([
            // The sidebar runs to the window top; keep rows clear of the traffic lights.
            filterField.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            filterField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scrollView.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: openFolder.topAnchor, constant: -4),
            openFolder.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            openFolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            openFolder.heightAnchor.constraint(equalToConstant: 24),
        ])
        view = root
        outlineView.reloadData()
        outlineView.expandItem(openTabsSection)
    }

    // MARK: Reloading

    func reloadOpenTabs() {
        _ = view
        isUpdatingSelection = true
        defer { isUpdatingSelection = false }
        outlineView.reloadItem(openTabsSection, reloadChildren: true)
        outlineView.expandItem(openTabsSection)
        selectActiveTab()
    }

    func reloadFolders(expanding folder: FileNode?) {
        _ = view
        // Folders changed: lists for folders that are gone are dropped, new ones get scanned.
        let current = Set((workspace?.folders ?? []).map { ObjectIdentifier($0.root) })
        for key in Array(fileLists.keys) where !current.contains(key) { fileLists[key] = nil; filterResults[key] = nil }
        if isFiltering { applyFilter(filterQuery) ; return }
        isUpdatingSelection = true
        defer { isUpdatingSelection = false }
        outlineView.reloadData()
        outlineView.expandItem(openTabsSection)
        for root in workspace?.folders.map(\.root) ?? [] where root === folder || outlineView.isItemExpanded(root) == false && root === folder {
            outlineView.expandItem(root)
        }
        if let folder { outlineView.expandItem(folder) }
        selectActiveTab()
    }

    private func selectActiveTab() {
        guard let active = workspace?.activeDocument else { outlineView.deselectAll(nil); return }
        let row = outlineView.row(forItem: active)
        if row >= 0 { outlineView.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// Expands the tree down to `url` and selects it.
    func reveal(url: URL) {
        guard let folder = workspace?.folders.first(where: { url.path.hasPrefix($0.url.path + "/") }) else { return }
        var node = folder.root
        outlineView.expandItem(node)
        let parts = url.path.dropFirst(folder.url.path.count + 1).split(separator: "/").map(String.init)
        for part in parts {
            guard let child = node.child(named: part) else { return }
            node = child
            if node.isDirectory { outlineView.expandItem(node) }
        }
        reveal(node)
    }

    func reveal(_ node: FileNode) {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        isUpdatingSelection = true
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        isUpdatingSelection = false
    }

    // MARK: Clicks

    @objc private func rowClicked() {
        let item = outlineView.item(atRow: outlineView.clickedRow)
        if let match = item as? FilterMatch {
            workspace?.openFile(match.url, preview: true)
        } else if let document = item as? TextDocument {
            workspace?.activate(document)
        } else if let node = item as? FileNode {
            if node.isDirectory {
                if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
            } else {
                workspace?.openFile(node.url, preview: true)
            }
        }
    }

    @objc private func rowDoubleClicked() {
        // Double-click, or Return on the selected row.
        let item = outlineView.item(atRow: outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow)
        if let match = item as? FilterMatch {
            workspace?.openFile(match.url, preview: false)
        } else if let node = item as? FileNode, !node.isDirectory {
            workspace?.openFile(node.url, preview: false)
        } else if let document = item as? TextDocument {
            workspace?.makePermanent(document)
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

    private func children(of item: Any?) -> [Any] {
        switch item {
        case nil: return [openTabsSection] + (workspace?.folders.map(\.root) ?? [])
        case let section as SidebarSection where section === openTabsSection:
            let tabs = workspace?.tabs ?? []
            guard isFiltering else { return tabs }
            return tabs.filter { FuzzyMatch.score(filterQuery, $0.displayName ?? "") != nil }
        case let node as FileNode:
            if isFiltering && node.parent == nil { return filterResults[ObjectIdentifier(node)] ?? [] }
            return node.children
        default: return []
        }
    }

    private func isHeader(_ item: Any) -> Bool {
        item is SidebarSection || (item as? FileNode).map { $0.parent == nil } == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { !isHeader(item) }

    // MARK: Cells

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if item is SidebarSection { return 30 }
        if let node = item as? FileNode, node.parent == nil { return 30 }
        return 26
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let section = item as? SidebarSection { return headerCell(section.title) }
        if let node = item as? FileNode, node.parent == nil { return headerCell(node.name.uppercased(), toolTip: node.url.path) }

        let cell = SidebarCell()
        if let document = item as? TextDocument {
            let preview = workspace?.isPreview(document) == true
            let icon = document.isPinned
                ? NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [Theme.current(for: outlineView.effectiveAppearance).accent])))
                : FileIcon.image(for: document.fileURL ?? URL(fileURLWithPath: "/x.\(document.language.extensions.sorted().first ?? "txt")"))
            cell.configure(title: document.displayName ?? "Untitled", icon: icon,
                           italic: preview, badge: document.isDocumentEdited ? "●" : nil)
            cell.toolTip = document.fileURL?.path
        } else if let node = item as? FileNode {
            cell.configure(title: node.name, icon: FileIcon.image(for: node.url, isDirectory: node.isDirectory),
                           italic: false, badge: nil)
            cell.toolTip = node.url.path
        } else if let match = item as? FilterMatch {
            cell.configure(title: match.url.lastPathComponent, icon: FileIcon.image(for: match.url),
                           italic: false, badge: nil, detail: match.folderPath)
            cell.toolTip = match.relativePath
        }
        return cell
    }

    private func headerCell(_ title: String, toolTip: String? = nil) -> NSView {
        let field = NSTextField(labelWithString: title)
        field.font = .systemFont(ofSize: 11, weight: .semibold)
        field.textColor = .secondaryLabelColor
        field.toolTip = toolTip
        let cell = NSTableCellView()
        cell.textField = field
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: Filter

    @objc private func filterChanged(_ sender: NSSearchField) { applyFilter(sender.stringValue) }

    /// Shows only what matches `query` (empty = the normal tree). Folder file lists are
    /// gathered in the background the first time; `waitForScan` does it right away (tests).
    func applyFilter(_ query: String, waitForScan: Bool = false) {
        _ = view
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if filterField.stringValue != query { filterField.stringValue = query }
        filterQuery = trimmed
        guard isFiltering else {
            filterResults = [:]
            fileLists = [:]          // pick up new/deleted files next time
            scanTasks.values.forEach { $0.cancel() }
            scanTasks = [:]
            reloadFolders(expanding: nil)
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
            filterResults[key] = Self.matches(for: trimmed, in: fileLists[key] ?? [], root: folder.url)
        }
        isUpdatingSelection = true
        outlineView.reloadData()
        outlineView.expandItem(openTabsSection)
        for root in workspace?.folders.map(\.root) ?? [] { outlineView.expandItem(root) }
        isUpdatingSelection = false
    }

    /// Best matches first: fuzzy on the file name, or on the path when the query has a "/".
    static func matches(for query: String, in files: [URL], root: URL) -> [FilterMatch] {
        let byPath = query.contains("/")
        var scored: [(FilterMatch, Int)] = []
        for url in files {
            let relative = FolderScanner.relativePath(of: url, in: root)
            guard let score = FuzzyMatch.score(query, byPath ? relative : url.lastPathComponent) else { continue }
            scored.append((FilterMatch(url: url, relativePath: relative), score))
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
        view.window?.makeFirstResponder(filterField)
    }

    /// Return opens the first match; ↓ moves into the list; Esc clears the filter.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let first = visibleFilterItems.first {
                if let match = first as? FilterMatch { workspace?.openFile(match.url, preview: false) }
                else if let document = first as? TextDocument { workspace?.activate(document) }
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if let first = visibleFilterItems.first {
                let row = outlineView.row(forItem: first)
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
                view.window?.makeFirstResponder(outlineView)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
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
        guard let workspace else { return }
        let item = outlineView.item(atRow: outlineView.clickedRow)
        if let document = item as? TextDocument {
            for entry in TabMenu.menu(for: document, workspace: workspace).items {
                entry.menu?.removeItem(entry)
                menu.addItem(entry)
            }
        } else if let match = item as? FilterMatch {
            func add(_ title: String, _ handler: @escaping () -> Void) { menu.addItem(ClosureMenuItem(title: title, handler: handler)) }
            add("Open") { workspace.openFile(match.url, preview: false) }
            add("Reveal in Folder") { [weak self] in self?.clearFilter(); self?.reveal(url: match.url) }
            add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([match.url]) }
            add("Copy Path") { Self.copy(match.url.path) }
        } else if let node = item as? FileNode {
            func add(_ title: String, _ handler: @escaping () -> Void) { menu.addItem(ClosureMenuItem(title: title, handler: handler)) }
            if node.parent == nil, let folder = workspace.folders.first(where: { $0.root === node }) {
                add("Refresh") { [weak self] in node.reload(); self?.outlineView.reloadItem(node, reloadChildren: true) }
                add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                menu.addItem(.separator())
                add("Close Folder") { workspace.closeFolder(folder) }
            } else if node.isDirectory {
                add("Refresh") { [weak self] in node.reload(); self?.outlineView.reloadItem(node, reloadChildren: true) }
                add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                add("Copy Path") { Self.copy(node.url.path) }
            } else {
                add("Open") { workspace.openFile(node.url, preview: false) }
                add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                add("Copy Path") { Self.copy(node.url.path) }
            }
        }
    }

    private static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// Sidebar selection: a soft rounded accent tint with normal (readable) text, whether
/// or not the sidebar has keyboard focus.
final class SidebarRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        let alpha: CGFloat = isEmphasized ? (theme.isDark ? 0.32 : 0.18) : (theme.isDark ? 0.22 : 0.11)
        theme.accent.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Return/Enter opens the selected row, like a double-click.
final class SidebarOutlineView: NSOutlineView {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0, let action = doubleAction {
            NSApp.sendAction(action, to: target, from: self)
            return
        }
        super.keyDown(with: event)
    }
}

/// A file shown by the sidebar filter (name, with its folder path dimmed beside it).
final class FilterMatch {
    let url: URL
    let relativePath: String
    init(url: URL, relativePath: String) {
        self.url = url
        self.relativePath = relativePath
    }
    /// "Sources/App" for "Sources/App/main.swift" (empty at the top level).
    var folderPath: String { (relativePath as NSString).deletingLastPathComponent }
}

/// "OPEN TABS" header.
final class SidebarSection {
    let title: String
    init(title: String) { self.title = title }
}

/// A sidebar row: icon, title (italic for the preview tab), optional ● for unsaved.
final class SidebarCell: NSTableCellView {
    private let badgeField = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 13)
        badgeField.textColor = .secondaryLabelColor
        badgeField.font = .systemFont(ofSize: 9)
        imageView = icon
        textField = title
        for view in [icon, title, badgeField] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeField.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            badgeField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badgeField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Keep text readable on our soft selection (never switch to white).
    override var backgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set { super.backgroundStyle = .normal }
    }

    func configure(title: String, icon: NSImage?, italic: Bool, badge: String?, detail: String? = nil) {
        let font = NSFont.systemFont(ofSize: 13)
        textField?.font = italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
        textField?.textColor = .labelColor
        if let detail, !detail.isEmpty {
            let text = NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            text.append(NSAttributedString(string: "  " + detail, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]))
            textField?.attributedStringValue = text
        } else {
            textField?.stringValue = title
        }
        imageView?.image = icon
        badgeField.stringValue = badge ?? ""
        badgeField.isHidden = badge == nil
        setAccessibilityLabel(title + (badge != nil ? ", unsaved" : ""))
    }
}
