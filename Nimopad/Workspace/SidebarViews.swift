import AppKit

// The pieces the sidebar is drawn with. Everything is flat and custom-drawn in the
// theme's chrome colour (like the toolbar and tab bar), on one grid:
//
//   10 pt   chevron / unsaved dot / close (14 pt)
//   26 pt   icon (16 pt)
//   48 pt   name
//
// Each folder level moves the grid 12 pt to the right, with a faint indent guide.

enum SidebarMetrics {
    static let rowHeight: CGFloat = 24
    static let headerHeight: CGFloat = 30
    /// Left edge of the chevron column at the top level.
    static let inset: CGFloat = 10
    static let indent: CGFloat = 12
    static let slot: CGFloat = 14
    static let iconSize: CGFloat = 16
    static let trailingPadding: CGFloat = 8
    /// Same height as the status bar, so their top lines meet.
    static let bottomBarHeight: CGFloat = 26
    static let filterHeight: CGFloat = 26
}

/// Sidebar colours for the current theme.
struct SidebarPalette {
    let isDark: Bool
    let background: NSColor
    let text: NSColor
    let secondary: NSColor
    let tertiary: NSColor
    let separator: NSColor
    let hover: NSColor
    let guide: NSColor
    let accent: NSColor
    let field: NSColor
    let fieldBorder: NSColor

    func selection(emphasized: Bool) -> NSColor {
        accent.withAlphaComponent(isDark ? (emphasized ? 0.26 : 0.16) : (emphasized ? 0.17 : 0.10))
    }

    @MainActor
    static func current(for appearance: NSAppearance) -> SidebarPalette {
        let theme = Theme.current(for: appearance)
        if theme.isDark {
            return SidebarPalette(isDark: true, background: theme.tabBarBackground,
                                  text: NSColor(srgbHex: 0xC9CED6), secondary: NSColor(srgbHex: 0x8A919D),
                                  tertiary: NSColor(srgbHex: 0x5E6573), separator: theme.separator,
                                  hover: NSColor(white: 1, alpha: 0.05), guide: NSColor(white: 1, alpha: 0.075),
                                  accent: theme.accent, field: theme.background,
                                  fieldBorder: NSColor(white: 1, alpha: 0.08))
        }
        return SidebarPalette(isDark: false, background: theme.tabBarBackground,
                              text: NSColor(srgbHex: 0x2B2F36), secondary: NSColor(srgbHex: 0x6B7280),
                              tertiary: NSColor(srgbHex: 0xA0A6B1), separator: theme.separator,
                              hover: NSColor(white: 0, alpha: 0.045), guide: NSColor(white: 0, alpha: 0.08),
                              accent: theme.accent, field: theme.background,
                              fieldBorder: NSColor(white: 0, alpha: 0.10))
    }
}

// MARK: - Background and bars

/// The sidebar's root view: an opaque, flat panel in the chrome colour.
///
/// The split view puts sidebars inside a blur view, whose "vibrant" appearance blends
/// every label with what's behind it — our light names came out dim and the dimmed ones
/// bright. We draw our own solid background, so the whole sidebar is pinned to the plain
/// (non-vibrant) light or dark appearance, following the app's.
final class SidebarRootView: NSView {
    var onAppearanceChange: (() -> Void)?
    private var appObservation: NSKeyValueObservation?

    override init(frame: NSRect) {
        super.init(frame: frame)
        pinAppearance()
        appObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.pinAppearance() }
        }
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private func pinAppearance() {
        let name: NSAppearance.Name = NSApp.effectiveAppearance.isDark ? .darkAqua : .aqua
        if appearance?.name != name { appearance = NSAppearance(named: name) }
    }

    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        SidebarPalette.current(for: effectiveAppearance).background.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }
}

/// The top of the sidebar: room for the traffic lights, then the filter box, which sits
/// level with the tabs. Its bottom line continues the tab bar's.
final class SidebarTopBar: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { super.mouseUp(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        SidebarPalette.current(for: effectiveAppearance).separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

/// The bar along the bottom (level with the status bar): Open Folder….
final class SidebarBottomBar: NSView {
    let openFolderButton = SidebarButton(symbol: "plus", title: String(localized: "Open Folder…"), help: String(localized: "Show a folder's files in the sidebar (⇧⌘O)"))

    init() {
        super.init(frame: .zero)
        openFolderButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(openFolderButton)
        NSLayoutConstraint.activate([
            openFolderButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            openFolderButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            openFolderButton.heightAnchor.constraint(equalToConstant: 20),
        ])
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        SidebarPalette.current(for: effectiveAppearance).separator.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

// MARK: - Filter box

/// A flat, rounded filter field: magnifier, text, and the ⌥⌘O hint (or a clear button).
final class SidebarFilterBox: NSView {
    let field = SidebarFilterField()
    private let icon = NSImageView()
    private let hint = NSTextField(labelWithString: "⌥⌘O")
    let clearButton = SidebarButton(symbol: "xmark.circle.fill", pointSize: 11, help: String(localized: "Clear the filter"))
    private var isFocused = false

    init() {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel(String(localized: "Filter files"))
        field.onFocusChange = { [weak self] focused in
            self?.isFocused = focused
            self?.refresh()
        }
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        hint.font = .systemFont(ofSize: 11)
        hint.toolTip = String(localized: "Filter Files (⌥⌘O)")
        clearButton.hoverFill = false
        for view in [icon, field, hint, clearButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 18),
            clearButton.heightAnchor.constraint(equalToConstant: 18),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Shows the hint or the clear button, and recolours for the theme.
    func refresh() {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let empty = field.stringValue.isEmpty
        hint.isHidden = isFocused || !empty
        clearButton.isHidden = empty
        hint.textColor = palette.tertiary
        icon.contentTintColor = isFocused ? palette.accent : palette.secondary
        field.textColor = palette.text
        field.placeholderAttributedString = NSAttributedString(string: "Filter files", attributes: [
            .foregroundColor: palette.tertiary, .font: NSFont.systemFont(ofSize: 12.5)])
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        palette.field.setFill()
        shape.fill()
        (isFocused ? palette.accent.withAlphaComponent(0.75) : palette.fieldBorder).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
}

/// The filter's text field; reports when it gains or loses the keyboard.
final class SidebarFilterField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }
}

// MARK: - Buttons

/// A small flat button (symbol, optional title) with a soft hover fill.
final class SidebarButton: NSButton {
    var onPress: (() -> Void)?
    var hoverFill = true
    private var hovering = false { didSet { if oldValue != hovering { refresh() } } }
    private let label: String?

    init(symbol: String, title: String? = nil, pointSize: CGFloat = 11, help: String) {
        label = title
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        (cell as? NSButtonCell)?.highlightsBy = []
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title ?? help)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        imagePosition = title == nil ? .imageOnly : .imageLeading
        imageHugsTitle = true
        toolTip = help
        setAccessibilityLabel(title ?? help)
        target = self
        action = #selector(pressed)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    @objc private func pressed() { onPress?() }

    // Symbols carry alignment insets that would make the button bigger than asked.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override var intrinsicContentSize: NSSize {
        guard label != nil else { return NSSize(width: 20, height: 20) }
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 14, height: 20)
    }

    func refresh() {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let color = hovering ? palette.text : palette.secondary
        contentTintColor = color
        if let label {
            attributedTitle = NSAttributedString(string: " " + label, attributes: [
                .foregroundColor: color, .font: NSFont.systemFont(ofSize: 11.5, weight: .medium)])
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hoverFill && (hovering || isHighlighted) {
            let palette = SidebarPalette.current(for: effectiveAppearance)
            palette.hover.withAlphaComponent(palette.isDark ? 0.09 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
}

// MARK: - Outline view and rows

/// The list itself: draws its own chevrons (none of AppKit's), lays cells on the grid,
/// tracks the row under the mouse, and opens the selected row on Return.
final class SidebarOutlineView: NSOutlineView {
    private(set) var hoveredRow = -1
    /// The mouse is somewhere over the list (folder headers then show their buttons).
    private(set) var isMouseInside = false
    var onMouseInsideChange: ((Bool) -> Void)?
    /// ⌘⌫ — move the selected files to the Trash.
    var onDelete: (() -> Void)?

    /// Grid level of a row: top-level rows are 0, each folder below adds one.
    func indentLevel(forRow row: Int) -> Int { max(0, level(forRow: row) - 1) }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        let x = SidebarMetrics.inset + CGFloat(indentLevel(forRow: row)) * SidebarMetrics.indent
        frame.origin.x = x
        frame.size.width = max(0, bounds.width - x - SidebarMetrics.trailingPadding)
        return frame
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0, let action = doubleAction {
            NSApp.sendAction(action, to: target, from: self)
            return
        }
        if event.keyCode == 51, event.modifierFlags.contains(.command) {
            onDelete?()
            return
        }
        super.keyDown(with: event)
    }

    // Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setMouseInside(true)
        updateHover(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setMouseInside(false)
        setHoveredRow(-1)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if let window { updateHover(at: window.mouseLocationOutsideOfEventStream) }
    }

    private func setMouseInside(_ inside: Bool) {
        guard inside != isMouseInside else { return }
        isMouseInside = inside
        onMouseInsideChange?(inside)
    }

    private func updateHover(at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        setHoveredRow(visibleRect.contains(point) ? row(at: point) : -1)
    }

    /// Rows are rebuilt on reload: re-apply the hover to whatever row is under the mouse now.
    func refreshHover() {
        guard isMouseInside, let window else { return setHoveredRow(-1) }
        updateHover(at: window.mouseLocationOutsideOfEventStream)
    }

    // The views (not row numbers) that show the hover: rows move when folders open.
    private weak var hoveredRowView: SidebarRowView?
    private weak var hoveredCell: SidebarCell?

    private func setHoveredRow(_ row: Int) {
        let rowView = row >= 0 && row < numberOfRows ? rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView : nil
        let cell = row >= 0 && row < numberOfRows ? view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell : nil
        hoveredRow = row
        guard rowView !== hoveredRowView || cell !== hoveredCell else { return }
        hoveredRowView?.isHovered = false
        hoveredCell?.isHovered = false
        rowView?.isHovered = true
        cell?.isHovered = true
        hoveredRowView = rowView
        hoveredCell = cell
    }
}

/// A row: soft rounded hover and selection, plus the indent guides of its folders.
final class SidebarRowView: NSTableRowView {
    var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    /// How many folder levels this row sits below (one faint vertical line each).
    var guideCount = 0 { didSet { if oldValue != guideCount { needsDisplay = true } } }
    var isHeaderRow = false

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 5, yRadius: 5)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        if guideCount > 0 {
            palette.guide.setFill()
            for level in 0..<guideCount {
                let x = SidebarMetrics.inset + CGFloat(level) * SidebarMetrics.indent + SidebarMetrics.slot / 2
                NSRect(x: floor(x), y: 0, width: 1, height: bounds.height).fill()
            }
        }
        if isHovered && !isSelected && !isHeaderRow {
            palette.hover.setFill()
            shape.fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        SidebarPalette.current(for: effectiveAppearance).selection(emphasized: isEmphasized).setFill()
        shape.fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

// MARK: - Cells

/// A file, folder, open-tab or filter-result row:
/// [chevron · unsaved dot · close] [icon] name  dimmed-detail
final class SidebarCell: NSTableCellView, NSTextFieldDelegate {
    enum Leading: Equatable { case none, chevron(expanded: Bool), unsaved }
    enum Emphasis { case normal, preview, current, quiet }

    private let slot = NSImageView()
    private let closeButton = SidebarButton(symbol: "xmark", pointSize: 8.5, help: String(localized: "Close Tab"))
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private var leading: Leading = .none
    /// Open-tab rows: the × shown on hover (pinned tabs have none).
    var onClose: (() -> Void)? { didSet { updateSlot() } }
    var isHovered = false { didSet { if oldValue != isHovered { updateSlot() } } }

    static let reuseIdentifier = NSUserInterfaceItemIdentifier("SidebarCell")

    /// Rows are reused as the list scrolls or reloads: start clean.
    override func prepareForReuse() {
        super.prepareForReuse()
        onClose = nil
        isHovered = false
        toolTip = nil
    }

    // Rename
    private var isRenaming = false
    private var onRename: ((String?) -> Void)?
    private var plainName = ""

    init() {
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 1
        title.font = .systemFont(ofSize: 13)
        title.cell?.usesSingleLineMode = true
        title.cell?.isScrollable = false
        slot.imageScaling = .scaleNone
        icon.imageScaling = .scaleProportionallyDown
        closeButton.isHidden = true
        closeButton.onPress = { [weak self] in self?.onClose?() }
        imageView = icon
        textField = title
        for view in [slot, closeButton, icon, title] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            slot.leadingAnchor.constraint(equalTo: leadingAnchor),
            slot.centerYAnchor.constraint(equalTo: centerYAnchor),
            slot.widthAnchor.constraint(equalToConstant: SidebarMetrics.slot),
            slot.heightAnchor.constraint(equalToConstant: SidebarMetrics.slot),
            closeButton.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
            icon.leadingAnchor.constraint(equalTo: slot.trailingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: SidebarMetrics.iconSize),
            icon.heightAnchor.constraint(equalToConstant: SidebarMetrics.iconSize),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Keep text readable on our soft selection (never switch to white).
    override var backgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set { super.backgroundStyle = .normal }
    }

    /// - Parameters:
    ///   - highlights: character offsets in `name` to mark (filter matches).
    ///   - detail: dimmed text after the name (a filter result's folder).
    func configure(name: String, icon image: NSImage?, leading: Leading, emphasis: Emphasis = .normal,
                   detail: String? = nil, highlights: [Int] = [], unsaved: Bool = false) {
        plainName = name
        self.leading = leading
        let palette = SidebarPalette.current(for: effectiveAppearance)
        var font = NSFont.systemFont(ofSize: 13)
        var color = palette.text
        switch emphasis {
        case .normal: break
        case .preview: font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        case .current: font = .systemFont(ofSize: 13, weight: .semibold); color = palette.accent
        case .quiet: color = palette.tertiary
        }
        let text = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: color])
        if !highlights.isEmpty {
            let characters = Array(name)
            var utf16Offset = 0
            var marks = Set(highlights)
            for (index, character) in characters.enumerated() {
                let length = String(character).utf16.count
                if marks.remove(index) != nil {
                    text.addAttributes([.foregroundColor: palette.accent,
                                        .font: NSFont.systemFont(ofSize: 13, weight: .bold)],
                                       range: NSRange(location: utf16Offset, length: length))
                }
                utf16Offset += length
            }
        }
        if let detail, !detail.isEmpty {
            text.append(NSAttributedString(string: "  " + detail, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: palette.tertiary]))
        }
        title.attributedStringValue = text
        icon.image = image
        icon.alphaValue = emphasis == .quiet ? 0.5 : 1
        updateSlot()
        setAccessibilityLabel(name + (unsaved || leading == .unsaved ? ", unsaved" : ""))
    }

    private func updateSlot() {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let showsClose = onClose != nil && isHovered && !isRenaming
        closeButton.isHidden = !showsClose
        slot.isHidden = showsClose
        switch leading {
        case .none:
            slot.image = nil
        case .chevron(let expanded):
            slot.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
            slot.contentTintColor = palette.tertiary
        case .unsaved:
            slot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unsaved")?
                .withSymbolConfiguration(.init(pointSize: 6.5, weight: .regular))
            slot.contentTintColor = palette.secondary
        }
    }

    func setExpanded(_ expanded: Bool) {
        guard case .chevron = leading else { return }
        leading = .chevron(expanded: expanded)
        updateSlot()
    }

    // MARK: Rename in place

    /// Turns the name into a text field; `done` gets the new name, or nil if cancelled.
    func beginRename(selecting range: NSRange, done: @escaping (String?) -> Void) {
        guard !isRenaming else { return }
        isRenaming = true
        onRename = done
        let palette = SidebarPalette.current(for: effectiveAppearance)
        title.attributedStringValue = NSAttributedString(string: plainName)
        title.font = .systemFont(ofSize: 13)
        title.textColor = palette.text
        title.isEditable = true
        title.isSelectable = true
        title.isBordered = false
        title.drawsBackground = true
        title.backgroundColor = palette.field
        title.focusRingType = .none
        title.wantsLayer = true
        title.layer?.borderColor = palette.accent.cgColor
        title.layer?.borderWidth = 1
        title.layer?.cornerRadius = 3
        title.delegate = self
        title.lineBreakMode = .byClipping
        title.cell?.isScrollable = true
        window?.makeFirstResponder(title)
        title.currentEditor()?.selectedRange = range
        updateSlot()
    }

    var isEditingName: Bool { isRenaming }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSTextView.complete(_:)) {
            finishRename(cancelled: true)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finishRename(cancelled: false)
    }

    private func finishRename(cancelled: Bool) {
        guard isRenaming else { return }
        isRenaming = false
        let newName = title.stringValue
        title.isEditable = false
        title.isSelectable = false
        title.drawsBackground = false
        title.layer?.borderWidth = 0
        title.delegate = nil
        title.lineBreakMode = .byTruncatingMiddle
        title.cell?.isScrollable = false
        title.stringValue = plainName
        let done = onRename
        onRename = nil
        if let outline = superview?.superview as? NSOutlineView { window?.makeFirstResponder(outline) }
        updateSlot()
        done?(cancelled ? nil : newName)
    }
}

/// A section header: OPEN TABS or a folder's name, with a count or (on hover) buttons.
final class SidebarHeaderCell: NSTableCellView {
    private let chevron = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let count = SidebarCountBadge()
    private let actions = NSStackView()
    var showsActions = false {
        didSet {
            let visible = showsActions && !actions.arrangedSubviews.isEmpty
            actions.isHidden = !visible
            // Hidden views still take part in layout: only make room for the buttons when shown.
            beforeActions.isActive = visible
        }
    }
    private lazy var beforeActions = title.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -4)

    init() {
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.cell?.usesSingleLineMode = true
        title.cell?.truncatesLastVisibleLine = true
        actions.orientation = .horizontal
        actions.spacing = 1
        actions.isHidden = true
        chevron.imageScaling = .scaleNone
        for view in [chevron, title, count, actions] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            chevron.leadingAnchor.constraint(equalTo: leadingAnchor),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            chevron.widthAnchor.constraint(equalToConstant: SidebarMetrics.slot),
            chevron.heightAnchor.constraint(equalToConstant: SidebarMetrics.slot),
            title.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -26),
            count.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 6),
            count.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor),
            actions.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func configure(title text: String, expanded: Bool, count number: Int?, buttons: [SidebarButton]) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingMiddle      // long folder names end in "…", not mid-letter
        title.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: palette.secondary,
            .kern: 0.6,
            .paragraphStyle: truncating,
        ])
        setExpanded(expanded)
        count.value = number
        count.isHidden = number == nil
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for button in buttons {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 20).isActive = true
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
            actions.addArrangedSubview(button)
        }
        showsActions = showsActions ? true : false
        setAccessibilityLabel(text)
    }

    func setExpanded(_ expanded: Bool) {
        chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        chevron.contentTintColor = SidebarPalette.current(for: effectiveAppearance).tertiary
    }
}

/// A small rounded count ("4") next to a header.
final class SidebarCountBadge: NSView {
    var value: Int? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    private var text: NSAttributedString {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        return NSAttributedString(string: value.map(String.init) ?? "", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: palette.secondary])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(16, ceil(text.size().width) + 10), height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        palette.guide.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// A quiet message row ("No folder open" with a button, "No files match").
final class SidebarMessageCell: NSTableCellView {
    private let message = NSTextField(wrappingLabelWithString: "")
    private let button = SidebarButton(symbol: "folder.badge.plus", title: String(localized: "Open Folder…"), help: String(localized: "Show a folder's files in the sidebar (⇧⌘O)"))

    init(text: String, detail: String?, showsButton: Bool, onButton: (() -> Void)?) {
        super.init(frame: .zero)
        let palette = SidebarPalette.current(for: NSApp.effectiveAppearance)
        let body = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: palette.secondary])
        if let detail {
            body.append(NSAttributedString(string: "\n" + detail, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: palette.tertiary]))
        }
        message.attributedStringValue = body
        message.isSelectable = false
        button.isHidden = !showsButton
        button.onPress = onButton
        for view in [message, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SidebarMetrics.slot + 2),
            message.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            message.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            button.leadingAnchor.constraint(equalTo: message.leadingAnchor, constant: -6),
            button.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 8),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
}

// MARK: - Items

/// A file shown by the sidebar filter (name, with its folder path dimmed beside it).
final class FilterMatch {
    let url: URL
    let relativePath: String
    /// Character offsets of the name that matched the filter.
    let highlights: [Int]
    init(url: URL, relativePath: String, highlights: [Int] = []) {
        self.url = url
        self.relativePath = relativePath
        self.highlights = highlights
    }
    /// "Sources/App" for "Sources/App/main.swift" (empty at the top level).
    var folderPath: String { (relativePath as NSString).deletingLastPathComponent }
}

/// "OPEN TABS" header.
final class SidebarSection {
    let title: String
    init(title: String) { self.title = title }
}

/// A message row in place of content.
final class SidebarPlaceholder {
    enum Kind { case noFolder, noMatches, searching }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
}
