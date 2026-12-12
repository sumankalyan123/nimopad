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
                  kind: .action(#selector(WorkspaceWindowController.openFolderPanel(_:))), isDefault: false),
            .init(id: "save", title: "Save", symbol: "square.and.arrow.down", help: "Save (⌘S)", group: "file",
                  kind: .action(#selector(NSDocument.save(_:))), isDefault: true),
            .init(id: "saveAs", title: "Save As", symbol: "square.and.arrow.down.on.square", help: "Save As… (⇧⌘S)", group: "file",
                  kind: .action(#selector(NSDocument.saveAs(_:))), isDefault: false),
            .init(id: "closeTab", title: "Close Tab", symbol: "xmark.square", help: "Close Tab (⌘W)", group: "file",
                  kind: .action(#selector(WorkspaceWindowController.closeTab(_:))), isDefault: false),
            .init(id: "print", title: "Print", symbol: "printer", help: "Print… (⌘P)", group: "file",
                  kind: .action(#selector(NSDocument.printDocument(_:))), isDefault: false),

            .init(id: "undo", title: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)", group: "edit",
                  kind: .action(Selector(("undo:"))), isDefault: false),
            .init(id: "redo", title: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", group: "edit",
                  kind: .action(Selector(("redo:"))), isDefault: false),
            .init(id: "cut", title: "Cut", symbol: "scissors", help: "Cut (⌘X)", group: "edit",
                  kind: .action(#selector(NSText.cut(_:))), isDefault: false),
            .init(id: "copy", title: "Copy", symbol: "doc.on.doc", help: "Copy (⌘C)", group: "edit",
                  kind: .action(#selector(NSText.copy(_:))), isDefault: false),
            .init(id: "paste", title: "Paste", symbol: "doc.on.clipboard", help: "Paste (⌘V)", group: "edit",
                  kind: .action(#selector(NSText.paste(_:))), isDefault: false),

            .init(id: "find", title: "Find", symbol: "magnifyingglass", help: "Find and Replace (⌘F)", group: "find",
                  kind: .action(#selector(EditorViewController.showFindBar(_:))), isDefault: true),
            .init(id: "goToLine", title: "Go to Line", symbol: "arrow.right.to.line", help: "Go to Line… (⌘L)", group: "find",
                  kind: .action(#selector(EditorViewController.goToLine(_:))), isDefault: false),

            .init(id: "wordWrap", title: "Word Wrap", symbol: "return", help: "Word Wrap (⌥Z)", group: "view",
                  kind: .toggle(isOn: { EditorSettings.wrapLines }, isEnabled: { true }, run: { EditorSettings.wrapLines.toggle() }),
                  isDefault: true),
            .init(id: "invisibles", title: "Show Invisibles", symbol: "paragraphsign", help: "Show Invisibles (⌥⌘I)", group: "view",
                  kind: .toggle(isOn: { EditorSettings.showInvisibles }, isEnabled: { true }, run: { EditorSettings.showInvisibles.toggle() }),
                  isDefault: true),
            .init(id: "lineNumbers", title: "Line Numbers", symbol: "list.number", help: "Line Numbers", group: "view",
                  kind: .toggle(isOn: { EditorSettings.showLineNumbers }, isEnabled: { true }, run: { EditorSettings.showLineNumbers.toggle() }),
                  isDefault: false),
            .init(id: "preview", title: "Markdown Preview", symbol: "eye", help: "Markdown Preview (⇧⌘M)", group: "view",
                  kind: .toggle(isOn: { workspace()?.activeDocument?.editor?.isShowingPreview == true },
                                isEnabled: {
                                    let document = workspace()?.activeDocument
                                    return document?.language.family == .markdown || document?.editor?.isShowingPreview == true
                                },
                                run: { workspace()?.activeDocument?.editor?.toggleMarkdownPreview(nil) }),
                  isDefault: true),

            .init(id: "shiftLeft", title: "Outdent", symbol: "decrease.indent", help: "Shift Left (⌘[)", group: "format",
                  kind: .action(#selector(EditorTextView.shiftLeft(_:))), isDefault: false),
            .init(id: "shiftRight", title: "Indent", symbol: "increase.indent", help: "Shift Right (⌘])", group: "format",
                  kind: .action(#selector(EditorTextView.shiftRight(_:))), isDefault: false),
            .init(id: "language", title: "Language", symbol: "chevron.left.forwardslash.chevron.right", help: "Syntax Language", group: "format",
                  kind: .language, isDefault: false),

            .init(id: "smaller", title: "Smaller Text", symbol: "textformat.size.smaller", help: "Smaller Text (⌘−)", group: "size",
                  kind: .local({ EditorSettings.fontSize -= 1 }), isDefault: true),
            .init(id: "bigger", title: "Bigger Text", symbol: "textformat.size.larger", help: "Bigger Text (⌘+)", group: "size",
                  kind: .local({ EditorSettings.fontSize += 1 }), isDefault: true),

            .init(id: "pinTab", title: "Pin Tab", symbol: "pin", help: "Pin or Unpin Tab (⌥⌘P)", group: "tools",
                  kind: .action(#selector(WorkspaceWindowController.togglePinTab(_:))), isDefault: false),
        ]
        let textTools: [(String, String)] = [
            ("json.format", "curlybraces"), ("lines.sort", "arrow.up.arrow.down"),
            ("case.upper", "textformat.abc"), ("case.lower", "textformat.abc.dottedunderline"),
        ]
        for (id, symbol) in textTools {
            guard let tool = TextTool.with(id: id) else { continue }
            tools.append(.init(id: "tool." + id, title: tool.name, symbol: symbol, help: tool.name, group: "tools",
                               kind: .textTool(id), isDefault: false))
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
    private static let itemsKey = "toolStripItems"
    private static let visibleKey = "toolStripVisible"
    private static var memory: [String: Any] = [:]

    private static func value(_ key: String) -> Any? {
        AppDelegate.usesScratchSession ? memory[key] : UserDefaults.standard.object(forKey: key)
    }
    private static func store(_ value: Any?, _ key: String) {
        if AppDelegate.usesScratchSession { memory[key] = value } else { UserDefaults.standard.set(value, forKey: key) }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static var defaultIDs: [String] { StripTool.all.filter(\.isDefault).map(\.id) }

    /// Shown buttons, in strip order.
    static var itemIDs: [String] {
        get {
            let chosen = Set(value(itemsKey) as? [String] ?? defaultIDs)
            return StripTool.all.map(\.id).filter(chosen.contains)
        }
        set { store(newValue, itemsKey) }
    }

    static var isVisible: Bool {
        get { value(visibleKey) as? Bool ?? true }
        set { store(newValue, visibleKey) }
    }

    static func toggle(_ id: String) {
        var ids = itemIDs
        if let index = ids.firstIndex(of: id) { ids.remove(at: index) } else { ids.append(id) }
        itemIDs = ids
    }

    static func reset() { store(nil, itemsKey) }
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
/// It sits in the title bar row (next to the traffic lights when the sidebar is hidden).
@MainActor
final class ToolStripView: NSView {
    static let height: CGFloat = 38
    private let leading = NSStackView()
    private let trailing = NSStackView()
    private(set) var buttons: [String: StripButton] = [:]
    private lazy var leadingInset = leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
    private lazy var rowCenter = leading.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.height / 2)

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for stack in [leading, trailing] {
            stack.orientation = .horizontal
            stack.spacing = 2
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        NSLayoutConstraint.activate([
            leadingInset, rowCenter,
            trailing.centerYAnchor.constraint(equalTo: leading.centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: ToolStripConfig.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFromNotification), name: EditorSettings.didChange, object: nil)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Toolbar")
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    @objc func rebuild() {
        for view in leading.arrangedSubviews + trailing.arrangedSubviews { view.removeFromSuperview() }
        buttons = [:]
        var lastGroup: String?
        for id in ToolStripConfig.itemIDs {
            guard let tool = StripTool.with(id: id) else { continue }
            let button = StripButton(tool: tool)
            button.target = self
            button.action = #selector(buttonClicked(_:))
            buttons[id] = button
            if tool.group == "end" {
                trailing.addArrangedSubview(button)
                continue
            }
            if let lastGroup, lastGroup != tool.group { leading.addArrangedSubview(Self.divider()) }
            lastGroup = tool.group
            leading.addArrangedSubview(button)
        }
        refresh()
    }

    @objc private func buttonClicked(_ sender: StripButton) {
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

    override func layout() {
        super.layout()
        // In the title bar row: line the icons up with the traffic lights (they sit in the
        // middle of the title bar), and keep clear of them when the strip reaches the
        // window's left edge (sidebar hidden).
        guard let window, let zoom = window.standardWindowButton(.zoomButton) else { return }
        let titleBarHeight = window.frame.height - window.contentLayoutRect.maxY
        let center = titleBarHeight > 0 ? (titleBarHeight / 2).rounded() : Self.height / 2
        let lights = zoom.convert(zoom.bounds, to: self)
        let inset = lights.maxX > 0 ? lights.maxX + 12 : 10
        guard abs(rowCenter.constant - center) > 0.5 || abs(leadingInset.constant - inset) > 0.5 else { return }
        // Constraint changes made during a layout pass are only picked up by the next one.
        DispatchQueue.main.async { [self] in
            rowCenter.constant = center
            leadingInset.constant = inset
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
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

    private static func divider() -> NSView {
        let line = StripDivider()
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 9),
            line.heightAnchor.constraint(equalToConstant: 16),
        ])
        return line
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
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 26),
        ])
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
