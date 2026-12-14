import AppKit

/// A slim bar above the text with a message and a few buttons ("This tab seems to contain
/// a password…  [Make Private] [Not Now]"). Drawn in the tab-bar colours, like the find bar.
@MainActor
final class NoticeBar: NSView {
    let iconView = NSImageView()
    let messageField = NSTextField(wrappingLabelWithString: "")
    private let buttonRow = NSStackView()
    private(set) var buttons: [NSButton] = []
    private var handlers: [ObjectIdentifier: () -> Void] = [:]

    /// `title` in bold, then `detail` in a quieter colour, on one line (the whole text is the tooltip).
    convenience init(symbol: String, title: String, detail: String) {
        self.init(symbol: symbol, message: title + " " + detail)
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor])
        text.append(NSAttributedString(string: "  " + detail, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        messageField.attributedStringValue = text
        messageField.maximumNumberOfLines = 1
        messageField.lineBreakMode = .byTruncatingTail
        messageField.cell?.truncatesLastVisibleLine = true
        messageField.toolTip = title + " " + detail
    }

    init(symbol: String, message: String) {
        super.init(frame: .zero)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        iconView.contentTintColor = .systemOrange
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        messageField.stringValue = message
        messageField.font = .systemFont(ofSize: 12)
        messageField.textColor = .labelColor
        messageField.maximumNumberOfLines = 2
        messageField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 6
        buttonRow.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [iconView, messageField, buttonRow])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(message)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Adds a button; the first one added is the default (Return).
    @discardableResult
    func addButton(_ title: String, handler: @escaping () -> Void) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(buttonClicked(_:)))
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        handlers[ObjectIdentifier(button)] = handler
        buttons.append(button)
        buttonRow.addArrangedSubview(button)
        return button
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        handlers[ObjectIdentifier(sender)]?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        // A faint amber wash: a notice, not more toolbar.
        NSColor.systemOrange.withAlphaComponent(theme.isDark ? 0.10 : 0.08).setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override var isFlipped: Bool { false }
}
