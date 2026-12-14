import AppKit
import NimoCore

/// View ▸ Preview for data files, beside the text: CSV/TSV as a table with aligned columns,
/// JSON as a tree you can fold (keys in the written order) with Copy Path and Copy Value.
/// Follows edits (half a second after typing stops).
@MainActor
final class DataPreviewView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation {
    enum Mode { case table, tree }

    private(set) var mode: Mode = .table
    let summaryLabel = NSTextField(labelWithString: "")
    let headerCheckbox = NSButton(checkboxWithTitle: String(localized: "First row is the header"), target: nil, action: nil)
    let tableView = NSTableView()
    let outlineView = NSOutlineView()
    private let tableScroll = NSScrollView()
    private let treeScroll = NSScrollView()
    private(set) var table: CSVTable?
    private(set) var root: JSONNode?
    private var renderTask: Task<Void, Never>?
    /// Bigger texts aren't previewed (the editor is slow with them anyway).
    static let maxLength = 20_000_000

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private func build() {
        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerCheckbox.state = .on
        headerCheckbox.controlSize = .small
        headerCheckbox.font = .systemFont(ofSize: 11)
        headerCheckbox.target = self
        headerCheckbox.action = #selector(headerToggled(_:))
        let top = NSStackView(views: [summaryLabel, NSView(), headerCheckbox])
        top.orientation = .horizontal
        top.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        top.translatesAutoresizingMaskIntoConstraints = false
        addSubview(top)

        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.gridStyleMask = []
        tableView.rowHeight = 22
        tableView.intercellSpacing = NSSize(width: 10, height: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = true
        tableView.setAccessibilityLabel(String(localized: "Table preview"))
        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true

        let keyColumn = NSTableColumn(identifier: .init("key"))
        keyColumn.title = String(localized: "Key")
        keyColumn.width = 220
        keyColumn.minWidth = 120
        keyColumn.resizingMask = .userResizingMask
        let valueColumn = NSTableColumn(identifier: .init("value"))
        valueColumn.title = String(localized: "Value")
        valueColumn.width = 320
        outlineView.addTableColumn(keyColumn)
        outlineView.addTableColumn(valueColumn)
        outlineView.outlineTableColumn = keyColumn
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.rowHeight = 22
        outlineView.style = .plain
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(treeDoubleClicked(_:))
        outlineView.setAccessibilityLabel(String(localized: "JSON tree"))
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Copy Path"), action: #selector(copyPath(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Copy Value"), action: #selector(copyValue(_:)), keyEquivalent: "")
        for item in menu.items { item.target = self }
        outlineView.menu = menu
        treeScroll.documentView = outlineView
        treeScroll.hasVerticalScroller = true
        treeScroll.autohidesScrollers = true

        for scroll in [tableScroll, treeScroll] {
            scroll.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 4),
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 22),
        ])
        setMode(.table)
    }

    /// The editor's background, and the tab-bar colour behind the summary line.
    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.background.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.tabBarBackground.setFill()
        NSRect(x: 0, y: bounds.height - 30, width: bounds.width, height: 30).intersection(dirtyRect).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    /// The key column about 40% of the width (until the user drags it).
    private var keyColumnSizedFor: CGFloat = 0
    private func sizeKeyColumn() {
        guard mode == .tree, bounds.width > 0, abs(bounds.width - keyColumnSizedFor) > 1,
              let column = outlineView.tableColumns.first else { return }
        keyColumnSizedFor = bounds.width
        column.width = max(140, min(320, bounds.width * 0.4))
    }

    override func layout() {
        super.layout()
        sizeKeyColumn()
    }

    func setMode(_ mode: Mode) {
        self.mode = mode
        tableScroll.isHidden = mode != .table
        treeScroll.isHidden = mode != .tree
        headerCheckbox.isHidden = mode != .table
    }

    // MARK: Rendering

    /// Shows `text` (parsed in the background for big texts). `completion` is for tests.
    func render(_ text: String, completion: (@MainActor () -> Void)? = nil) {
        renderTask?.cancel()
        guard (text as NSString).length <= Self.maxLength else {
            summaryLabel.stringValue = String(localized: "Too large to preview")
            completion?()
            return
        }
        if mode == .table {
            renderTask = Task { [weak self] in
                let table = await Task.detached(priority: .userInitiated) { CSVTable.parse(text) }.value
                guard let self, !Task.isCancelled else { return }
                self.show(table)
                completion?()
            }
        } else {
            renderTask = Task { [weak self] in
                let node: JSONNode? = await Task.detached(priority: .userInitiated) { () -> JSONNode? in
                    try? JSONNode.parse(text)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.show(node)
                completion?()
            }
        }
    }

    /// Re-renders shortly after typing stops.
    func setNeedsRender(_ text: @escaping @MainActor () -> String) {
        renderTask?.cancel()
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.render(text())
        }
    }

    private var hasHeader: Bool { headerCheckbox.state == .on }

    private func show(_ table: CSVTable) {
        self.table = table
        for column in tableView.tableColumns.reversed() { tableView.removeTableColumn(column) }
        let count = min(table.columnCount, 500)
        let header = hasHeader ? table.rows.first ?? [] : []
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let sample = table.rows.prefix(200)
        for index in 0..<count {
            let column = NSTableColumn(identifier: .init("c\(index)"))
            column.title = index < header.count && !header[index].isEmpty ? header[index] : String(localized: "Column \(index + 1)")
            // As wide as the widest of the first rows (within reason).
            let widest = sample.map { $0.count > index ? $0[index].count : 0 }.max() ?? 0
            let advance = ("0" as NSString).size(withAttributes: [.font: font]).width   // monospaced: every character this wide
            column.width = min(max(CGFloat(max(widest, column.title.count)) * advance + 24, 44), 360)
            // Numbers are right-aligned: so is their heading.
            let numeric = sample.dropFirst(hasHeader ? 1 : 0).prefix(50).allSatisfy { row in
                index >= row.count || row[index].isEmpty || Double(row[index].trimmingCharacters(in: .whitespaces)) != nil
            }
            if numeric { column.headerCell.alignment = .right }
            tableView.addTableColumn(column)
        }
        tableView.reloadData()
        let rows = dataRowCount.formatted()
        summaryLabel.stringValue = String(localized: "\(rows) rows × \(count) columns") + (table.isTruncated ? " " + String(localized: "(first 100,000 rows)") : "")
    }

    private var dataRowCount: Int { max(0, (table?.rows.count ?? 0) - (hasHeader ? 1 : 0)) }

    private func show(_ node: JSONNode?) {
        root = node
        outlineView.reloadData()
        if let node {
            // The first level open; the key column about 40% of the width.
            for item in topLevel where !item.children.isEmpty && topLevel.count <= 20 { outlineView.expandItem(item) }
            sizeKeyColumn()
            let shape: String
            switch node.kind {
            case .object: shape = node.children.count == 1 ? String(localized: "Object, 1 key") : String(localized: "Object, \(node.children.count) keys")
            case .array: shape = node.children.count == 1 ? String(localized: "Array, 1 item") : String(localized: "Array, \(node.children.count) items")
            default: shape = String(localized: "A single value")
            }
            summaryLabel.stringValue = shape + "  ·  " + String(localized: "Right-click a row to copy its path or value")
        } else {
            summaryLabel.stringValue = String(localized: "Not valid JSON yet")
        }
    }

    @objc private func headerToggled(_ sender: Any?) {
        if let table { show(table) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { dataRowCount }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let table, let id = tableColumn?.identifier.rawValue, let index = Int(id.dropFirst()) else { return nil }
        let fields = table.rows[row + (hasHeader ? 1 : 0)]
        let cell = tableView.makeView(withIdentifier: .init("cell"), owner: nil) as? NSTableCellView ?? {
            let field = NSTextField(labelWithString: "")
            field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            let cell = verticallyCentered(field, identifier: .init("cell"), leading: 2, trailing: 2)
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2).isActive = true
            return cell
        }()
        guard let field = cell.textField else { return cell }
        let value = index < fields.count ? fields[index] : ""
        field.stringValue = value.replacingOccurrences(of: "\n", with: " ⏎ ")
        field.alignment = Double(value.trimmingCharacters(in: .whitespaces)) != nil ? .right : .left
        field.toolTip = value.count > 40 ? value : nil
        return cell
    }

    // MARK: Tree

    /// The tree starts with the top-level keys (or items); a single value is one row.
    private var topLevel: [JSONNode] {
        guard let root else { return [] }
        return root.children.isEmpty ? [root] : root.children
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? JSONNode else { return topLevel.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? JSONNode else { return topLevel[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? JSONNode).map { !$0.children.isEmpty } ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? JSONNode else { return nil }
        let isKey = tableColumn?.identifier.rawValue == "key"
        let cell = outlineView.makeView(withIdentifier: .init(isKey ? "key" : "value"), owner: nil) as? NSTableCellView ?? {
            let field = NSTextField(labelWithString: "")
            field.font = .monospacedSystemFont(ofSize: 11, weight: isKey ? .medium : .regular)
            field.lineBreakMode = .byTruncatingTail
            return verticallyCentered(field, identifier: .init(isKey ? "key" : "value"), leading: 2)
        }()
        guard let field = cell.textField else { return cell }
        let theme = Theme.current(for: effectiveAppearance)
        if isKey {
            field.stringValue = node.key ?? node.index.map { "[\($0)]" } ?? String(localized: "(root)")
            field.textColor = node.index != nil ? .secondaryLabelColor : .labelColor
        } else {
            field.stringValue = node.displayValue.replacingOccurrences(of: "\n", with: "⏎")
            switch node.kind {
            case .string: field.textColor = theme.color(for: .string)
            case .number: field.textColor = theme.color(for: .number)
            case .bool, .null: field.textColor = theme.color(for: .constant)
            case .object, .array: field.textColor = .secondaryLabelColor
            }
        }
        field.toolTip = node.path
        return cell
    }

    @objc private func treeDoubleClicked(_ sender: Any?) {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) else { return }
        if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
    }

    /// The clicked (right-click) or selected node.
    var chosenNode: JSONNode? {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        return outlineView.item(atRow: row) as? JSONNode
    }

    @objc func copyPath(_ sender: Any?) {
        guard let node = chosenNode else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.path, forType: .string)
    }

    @objc func copyValue(_ sender: Any?) {
        guard let node = chosenNode else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.kind == .string ? node.displayValue : node.json, forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { chosenNode != nil }

    /// Waits for a render in progress (tests).
    func waitForRender() async { await renderTask?.value }
}
