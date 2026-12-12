import AppKit
import NimoCore

/// One button the tool strip can show.
@MainActor
struct StripTool {
    enum Kind {
        /// Sent along the responder chain (enabled only when something can handle it).
        case action(Selector)
        /// Handled by the strip itself (settings, text size…).
        case local(@MainActor () -> Void)
        /// On/off: `isOn` gives the state, `run` flips it, `isEnabled` says when it's usable.
        case toggle(isOn: @MainActor () -> Bool, isEnabled: @MainActor () -> Bool, run: @MainActor () -> Void)
        case textTool(String)
        case language
    }

    let id: String
    let title: String
    let symbol: String
    let help: String
    let group: String
    let kind: Kind
    let isDefault: Bool

    /// Every button, in the order they appear (groups are split by a thin line).
    static let all: [StripTool] = {
        // Never `.shared` here: the strip is built while `.shared` is still being created.
        let workspace: @MainActor @Sendable () -> WorkspaceWindowController? = { WorkspaceWindowController.sharedIfCreated }
        var tools: [StripTool] = [
            .init(id: "sidebar", title: "Sidebar", symbol: "sidebar.left", help: "Show or Hide Sidebar (⌃⌘S)", group: "nav",
                  kind: .action(#selector(WorkspaceWindowController.toggleWorkspaceSidebar(_:))), isDefault: true),

            .init(id: "newTab", title: "New Tab", symbol: "plus.square", help: "New Tab (⌘N)", group: "file",
                  kind: .action(#selector(NSDocumentController.newDocument(_:))), isDefault: true),
            .init(id: "open", title: "Open", symbol: "folder", help: "Open a File or Folder (⌘O)", group: "file",
                  kind: .action(#selector(NSDocumentController.openDocument(_:))), isDefault: true),
            .init(id: "openFolder", title: "Open Folder", symbol: "folder.badge.plus", help: "Open Folder… (⇧⌘O)", group: "file",
                  kind: .action(#selector(WorkspaceWindowController.openFolderPanel(_:))), isDefault: true),
            .init(id: "save", title: "Save", symbol: "square.and.arrow.down", help: "Save (⌘S)", group: "file",
                  kind: .action(#selector(NSDocument.save(_:))), isDefault: true),
            .init(id: "saveAs", title: "Save As", symbol: "square.and.arrow.down.on.square", help: "Save As… (⇧⌘S)", group: "file",
                  kind: .action(#selector(NSDocument.saveAs(_:))), isDefault: false),
            .init(id: "closeTab", title: "Close Tab", symbol: "xmark.square", help: "Close Tab (⌘W)", group: "file",
                  kind: .action(#selector(WorkspaceWindowController.closeTab(_:))), isDefault: false),
            .init(id: "print", title: "Print", symbol: "printer", help: "Print… (⌘P)", group: "file",
                  kind: .action(#selector(NSDocument.printDocument(_:))), isDefault: true),

            .init(id: "undo", title: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)", group: "edit",
                  kind: .action(Selector(("undo:"))), isDefault: true),
            .init(id: "redo", title: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", group: "edit",
                  kind: .action(Selector(("redo:"))), isDefault: true),
            .init(id: "cut", title: "Cut", symbol: "scissors", help: "Cut (⌘X)", group: "edit",
                  kind: .action(#selector(NSText.cut(_:))), isDefault: true),
            .init(id: "copy", title: "Copy", symbol: "doc.on.doc", help: "Copy (⌘C)", group: "edit",
                  kind: .action(#selector(NSText.copy(_:))), isDefault: true),
            .init(id: "paste", title: "Paste", symbol: "doc.on.clipboard", help: "Paste (⌘V)", group: "edit",
                  kind: .action(#selector(NSText.paste(_:))), isDefault: true),

            .init(id: "find", title: "Find", symbol: "magnifyingglass", help: "Find and Replace (⌘F)", group: "find",
                  kind: .action(#selector(EditorViewController.showFindBar(_:))), isDefault: true),
            .init(id: "findInFiles", title: "Find in Files", symbol: "doc.text.magnifyingglass", help: "Find in Files (⇧⌘F)", group: "find",
                  kind: .action(#selector(WorkspaceWindowController.showFindInFiles(_:))), isDefault: true),
            .init(id: "goToLine", title: "Go to Line", symbol: "arrow.right.to.line", help: "Go to Line… (⌘L)", group: "find",
                  kind: .action(#selector(EditorViewController.goToLine(_:))), isDefault: true),

            .init(id: "wordWrap", title: "Word Wrap", symbol: "return", help: "Word Wrap (⌥Z)", group: "view",
                  kind: .toggle(isOn: { EditorSettings.wrapLines }, isEnabled: { true }, run: { EditorSettings.wrapLines.toggle() }),
                  isDefault: true),
            .init(id: "invisibles", title: "Show Invisibles", symbol: "paragraphsign", help: "Show Invisibles (⌥⌘I)", group: "view",
                  kind: .toggle(isOn: { EditorSettings.showInvisibles }, isEnabled: { true }, run: { EditorSettings.showInvisibles.toggle() }),
                  isDefault: true),
            .init(id: "lineNumbers", title: "Line Numbers", symbol: "list.number", help: "Line Numbers", group: "view",
                  kind: .toggle(isOn: { EditorSettings.showLineNumbers }, isEnabled: { true }, run: { EditorSettings.showLineNumbers.toggle() }),
                  isDefault: true),
            .init(id: "preview", title: "Markdown Preview", symbol: "eye", help: "Markdown Preview (⇧⌘M)", group: "view",
                  kind: .toggle(isOn: { workspace()?.activeDocument?.editor?.isShowingPreview == true },
                                isEnabled: {
                                    let document = workspace()?.activeDocument
                                    return document?.language.family == .markdown || document?.editor?.isShowingPreview == true
                                },
                                run: { workspace()?.activeDocument?.editor?.toggleMarkdownPreview(nil) }),
                  isDefault: true),

            .init(id: "shiftLeft", title: "Outdent", symbol: "decrease.indent", help: "Shift Left (⌘[)", group: "format",
                  kind: .action(#selector(EditorTextView.shiftLeft(_:))), isDefault: true),
            .init(id: "shiftRight", title: "Indent", symbol: "increase.indent", help: "Shift Right (⌘])", group: "format",
                  kind: .action(#selector(EditorTextView.shiftRight(_:))), isDefault: true),
            .init(id: "language", title: "Language", symbol: "chevron.left.forwardslash.chevron.right", help: "Syntax Language", group: "format",
                  kind: .language, isDefault: true),

            .init(id: "smaller", title: "Smaller Text", symbol: "textformat.size.smaller", help: "Smaller Text (⌘−)", group: "size",
                  kind: .local({ EditorSettings.fontSize -= 1 }), isDefault: true),
            .init(id: "bigger", title: "Bigger Text", symbol: "textformat.size.larger", help: "Bigger Text (⌘+)", group: "size",
                  kind: .local({ EditorSettings.fontSize += 1 }), isDefault: true),

            .init(id: "compare", title: "Compare", symbol: "rectangle.split.2x1", help: "Compare… (⌥⌘C)", group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.compareTabs(_:))), isDefault: true),
            .init(id: "pinTab", title: "Pin Tab", symbol: "pin", help: "Pin or Unpin Tab (⌥⌘P)", group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.togglePinTab(_:))), isDefault: true),
        ]
        let textTools: [(String, String)] = [
            ("json.format", "curlybraces"), ("lines.sort", "arrow.up.arrow.down"),
            ("case.upper", "characters.uppercase"), ("case.lower", "characters.lowercase"),
        ]
        for (id, symbol) in textTools {
            guard let tool = TextTool.with(id: id) else { continue }
            tools.append(.init(id: "tool." + id, title: tool.name, symbol: symbol, help: tool.name, group: "tools",
                               kind: .textTool(id), isDefault: true))
        }
        tools.append(.init(id: "palette", title: "Command Palette", symbol: "command", help: "Command Palette (⇧⌘P)", group: "end",
                           kind: .action(#selector(WorkspaceWindowController.showCommandPalette(_:))), isDefault: true))
        return tools
    }()

    static func with(id: String) -> StripTool? { all.first { $0.id == id } }
}

/// Which buttons are shown, and whether the strip is shown at all (saved in UserDefaults;
/// kept in memory only for tests and scratch runs so they never change your setup).
@MainActor
enum ToolStripConfig {
    static let didChange = Notification.Name("NimoToolStripDidChange")
    /// Only your changes are saved — buttons you added and buttons you removed — so
    /// buttons that become defaults in a later version still show up for you.
    private static let addedKey = "toolStripAdded"
    private static let removedKey = "toolStripRemoved"
    private static let visibleKey = "toolStripVisible"
    /// Before: the whole list was saved, which hid every later default button.
    private static let legacyItemsKey = "toolStripItems"
    /// The defaults when the whole list was saved (to work out what was changed back then).
    static let legacyDefaultIDs = ["sidebar", "newTab", "open", "save", "find", "wordWrap",
                                   "invisibles", "preview", "smaller", "bigger", "palette"]
    private static var memory: [String: Any] = [:]

    private static func value(_ key: String) -> Any? {
        AppDelegate.usesScratchSession ? memory[key] : UserDefaults.standard.object(forKey: key)
    }
    private static func store(_ value: Any?, _ key: String, notify: Bool = true) {
        if AppDelegate.usesScratchSession { memory[key] = value } else { UserDefaults.standard.set(value, forKey: key) }
        if notify { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    static var defaultIDs: [String] { StripTool.all.filter(\.isDefault).map(\.id) }

    /// Turns an old saved whole list into "added" and "removed" (once).
    static func migrateLegacyList() {
        guard let legacy = value(legacyItemsKey) as? [String] else { return }
        let old = Set(legacyDefaultIDs), chosen = Set(legacy)
        store(Array(chosen.subtracting(old)).sorted(), addedKey, notify: false)
        store(Array(old.subtracting(chosen)).sorted(), removedKey, notify: false)
        store(nil, legacyItemsKey, notify: false)
    }

    private static var added: Set<String> { Set(value(addedKey) as? [String] ?? []) }
    private static var removed: Set<String> { Set(value(removedKey) as? [String] ?? []) }

    /// Shown buttons, in strip order.
    static var itemIDs: [String] {
        migrateLegacyList()
        let shown = Set(defaultIDs).subtracting(removed).union(added)
        return StripTool.all.map(\.id).filter(shown.contains)
    }

    static var isVisible: Bool {
        get { value(visibleKey) as? Bool ?? true }
        set { store(newValue, visibleKey) }
    }

    /// Shows or hides one button.
    static func toggle(_ id: String) {
        migrateLegacyList()
        var added = added, removed = removed
        let isDefault = defaultIDs.contains(id)
        if itemIDs.contains(id) {
            added.remove(id)
            if isDefault { removed.insert(id) }
        } else {
            removed.remove(id)
            if !isDefault { added.insert(id) }
        }
        store(added.sorted(), addedKey, notify: false)
        store(removed.sorted(), removedKey)
    }

    static func reset() {
        store(nil, addedKey, notify: false)
        store(nil, legacyItemsKey, notify: false)
        store(nil, removedKey)
    }

    /// For tests: pretend an old version saved this whole list.
    static func setLegacyListForTesting(_ ids: [String]) {
        store(nil, addedKey, notify: false)
        store(nil, removedKey, notify: false)
        store(ids, legacyItemsKey)
    }
}

/// The "Toolbar Buttons" menu (right-click the strip, or View ▸ Toolbar Buttons).
@MainActor
final class ToolStripMenu: NSObject, NSMenuDelegate {
    static let shared = ToolStripMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fill(menu)
    }

    func fill(_ menu: NSMenu) {
        let shown = Set(ToolStripConfig.itemIDs)
        var group = StripTool.all.first?.group
        for tool in StripTool.all {
            if tool.group != group { menu.addItem(.separator()); group = tool.group }
            let item = ClosureMenuItem(title: tool.title) { ToolStripConfig.toggle(tool.id) }
            item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
            item.state = shown.contains(tool.id) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Reset to Default Buttons") { ToolStripConfig.reset() })
        menu.addItem(ClosureMenuItem(title: "Hide Toolbar") { ToolStripConfig.isVisible = false })
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Toolbar Buttons")
        fill(menu)
        return menu
    }
}

/// The slim tool strip above the tabs: flat icons, no bubbles, same colour as the tab row.
/// The first row sits in the title bar row (in line with the traffic lights). When the
/// window is too narrow for every button, whole groups move down to a second (third…) row
/// and the strip grows taller — the tabs simply move down with it.
@MainActor
final class ToolStripView: NSView {
    static let buttonSize: CGFloat = 26
    static let dividerWidth: CGFloat = 9
    static let spacing: CGFloat = 2
    static let rowPitch: CGFloat = 32
    private static let margin: CGFloat = 10
    private static let gapBeforeTrailing: CGFloat = 8
    private static let bottomPadding: CGFloat = 22
    /// Height of a one-row strip (first row centred in a 32-point title bar).
    static let height: CGFloat = 38

    private(set) var buttons: [String: StripButton] = [:]
    /// Left-side buttons in their groups, in order; `dividers[i]` sits before `groups[i + 1]`.
    private var groups: [[StripButton]] = []
    private var dividers: [StripDivider] = []
    /// Buttons kept at the right end of the first row (the command palette).
    private var trailingButtons: [StripButton] = []
    /// Button ids on each row, as last laid out.
    private(set) var rows: [[String]] = [[]]
    private var firstRowCenter: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: ToolStripConfig.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFromNotification), name: EditorSettings.didChange, object: nil)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Toolbar")
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override var isFlipped: Bool { true }

    @objc func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        buttons = [:]
        groups = []
        dividers = []
        trailingButtons = []
        var lastGroup: String?
        for id in ToolStripConfig.itemIDs {
            guard let tool = StripTool.with(id: id) else { continue }
            let button = StripButton(tool: tool)
            button.target = self
            button.action = #selector(buttonClicked(_:))
            buttons[id] = button
            addSubview(button)
            if tool.group == "end" {
                trailingButtons.append(button)
            } else if tool.group == lastGroup {
                groups[groups.count - 1].append(button)
            } else {
                if lastGroup != nil {
                    let divider = StripDivider(frame: NSRect(x: 0, y: 0, width: Self.dividerWidth, height: 16))
                    dividers.append(divider)
                    addSubview(divider)
                }
                groups.append([button])
                lastGroup = tool.group
            }
        }
        refresh()
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    // MARK: Rows

    private struct Slot {
        let view: NSView
        let row: Int
        let x: CGFloat
    }

    /// Where every button and divider goes for a strip `width` wide whose first row starts
    /// at `startX`. Groups stay together; a group only splits if it's wider than a row.
    private func arrange(width: CGFloat, startX: CGFloat) -> (slots: [Slot], rowCount: Int) {
        let size = Self.buttonSize, gap = Self.spacing
        let trailingWidth = trailingButtons.isEmpty ? 0
            : CGFloat(trailingButtons.count) * (size + gap) - gap + Self.gapBeforeTrailing
        func limit(_ row: Int) -> CGFloat { width - Self.margin - (row == 0 ? trailingWidth : 0) }
        let separator = gap + Self.dividerWidth + gap

        var slots: [Slot] = []
        var row = 0
        var x = startX
        var rowIsEmpty = true
        for (index, group) in groups.enumerated() {
            let groupWidth = CGFloat(group.count) * (size + gap) - gap
            let lead = rowIsEmpty ? 0 : separator
            if !rowIsEmpty && x + lead + groupWidth > limit(row) {
                row += 1; x = startX; rowIsEmpty = true
            }
            if !rowIsEmpty, index > 0 {
                slots.append(Slot(view: dividers[index - 1], row: row, x: x + gap))
                x += separator
            }
            for button in group {
                if !rowIsEmpty && x + (slots.last?.view is StripDivider ? 0 : gap) + size > limit(row) {
                    row += 1; x = startX; rowIsEmpty = true        // group wider than a whole row
                }
                if !rowIsEmpty && !(slots.last?.view is StripDivider) { x += gap }
                slots.append(Slot(view: button, row: row, x: x))
                x += size
                rowIsEmpty = false
            }
        }
        return (slots, row + 1)
    }

    /// Button ids per row for a strip `width` wide (first row starting at the left margin).
    func rows(forWidth width: CGFloat) -> [[String]] {
        let result = arrange(width: width, startX: Self.margin)
        var rows = Array(repeating: [String](), count: result.rowCount)
        for slot in result.slots { if let button = slot.view as? StripButton { rows[slot.row].append(button.tool.id) } }
        return rows
    }

    static func height(rows: Int, firstRowCenter: CGFloat = 16) -> CGFloat {
        firstRowCenter + CGFloat(max(rows, 1) - 1) * rowPitch + bottomPadding
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height(rows: rows.count, firstRowCenter: firstRowCenter))
    }

    override func layout() {
        super.layout()
        // First row: centred on the traffic lights (the middle of the title bar), and clear
        // of them when the strip reaches the window's left edge (sidebar hidden).
        var startX = Self.margin
        if let window, let zoom = window.standardWindowButton(.zoomButton) {
            let titleBarHeight = window.frame.height - window.contentLayoutRect.maxY
            if titleBarHeight > 0 { firstRowCenter = (titleBarHeight / 2).rounded() }
            let lights = zoom.convert(zoom.bounds, to: self)
            if lights.maxX > 0 { startX = lights.maxX + 12 }
        }
        let result = arrange(width: bounds.width, startX: startX)
        let size = Self.buttonSize
        var placed = Set<ObjectIdentifier>()
        var newRows = Array(repeating: [String](), count: result.rowCount)
        for slot in result.slots {
            let center = firstRowCenter + CGFloat(slot.row) * Self.rowPitch
            let height = slot.view is StripDivider ? 16 : size
            slot.view.frame = NSRect(x: slot.x, y: (center - height / 2).rounded(), width: slot.view is StripDivider ? Self.dividerWidth : size, height: height)
            slot.view.isHidden = false
            placed.insert(ObjectIdentifier(slot.view))
            if let button = slot.view as? StripButton { newRows[slot.row].append(button.tool.id) }
        }
        for divider in dividers where !placed.contains(ObjectIdentifier(divider)) { divider.isHidden = true }
        var x = bounds.width - Self.margin
        for button in trailingButtons.reversed() {
            x -= size
            button.frame = NSRect(x: x, y: (firstRowCenter - size / 2).rounded(), width: size, height: size)
            x -= Self.spacing
        }
        if newRows != rows {
            let heightChanged = newRows.count != rows.count
            rows = newRows
            // A size change made during a layout pass is only picked up by the next one.
            if heightChanged { DispatchQueue.main.async { [self] in invalidateIntrinsicContentSize() } }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    // MARK: Actions

    @objc func buttonClicked(_ sender: StripButton) {
        switch sender.tool.kind {
        case .action(let action):
            NSApp.sendAction(action, to: nil, from: sender)
        case .local(let run):
            run()
        case .toggle(_, _, let run):
            run()
        case .textTool(let id):
            guard let tool = TextTool.with(id: id) else { return }
            WorkspaceWindowController.shared.activeDocument?.editor?.apply(tool)
        case .language:
            let menu = NSMenu(title: "Language")
            FormatMenus.languageItems().forEach(menu.addItem)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
        }
        refresh()
    }

    @objc private func refreshFromNotification() { refresh() }

    /// On/off states and which buttons can be used right now.
    func refresh() {
        let hasEditor = WorkspaceWindowController.sharedIfCreated?.activeDocument?.editor != nil
        for button in buttons.values {
            switch button.tool.kind {
            case .action(let action):
                button.isEnabled = NSApp.target(forAction: action, to: nil, from: button) != nil
            case .local:
                button.isEnabled = true
            case .toggle(let isOn, let isEnabled, _):
                button.isOn = isOn()
                button.isEnabled = isEnabled()
            case .textTool, .language:
                button.isEnabled = hasEditor
            }
        }
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { super.mouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { ToolStripMenu.shared.makeMenu() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.current(for: effectiveAppearance).tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        buttons.values.forEach { $0.updateLook() }
    }
}

/// A thin vertical line between button groups.
final class StripDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.current(for: effectiveAppearance).separator.setFill()
        NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
    }
}

/// A flat icon button: no border; a soft square on hover; teal icon and tint when on.
@MainActor
final class StripButton: NSButton {
    let tool: StripTool
    var isOn = false { didSet { if isOn != oldValue { updateLook() } } }
    private var isHovered = false { didSet { needsDisplay = true } }

    init(tool: StripTool) {
        self.tool = tool
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        toolTip = tool.help
        setAccessibilityLabel(tool.title)
        frame = NSRect(x: 0, y: 0, width: ToolStripView.buttonSize, height: ToolStripView.buttonSize)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        updateLook()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override var isEnabled: Bool { didSet { updateLook() } }
    override var mouseDownCanMoveWindow: Bool { false }
    /// No hidden padding: the hover square is exactly the button.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    func updateLook() {
        let theme = Theme.current(for: effectiveAppearance)
        contentTintColor = isOn && isEnabled ? theme.accent : .secondaryLabelColor
        alphaValue = isEnabled ? 1 : 0.35
        setAccessibilityValue(isOn)
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        if isEnabled && isOn {
            theme.accent.withAlphaComponent(theme.isDark ? 0.16 : 0.12).setFill()
            shape.fill()
        } else if isEnabled && (isHovered || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : (theme.isDark ? 0.08 : 0.06)).setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLook()
    }
}
