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

    /// Every button, in the order they appear (groups are split by a thin line). The everyday
    /// ones are shown at first (`isDefault`); the rest are one click away: the Customize
    /// button at the right end of the strip, or View ▸ Customize Toolbar….
    static let all: [StripTool] = {
        // Never `.shared` here: the strip is built while `.shared` is still being created.
        let workspace: @MainActor @Sendable () -> WorkspaceWindowController? = { WorkspaceWindowController.sharedIfCreated }
        var tools: [StripTool] = [
            .init(id: "sidebar", title: String(localized: "Sidebar"), symbol: "sidebar.left", help: String(localized: "Show or Hide Sidebar (⌃⌘S)"), group: "nav",
                  kind: .action(#selector(WorkspaceWindowController.toggleWorkspaceSidebar(_:))), isDefault: true),

            .init(id: "newTab", title: String(localized: "New Tab"), symbol: "plus.square", help: String(localized: "New Tab (⌘N)"), group: "file",
                  kind: .action(#selector(NSDocumentController.newDocument(_:))), isDefault: true),
            .init(id: "open", title: String(localized: "Open"), symbol: "folder", help: String(localized: "Open a File or Folder (⌘O)"), group: "file",
                  kind: .action(#selector(NSDocumentController.openDocument(_:))), isDefault: true),
            .init(id: "openFolder", title: String(localized: "Open Folder"), symbol: "folder.badge.plus", help: String(localized: "Open Folder… (⇧⌘O)"), group: "file",
                  kind: .action(#selector(WorkspaceWindowController.openFolderPanel(_:))), isDefault: true),
            .init(id: "save", title: String(localized: "Save"), symbol: "square.and.arrow.down", help: String(localized: "Save (⌘S)"), group: "file",
                  kind: .action(#selector(NSDocument.save(_:))), isDefault: true),
            .init(id: "saveAs", title: String(localized: "Save As"), symbol: "square.and.arrow.down.on.square", help: String(localized: "Save As… (⇧⌘S)"), group: "file",
                  kind: .action(#selector(NSDocument.saveAs(_:))), isDefault: false),
            .init(id: "closeTab", title: String(localized: "Close Tab"), symbol: "xmark.square", help: String(localized: "Close Tab (⌘W)"), group: "file",
                  kind: .action(#selector(WorkspaceWindowController.closeTab(_:))), isDefault: false),
            .init(id: "print", title: String(localized: "Print"), symbol: "printer", help: String(localized: "Print… (⌘P)"), group: "file",
                  kind: .action(#selector(NSDocument.printDocument(_:))), isDefault: false),

            .init(id: "undo", title: String(localized: "Undo"), symbol: "arrow.uturn.backward", help: String(localized: "Undo (⌘Z)"), group: "edit",
                  kind: .action(Selector(("undo:"))), isDefault: true),
            .init(id: "redo", title: String(localized: "Redo"), symbol: "arrow.uturn.forward", help: String(localized: "Redo (⇧⌘Z)"), group: "edit",
                  kind: .action(Selector(("redo:"))), isDefault: true),
            .init(id: "cut", title: String(localized: "Cut"), symbol: "scissors", help: String(localized: "Cut (⌘X)"), group: "edit",
                  kind: .action(#selector(NSText.cut(_:))), isDefault: false),
            .init(id: "copy", title: String(localized: "Copy"), symbol: "doc.on.doc", help: String(localized: "Copy (⌘C)"), group: "edit",
                  kind: .action(#selector(NSText.copy(_:))), isDefault: false),
            .init(id: "paste", title: String(localized: "Paste"), symbol: "doc.on.clipboard", help: String(localized: "Paste (⌘V)"), group: "edit",
                  kind: .action(#selector(NSText.paste(_:))), isDefault: false),

            .init(id: "find", title: String(localized: "Find"), symbol: "magnifyingglass", help: String(localized: "Find (⌘F) · Find and Replace (⌥⌘F)"), group: "find",
                  kind: .action(#selector(EditorViewController.showFindBar(_:))), isDefault: true),
            .init(id: "findInFiles", title: String(localized: "Find in Files"), symbol: "doc.text.magnifyingglass", help: String(localized: "Find in Files (⇧⌘F)"), group: "find",
                  kind: .action(#selector(WorkspaceWindowController.showFindInFiles(_:))), isDefault: true),
            .init(id: "goToLine", title: String(localized: "Go to Line"), symbol: "arrow.right.to.line", help: String(localized: "Go to Line… (⌘L)"), group: "find",
                  kind: .action(#selector(EditorViewController.goToLine(_:))), isDefault: true),

            .init(id: "wordWrap", title: String(localized: "Word Wrap"), symbol: "return", help: String(localized: "Word Wrap (⌥⌘Z)"), group: "view",
                  kind: .toggle(isOn: { EditorSettings.wrapLines }, isEnabled: { true }, run: { EditorSettings.wrapLines.toggle() }),
                  isDefault: true),
            .init(id: "invisibles", title: String(localized: "Show Invisibles"), symbol: "paragraphsign", help: String(localized: "Show Invisibles (⌥⌘I)"), group: "view",
                  kind: .toggle(isOn: { EditorSettings.showInvisibles }, isEnabled: { true }, run: { EditorSettings.showInvisibles.toggle() }),
                  isDefault: true),
            .init(id: "lineNumbers", title: String(localized: "Line Numbers"), symbol: "list.number", help: String(localized: "Line Numbers"), group: "view",
                  kind: .toggle(isOn: { EditorSettings.showLineNumbers }, isEnabled: { true }, run: { EditorSettings.showLineNumbers.toggle() }),
                  isDefault: false),
            .init(id: "preview", title: String(localized: "Preview"), symbol: "eye", help: String(localized: "Preview: Markdown, a CSV table, a JSON tree or an SVG picture (⇧⌘M)"), group: "view",
                  kind: .toggle(isOn: { workspace()?.activeDocument?.editor?.isShowingPreview == true },
                                isEnabled: {
                                    let editor = workspace()?.activeDocument?.editor
                                    return editor?.previewKind != nil || editor?.isShowingPreview == true
                                },
                                run: { workspace()?.activeDocument?.editor?.toggleMarkdownPreview(nil) }),
                  isDefault: true),
            .init(id: "split", title: String(localized: "Split Editor"), symbol: "rectangle.split.2x1", help: String(localized: "Split Editor: two tabs side by side (⌘\\)"), group: "view",
                  kind: .toggle(isOn: { workspace()?.isSplit == true },
                                isEnabled: { workspace()?.activeDocument != nil },
                                run: { workspace()?.toggleSplitEditor(nil) }),
                  isDefault: true),

            .init(id: "shiftLeft", title: String(localized: "Outdent"), symbol: "decrease.indent", help: String(localized: "Shift Left (⌘[)"), group: "format",
                  kind: .action(#selector(EditorTextView.shiftLeft(_:))), isDefault: false),
            .init(id: "shiftRight", title: String(localized: "Indent"), symbol: "increase.indent", help: String(localized: "Shift Right (⌘])"), group: "format",
                  kind: .action(#selector(EditorTextView.shiftRight(_:))), isDefault: false),
            .init(id: "language", title: String(localized: "Language"), symbol: "chevron.left.forwardslash.chevron.right", help: String(localized: "Syntax Language"), group: "format",
                  kind: .language, isDefault: true),

            .init(id: "smaller", title: String(localized: "Smaller Text"), symbol: "textformat.size.smaller", help: String(localized: "Smaller Text (⌘−)"), group: "size",
                  kind: .local({ EditorSettings.fontSize -= 1 }), isDefault: true),
            .init(id: "bigger", title: String(localized: "Bigger Text"), symbol: "textformat.size.larger", help: String(localized: "Bigger Text (⌘+)"), group: "size",
                  kind: .local({ EditorSettings.fontSize += 1 }), isDefault: true),

            .init(id: "compare", title: String(localized: "Compare"), symbol: "rectangle.split.2x1", help: String(localized: "Compare… (⌥⌘C)"), group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.compareTabs(_:))), isDefault: true),
            .init(id: "history", title: String(localized: "Version History"), symbol: "clock.arrow.circlepath",
                  help: String(localized: "Version History… (⌥⌘Y)"), group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.showVersionHistory(_:))), isDefault: true),
            .init(id: "pinTab", title: String(localized: "Pin Tab"), symbol: "pin", help: String(localized: "Pin or Unpin Tab (⌥⌘P)"), group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.togglePinTab(_:))), isDefault: false),
        ]
        let textTools: [(String, String)] = [
            ("json.format", "curlybraces"), ("lines.sort", "arrow.up.arrow.down"),
            ("case.upper", "characters.uppercase"), ("case.lower", "characters.lowercase"),
        ]
        for (id, symbol) in textTools {
            guard let tool = TextTool.with(id: id) else { continue }
            tools.append(.init(id: "tool." + id, title: tool.name, symbol: symbol, help: tool.name, group: "tools",
                               kind: .textTool(id), isDefault: false))
        }
        tools.append(.init(id: "palette", title: String(localized: "Command Palette"), symbol: "command", help: String(localized: "Command Palette (⌘K)"), group: "end",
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
        menu.addItem(ClosureMenuItem(title: String(localized: "Reset to Default Buttons")) { ToolStripConfig.reset() })
        menu.addItem(ClosureMenuItem(title: String(localized: "Hide Toolbar")) { ToolStripConfig.isVisible = false })
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Toolbar Buttons"))
        fill(menu)
        return menu
    }
}

/// The slim tool strip above the tabs: flat icons, no bubbles, same colour as the tab row.
/// It sits in the title bar row (in line with the traffic lights) and is always one row:
/// when the window is too narrow for every button, whole groups from the end move into
/// the » menu, like Safari's and Xcode's toolbars.
@MainActor
final class ToolStripView: NSView {
    static let buttonSize: CGFloat = 26
    static let dividerWidth: CGFloat = 9
    static let spacing: CGFloat = 2
    private static let margin: CGFloat = 10
    private static let gapBeforeTrailing: CGFloat = 8
    private static let gapBeforeOverflow: CGFloat = 6
    private static let bottomPadding: CGFloat = 22
    /// Height of the strip (its row centred in a 32-point title bar).
    static let height: CGFloat = 38

    private(set) var buttons: [String: StripButton] = [:]
    /// Left-side buttons in their groups, in order; `dividers[i]` sits before `groups[i + 1]`.
    private var groups: [[StripButton]] = []
    private var dividers: [StripDivider] = []
    /// Buttons kept at the right end (the command palette).
    private var trailingButtons: [StripButton] = []
    /// » : the buttons that don't fit, as a menu.
    let overflowButton = StripButton(tool: StripTool(id: "overflow", title: String(localized: "More Buttons"), symbol: "chevron.right.2",
                                                     help: String(localized: "More buttons"), group: "overflow", kind: .local({}), isDefault: false))
    /// Always at the right end: the list of every button, to show or hide each one (so people
    /// find out the toolbar can be changed).
    let customizeButton = StripButton(tool: StripTool(id: "customize", title: String(localized: "Customize Toolbar"), symbol: "slider.horizontal.3",
                                                      help: String(localized: "Customize Toolbar…"), group: "customize", kind: .local({}), isDefault: false))
    /// Ids of the buttons in the » menu, as last laid out.
    private(set) var overflowIDs: [String] = []
    private var firstRowCenter: CGFloat = 16
    /// A hairline along the bottom, for when nothing sits under the strip (no tab row).
    var drawsBottomLine = false { didSet { if drawsBottomLine != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        overflowButton.target = self
        overflowButton.action = #selector(showOverflowMenu(_:))
        overflowButton.setAccessibilityLabel(String(localized: "More toolbar buttons"))
        customizeButton.target = self
        customizeButton.action = #selector(showCustomizeMenu(_:))
        customizeButton.setAccessibilityLabel(String(localized: "Customize Toolbar"))
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: ToolStripConfig.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFromNotification), name: EditorSettings.didChange, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Toolbar"))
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
        addSubview(overflowButton)
        addSubview(customizeButton)
        refresh()
        needsLayout = true
    }

    // MARK: Layout

    private struct Plan {
        var slots: [(view: NSView, x: CGFloat)] = []
        var overflow: [StripButton] = []
        var overflowX: CGFloat = 0
    }

    /// Where every button and divider goes in a strip `width` wide whose row starts at
    /// `startX`. Groups stay together: once one doesn't fit, it and every later group go
    /// into the » menu (so the order never changes).
    private func plan(width: CGFloat, startX: CGFloat) -> Plan {
        let size = Self.buttonSize, gap = Self.spacing
        let separator = gap + Self.dividerWidth + gap
        func groupWidth(_ group: [StripButton]) -> CGFloat { CGFloat(group.count) * (size + gap) - gap }
        // The trailing buttons (command palette) and the Customize button, at the right end.
        let trailingWidth = CGFloat(trailingButtons.count + 1) * (size + gap) - gap + Self.gapBeforeTrailing
        let total = groups.enumerated().reduce(CGFloat(0)) { $0 + groupWidth($1.element) + ($1.offset > 0 ? separator : 0) }
        var limit = width - Self.margin - trailingWidth
        if startX + total > limit { limit -= Self.gapBeforeOverflow + size }     // room for »

        var plan = Plan()
        var x = startX
        var isFull = false
        for (index, group) in groups.enumerated() {
            if isFull { plan.overflow += group; continue }
            let lead = plan.slots.isEmpty ? 0 : separator
            if x + lead + groupWidth(group) <= limit {
                if !plan.slots.isEmpty { plan.slots.append((dividers[index - 1], x + gap)); x += separator }
                for (position, button) in group.enumerated() {
                    if position > 0 { x += gap }
                    plan.slots.append((button, x))
                    x += size
                }
                continue
            }
            isFull = true
            if plan.slots.isEmpty {
                // Even the first group is too wide for the window: as much of it as fits.
                for button in group {
                    let start = plan.slots.isEmpty ? x : x + gap
                    if plan.overflow.isEmpty && start + size <= limit { plan.slots.append((button, start)); x = start + size }
                    else { plan.overflow.append(button) }
                }
            } else {
                plan.overflow += group
            }
        }
        plan.overflowX = x + Self.gapBeforeOverflow
        return plan
    }

    /// The ids shown in the strip and in the » menu for a strip `width` wide.
    func split(forWidth width: CGFloat) -> (shown: [String], overflow: [String]) {
        let plan = plan(width: width, startX: Self.margin)
        return (plan.slots.compactMap { ($0.view as? StripButton)?.tool.id } + trailingButtons.map(\.tool.id),
                plan.overflow.map(\.tool.id))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: firstRowCenter + Self.bottomPadding)
    }

    override func layout() {
        super.layout()
        // The row is centred on the traffic lights (the middle of the title bar), and clear
        // of them when the strip reaches the window's left edge (sidebar hidden).
        var startX = Self.margin
        if let window, let zoom = window.standardWindowButton(.zoomButton) {
            let titleBarHeight = window.frame.height - window.contentLayoutRect.maxY
            if titleBarHeight > 0 {
                let center = (titleBarHeight / 2).rounded()
                if center != firstRowCenter {
                    firstRowCenter = center
                    // A size change made during a layout pass is only picked up by the next one.
                    DispatchQueue.main.async { [self] in invalidateIntrinsicContentSize() }
                }
            }
            let lights = zoom.convert(zoom.bounds, to: self)
            if lights.maxX > 0 { startX = lights.maxX + 12 }
        }
        let plan = plan(width: bounds.width, startX: startX)
        let size = Self.buttonSize
        func place(_ view: NSView, x: CGFloat) {
            let height = view is StripDivider ? 16 : size
            view.frame = NSRect(x: x, y: (firstRowCenter - height / 2).rounded(),
                                width: view is StripDivider ? Self.dividerWidth : size, height: height)
            view.isHidden = false
        }
        var placed = Set<ObjectIdentifier>()
        for slot in plan.slots {
            place(slot.view, x: slot.x)
            placed.insert(ObjectIdentifier(slot.view))
        }
        for divider in dividers where !placed.contains(ObjectIdentifier(divider)) { divider.isHidden = true }
        for button in plan.overflow { button.isHidden = true }
        overflowButton.isHidden = plan.overflow.isEmpty
        if !plan.overflow.isEmpty { place(overflowButton, x: plan.overflowX) }
        overflowIDs = plan.overflow.map(\.tool.id)
        var x = bounds.width - Self.margin
        for button in [customizeButton] + trailingButtons.reversed() {
            x -= size
            place(button, x: x)
            x -= Self.spacing
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    // MARK: » menu

    /// The buttons that didn't fit, as menu items (same icons, checkmarks for on/off).
    func makeOverflowMenu() -> NSMenu {
        refresh()
        let menu = NSMenu(title: String(localized: "More Buttons"))
        menu.autoenablesItems = false
        var lastGroup: String?
        for id in overflowIDs {
            guard let button = buttons[id] else { continue }
            let tool = button.tool
            if let lastGroup, lastGroup != tool.group { menu.addItem(.separator()) }
            lastGroup = tool.group
            let item: NSMenuItem
            if case .language = tool.kind {
                item = NSMenuItem(title: tool.title, action: nil, keyEquivalent: "")
                let languages = NSMenu(title: tool.title)
                FormatMenus.languageItems().forEach(languages.addItem)
                item.submenu = languages
            } else {
                item = ClosureMenuItem(title: tool.title) { [weak self, weak button] in
                    guard let self, let button else { return }
                    self.buttonClicked(button)
                }
            }
            item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
            item.toolTip = tool.help
            item.isEnabled = button.isEnabled
            item.state = button.isOn ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The list of every button (also View ▸ Customize Toolbar…).
    @objc func showCustomizeMenu(_ sender: Any?) {
        let anchor = customizeButton
        ToolStripMenu.shared.makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }

    @objc private func showOverflowMenu(_ sender: StripButton) {
        makeOverflowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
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
            let menu = NSMenu(title: String(localized: "Language"))
            FormatMenus.languageItems().forEach(menu.addItem)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
        }
        refresh()
    }

    @objc private func refreshFromNotification() { refresh() }

    /// On/off states and which buttons can be used right now.
    func refresh() {
        // Text tools and languages change the text: not for read-only large-file tabs.
        let active = ((window?.windowController as? WorkspaceWindowController) ?? WorkspaceWindowController.sharedIfCreated)?.activeDocument
        let hasEditor = active?.editor != nil && active?.isTextTab == true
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
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        if drawsBottomLine {
            theme.separator.setFill()
            NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
        }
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
