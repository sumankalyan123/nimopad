import AppKit

/// The sidebar before any folder is open: a drop zone with a clear "Open Folder…" button
/// and the folders opened recently, one click away. Dragging a folder over it lights it up.
@MainActor
final class SidebarEmptyState: NSTableCellView {
    private let card = DropCard()
    private let iconWell = NSView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: String(localized: "Open a folder"))
    private let subtitle = NSTextField(wrappingLabelWithString: String(localized: "Browse its files here, filter them with ⌥⌘O and search inside them with ⇧⌘F."))
    private let openButton = AccentPillButton(title: String(localized: "Open Folder…"))
    private let caption = NSTextField(labelWithString: String(localized: "or drop a folder here"))
    private let recentTitle = NSTextField(labelWithString: String(localized: "RECENT FOLDERS"))
    private let recentStack = NSStackView()

    /// "Open Folder…" was clicked.
    var onOpenFolder: (() -> Void)?
    /// A recent folder was clicked, or folders/files were dropped.
    var onOpen: (([URL]) -> Void)?

    static let maxRecent = 4

    /// Folders opened lately (newest first), from the system's Open Recent list.
    static var recentFolders: [URL] {
        Array(NSDocumentController.shared.recentDocumentURLs.filter(\.hasDirectoryPath).prefix(maxRecent))
    }

    /// The row height this needs for `recentCount` recent folders.
    static func height(recentCount: Int) -> CGFloat {
        // The card (its text may wrap to a third line in a narrow sidebar), then the list.
        244 + (recentCount > 0 ? 36 + CGFloat(recentCount) * 30 : 0)
    }

    init(recent: [URL]) {
        super.init(frame: .zero)
        build(recent: recent)
        applyPalette()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private func build(recent: [URL]) {
        iconWell.wantsLayer = true
        iconWell.layer?.cornerRadius = 22
        icon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .medium))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.alignment = .center
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.alignment = .center
        subtitle.isSelectable = false
        caption.font = .systemFont(ofSize: 10.5)
        caption.alignment = .center
        openButton.onPress = { [weak self] in self?.onOpenFolder?() }
        openButton.toolTip = String(localized: "Show a folder's files in the sidebar (⇧⌘O)")
        card.onDrop = { [weak self] urls in self?.onOpen?(urls) }

        for view in [iconWell, icon, title, subtitle, openButton, caption] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            iconWell.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            iconWell.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),
            icon.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),
            title.topAnchor.constraint(equalTo: iconWell.bottomAnchor, constant: 12),
            title.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            subtitle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            subtitle.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            openButton.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 14),
            openButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            openButton.heightAnchor.constraint(equalToConstant: 30),
            openButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            openButton.widthAnchor.constraint(lessThanOrEqualTo: card.widthAnchor, constant: -36),
            caption.topAnchor.constraint(equalTo: openButton.bottomAnchor, constant: 9),
            caption.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            caption.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22),
        ])

        guard !recent.isEmpty else { return }
        recentTitle.font = .systemFont(ofSize: 10.5, weight: .semibold)
        recentStack.orientation = .vertical
        recentStack.alignment = .leading
        recentStack.spacing = 2
        for url in recent {
            let row = RecentFolderRow(url: url)
            row.onPress = { [weak self] in self?.onOpen?([url]) }
            row.translatesAutoresizingMaskIntoConstraints = false
            recentStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentStack.widthAnchor).isActive = true
        }
        for view in [recentTitle, recentStack] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            recentTitle.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 20),
            recentTitle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            recentStack.topAnchor.constraint(equalTo: recentTitle.bottomAnchor, constant: 6),
            recentStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            recentStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
    }

    private func applyPalette() {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        iconWell.layer?.backgroundColor = palette.accent.withAlphaComponent(palette.isDark ? 0.16 : 0.11).cgColor
        icon.contentTintColor = palette.accent
        title.textColor = palette.text
        subtitle.textColor = palette.secondary
        caption.textColor = palette.tertiary
        recentTitle.textColor = palette.tertiary
        card.needsDisplay = true
        openButton.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPalette()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { showFadingIn(duration: 0.2) }
    }

    // For tests.
    var openButtonForTesting: AccentPillButton { openButton }
    var recentRowsForTesting: [RecentFolderRow] { recentStack.arrangedSubviews.compactMap { $0 as? RecentFolderRow } }
    var dropCardForTesting: DropCard { card }
}

/// The dashed drop zone: lights up in the accent colour while a folder is dragged over it.
final class DropCard: NSView {
    var onDrop: (([URL]) -> Void)?
    var isTargeted = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        (isTargeted ? palette.accent.withAlphaComponent(palette.isDark ? 0.12 : 0.07)
                    : (palette.isDark ? NSColor(white: 1, alpha: 0.025) : NSColor(white: 0, alpha: 0.018))).setFill()
        shape.fill()
        shape.lineWidth = isTargeted ? 1.5 : 1
        if !isTargeted { shape.setLineDash([5, 4], count: 2, phase: 0) }
        (isTargeted ? palette.accent : palette.separator.withAlphaComponent(palette.isDark ? 1 : 0.95)).setStroke()
        shape.stroke()
    }

    private func urls(in info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !urls(in: sender).isEmpty else { return [] }
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isTargeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        let dropped = urls(in: sender)
        guard !dropped.isEmpty else { return false }
        onDrop?(dropped)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { isTargeted = false }
}

/// A rounded button filled with the accent colour: the one obvious thing to click.
final class AccentPillButton: NSView {
    var onPress: (() -> Void)?
    private let label: NSTextField
    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }

    init(title: String) {
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    var title: String { label.stringValue }

    override func draw(_ dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        // Dark mode's bright accent needs dark text; light mode's deep accent takes white.
        label.textColor = palette.isDark ? NSColor(srgbHex: 0x0E1F1B) : .white
        var fill = palette.accent
        if isPressed { fill = fill.blended(withFraction: 0.18, of: .black) ?? fill }
        else if isHovered { fill = fill.blended(withFraction: 0.1, of: palette.isDark ? .white : .black) ?? fill }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onPress?() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
}

/// One recent folder: its icon, name and where it is; highlights under the pointer.
final class RecentFolderRow: NSView {
    let url: URL
    var onPress: (() -> Void)?
    private let name = NSTextField(labelWithString: "")
    private let place = NSTextField(labelWithString: "")
    private var isHovered = false { didSet { needsDisplay = true } }

    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
        let icon = NSImageView(image: FileIcon.image(for: url, isDirectory: true, size: 13) ?? NSImage())
        name.stringValue = url.lastPathComponent
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        place.stringValue = Self.shortPath(url.deletingLastPathComponent())
        place.font = .systemFont(ofSize: 11)
        place.lineBreakMode = .byTruncatingMiddle
        place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, name, place] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            place.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
            place.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            place.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        toolTip = url.path
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Open \(url.lastPathComponent)"))
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// "~/projects" for a folder in the home folder.
    static func shortPath(_ url: URL) -> String {
        let path = url.path
        guard let home = getpwuid(getuid())?.pointee.pw_dir.map({ String(cString: $0) }), path.hasPrefix(home) else { return path }
        return "~" + path.dropFirst(home.count)
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = SidebarPalette.current(for: effectiveAppearance)
        name.textColor = palette.text
        place.textColor = palette.tertiary
        guard isHovered else { return }
        palette.hover.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
}
