import AppKit

/// An on/off option button (Match Case, Regular Expression, Follow…) that shows clearly when
/// it's on: its symbol and title in the accent colour, and an optional title for each state.
final class ToggleButton: NSButton {
    /// Titles for on and off ("Following" / "Follow"); nil keeps the title.
    var titles: (on: String, off: String)? { didSet { refresh() } }

    override var state: NSControl.StateValue { didSet { refresh() } }

    // NSButton starts with the title "Button": clear it, or an icon-only toggle that refreshes
    // during init would keep it as its coloured title.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    // Clicks and the keyboard change the state through the cell, then send the action.
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        refresh()
        return super.sendAction(action, to: target)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    func refresh() {
        let on = state == .on
        let accent = Theme.current(for: effectiveAppearance).accent
        contentTintColor = on ? accent : nil
        let text = titles.map { on ? $0.on : $0.off } ?? plainTitle
        if !text.isEmpty {
            // Text buttons ignore the tint: colour (and embolden) the title itself when on.
            let size = font?.pointSize ?? NSFont.systemFontSize
            let base = font ?? .systemFont(ofSize: size)
            let shown = on ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
            attributedTitle = NSAttributedString(string: text, attributes: [
                .font: shown, .foregroundColor: on ? accent : NSColor.labelColor])
        }
        setAccessibilityValue(on)
    }

    /// The title as set, without the colouring.
    private var plainTitle: String { attributedTitle.string }
}

/// Puts `view` in a container that centres it vertically (table cells: text in the middle of
/// the row, not at its top).
@MainActor
func verticallyCentered(_ view: NSView, identifier: NSUserInterfaceItemIdentifier? = nil, leading: CGFloat = 4, trailing: CGFloat = 4) -> NSTableCellView {
    let cell = NSTableCellView()
    cell.identifier = identifier
    view.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(view)
    if let field = view as? NSTextField { cell.textField = field }
    NSLayoutConstraint.activate([
        view.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: leading),
        view.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -trailing),
    ])
    return cell
}
