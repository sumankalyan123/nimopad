import AppKit

/// The bar along the bottom of the window:
/// `Ln 12, Col 20   5 selected   24 lines            Spaces: 4   UTF-8   LF   Plain Text`
/// The right-hand items are clickable menus (indentation, encoding, line endings).
@MainActor
final class StatusBarView: NSView {
    let positionLabel = StatusBarView.label()
    let selectionLabel = StatusBarView.label()
    let linesLabel = StatusBarView.label()
    /// "● Recording macro" while a macro is recorded.
    let macroLabel = StatusBarView.label()
    /// "Private" with a lock, for private tabs.
    let privateLabel = StatusBarView.label()
    let indentButton = StatusBarView.pullDown(help: String(localized: "Indentation"))
    let encodingButton = StatusBarView.pullDown(help: String(localized: "Text encoding"))
    let lineEndingButton = StatusBarView.pullDown(help: String(localized: "Line endings"))
    let languageButton = StatusBarView.pullDown(help: String(localized: "Language for syntax colouring"))
    private var contentStacks: [NSStackView] = []

    /// With no tab open (the start screen) the bar stays, empty: no stale line or language.
    var showsContent: Bool {
        get { contentStacks.first?.isHidden == false }
        set { for stack in contentStacks { stack.isHidden = !newValue } }
    }

    /// Indentation, encoding, line endings and language: not for a picture tab.
    var showsTextControls: Bool {
        get { !languageButton.isHidden }
        set {
            guard newValue == languageButton.isHidden else { return }
            for button in [indentButton, encodingButton, lineEndingButton, languageButton] { button.isHidden = !newValue }
        }
    }

    init() {
        super.init(frame: .zero)
        macroLabel.stringValue = String(localized: "● Recording macro")
        macroLabel.textColor = .systemRed
        macroLabel.isHidden = !MacroRecorder.shared.isRecording
        NotificationCenter.default.addObserver(self, selector: #selector(macroStateChanged), name: MacroRecorder.didChange, object: nil)
        let lock = NSTextAttachment()
        lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        let privateText = NSMutableAttributedString(attachment: lock)
        privateText.append(NSAttributedString(string: " " + String(localized: "Private")))
        privateLabel.attributedStringValue = privateText
        privateLabel.toolTip = String(localized: "This tab is private: Nimopad never saves its text to disk or keeps its versions. File ▸ Private Tab turns it off.")
        privateLabel.setAccessibilityLabel(String(localized: "Private tab"))
        privateLabel.isHidden = true
        let left = NSStackView(views: [positionLabel, selectionLabel, linesLabel, privateLabel, macroLabel])
        left.spacing = 16
        let right = NSStackView(views: [indentButton, encodingButton, lineEndingButton, languageButton])
        contentStacks = [left, right]
        right.spacing = 6
        for stack in [left, right] {
            stack.orientation = .horizontal
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 16),
        ])
        clipsToBounds = true   // never paint outside the bar (see LineNumberGutter)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Status bar"))
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var isFlipped: Bool { false }

    @objc private func macroStateChanged() { macroLabel.isHidden = !MacroRecorder.shared.isRecording }

    /// Sets the menu of a pull-down button. Item 0 of a pull-down is its visible title.
    func setMenu(_ items: [NSMenuItem], for button: NSPopUpButton) {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: button.title, action: nil, keyEquivalent: ""))
        items.forEach(menu.addItem)
        button.menu = menu
    }

    func setTitle(_ title: String, for button: NSPopUpButton) {
        button.item(at: 0)?.title = title
        button.setTitle(title)
    }

    private static func label() -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private static func pullDown(help: String) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.font = .systemFont(ofSize: 11)
        button.controlSize = .small
        button.toolTip = help
        button.setAccessibilityLabel(help)
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.contentTintColor = .secondaryLabelColor
        return button
    }
}
