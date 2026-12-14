import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A picture opened in a tab (PNG, JPEG, GIF, HEIC, WebP…): shown by `ImageViewer`, read-only.
/// SVG files are text, so they open in the editor, with the picture as their preview.
struct ImageFile {
    let url: URL
    let image: NSImage
    /// In pixels (after the camera's rotation is applied).
    let pixelSize: NSSize
    /// How big "Actual Size" shows it, in points.
    let pointSize: NSSize
    let byteCount: Int
    /// What macOS calls the format ("PNG image", "HEIF Image").
    let kind: String
    /// More than 1 for an animated GIF or PNG.
    let frameCount: Int

    /// The file's name says it's a picture macOS can show (not SVG, which is text).
    static func isImageName(_ url: URL) -> Bool {
        guard !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .image), !type.conforms(to: .svg) else { return false }
        return NSImage.imageTypes.contains(type.identifier)
    }

    /// Reads the picture, or nil if macOS can't (not an image, or damaged).
    static func load(_ url: URL) -> ImageFile? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let typeID = CGImageSourceGetType(source) as String?,
              let type = UTType(typeID), !type.conforms(to: .svg), !type.conforms(to: .pdf),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0,
              let image = NSImage(contentsOf: url), image.isValid else { return nil }
        // Orientations 5–8 turn the picture a quarter: its width is the stored height.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let pixels = orientation >= 5 ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
        // A Retina screenshot (144 dpi) shows at the size it had on screen; anything else at
        // one point per pixel (a 300 dpi scan isn't shrunk to its paper size).
        let isRetina = abs(image.size.width * 2 - pixels.width) < 1 && abs(image.size.height * 2 - pixels.height) < 1
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        let frames = (image.representations.first as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1
        return ImageFile(url: url, image: image, pixelSize: pixels, pointSize: isRetina ? image.size : pixels,
                         byteCount: bytes, kind: type.localizedDescription ?? String(localized: "Image"),
                         frameCount: max(frames, 1))
    }

    /// "1,920 × 1,080"
    var dimensions: String {
        "\(Int(pixelSize.width).formatted()) × \(Int(pixelSize.height).formatted())"
    }

    /// "PNG image · 1,920 × 1,080 · 245 KB", plus the frames of an animation.
    var summary: String {
        var parts = [kind, dimensions, ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)]
        if frameCount > 1 { parts.append(String(localized: "\(frameCount) frames")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - The zoomable picture

/// A picture on a canvas: centred, zoomed to fit the window until you zoom yourself (pinch,
/// ⌘+ and ⌘−), sharp pixels when zoomed in, a checkerboard behind see-through parts.
@MainActor
final class ImageScrollView: NSScrollView {
    private let canvas = ImageCanvas()
    /// Room around the picture when it's zoomed to fit.
    static let margin: CGFloat = 24
    static let zoomSteps: [CGFloat] = [0.05, 0.1, 0.15, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32]

    /// Follows the window's size (true until the user zooms).
    private(set) var isFitting = true
    /// The zoom asked for (1 = actual size). `magnification` gets there a moment later, when
    /// it's animated: quick ⌘+ presses step on from here.
    private(set) var zoom: CGFloat = 1
    /// The zoom changed (the banner shows it).
    var onZoomChange: (() -> Void)?
    /// How far "fit" may enlarge a small picture (1: never; an SVG preview enlarges icons).
    var largestFittingZoom: CGFloat = 1

    var image: NSImage? {
        get { canvas.image }
        set { show(newValue, size: newValue?.size ?? .zero, frames: 1) }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        contentView = CenteringClipView()
        documentView = canvas
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        // See EditorViewController: the scroll view's own background can be drawn over its content.
        drawsBackground = false
        contentView.drawsBackground = false
        allowsMagnification = true
        minMagnification = Self.zoomSteps.first!
        maxMagnification = Self.zoomSteps.last!
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        setAccessibilityLabel(String(localized: "Picture"))
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Shows a picture at `size` points; `frames` > 1 plays it (an animated GIF).
    func show(_ image: NSImage?, size: NSSize, frames: Int) {
        let changedSize = canvas.frame.size != size
        canvas.set(image, animated: frames > 1)
        canvas.setFrameSize(size)
        if changedSize || isFitting { zoomToFit() }
    }

    /// The zoom that fits the whole picture in the window (not above `largestFittingZoom`).
    var fittingMagnification: CGFloat {
        let size = canvas.frame.size
        guard size.width > 0, size.height > 0 else { return 1 }
        let room = NSSize(width: max(contentSize.width - Self.margin * 2, 40), height: max(contentSize.height - Self.margin * 2, 40))
        return min(largestFittingZoom, room.width / size.width, room.height / size.height)
    }

    func zoomToFit() {
        isFitting = true
        setMagnification(max(fittingMagnification, minMagnification))
    }

    func zoomToActualSize() { zoom(to: 1) }

    func zoomIn() { zoom(to: Self.zoomSteps.first { $0 > zoom + 0.001 } ?? maxMagnification) }

    func zoomOut() { zoom(to: Self.zoomSteps.last { $0 < zoom - 0.001 } ?? minMagnification) }

    func zoom(toPercent percent: Int) { zoom(to: CGFloat(percent) / 100) }

    private func zoom(to value: CGFloat) {
        isFitting = false
        setMagnification(value)
    }

    /// Zooms around the middle of what's visible, smoothly (unless Reduce Motion is on).
    private func setMagnification(_ value: CGFloat) {
        zoom = value
        let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        if window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, abs(value - magnification) > 0.001 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setMagnification(value, centeredAt: center)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.zoomDidChange() }
            }
        } else {
            setMagnification(value, centeredAt: center)
        }
        zoomDidChange()
    }

    @objc private func userMagnified() {
        isFitting = false
        zoom = magnification
        zoomDidChange()
    }

    /// A picture smaller than the window stays in its middle (also once the window or the
    /// pane has changed size, which doesn't ask the clip view again by itself).
    private func recenter() {
        let clip = contentView
        let origin = clip.constrainBoundsRect(clip.bounds).origin
        guard abs(origin.x - clip.bounds.origin.x) > 0.01 || abs(origin.y - clip.bounds.origin.y) > 0.01 else { return }
        clip.setBoundsOrigin(origin)
        reflectScrolledClipView(clip)
    }

    private func zoomDidChange() {
        recenter()
        canvas.needsDisplay = true
        onZoomChange?()
    }

    override func layout() {
        super.layout()
        defer { recenter() }
        let fitting = max(fittingMagnification, minMagnification)
        if isFitting, abs(zoom - fitting) > 0.001 || abs(magnification - fitting) > 0.001 {
            zoom = fitting
            setMagnification(fitting, centeredAt: NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
            onZoomChange?()
        }
    }

    /// "48%"
    var zoomLabel: String { "\(Int((zoom * 100).rounded()).formatted())%" }
}

/// Keeps a picture smaller than the window in its middle, not its corner.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

/// Draws the picture over a checkerboard (seen through transparent parts). Zoomed in to 200%
/// or more, pixels stay square and sharp, as in any image editor.
final class ImageCanvas: NSView {
    private(set) var image: NSImage?
    /// Plays animated GIFs (drawing the image ourselves would show only the first frame).
    private var player: NSImageView?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true   // the checkerboard is only behind the picture
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func set(_ image: NSImage?, animated: Bool) {
        self.image = image
        if animated, let image {
            let player = self.player ?? NSImageView()
            player.imageScaling = .scaleAxesIndependently
            player.animates = true
            player.frame = bounds
            player.autoresizingMask = [.width, .height]
            player.image = image
            if player.superview == nil { addSubview(player) }
            self.player = player
        } else {
            player?.removeFromSuperview()
            player = nil
        }
        needsDisplay = true
    }

    private var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    override func draw(_ rect: NSRect) {
        let dirtyRect = rect.intersection(bounds)
        guard !dirtyRect.isEmpty else { return }
        let dark = Theme.current(for: effectiveAppearance).isDark
        // Squares of 8 points on screen, whatever the zoom.
        let square = 8 / max(magnification, 0.01)
        (dark ? NSColor(white: 0.20, alpha: 1) : NSColor(white: 1, alpha: 1)).setFill()
        dirtyRect.fill()
        (dark ? NSColor(white: 0.25, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        let firstColumn = Int(floor(dirtyRect.minX / square)), lastColumn = Int(ceil(dirtyRect.maxX / square))
        let firstRow = Int(floor(dirtyRect.minY / square)), lastRow = Int(ceil(dirtyRect.maxY / square))
        if (lastColumn - firstColumn) * (lastRow - firstRow) < 200_000 {
            for row in firstRow..<lastRow {
                for column in firstColumn..<lastColumn where (row + column) % 2 != 0 {
                    NSRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square).fill()
                }
            }
        }
        guard player == nil, let image else { return }
        NSGraphicsContext.current?.imageInterpolation = magnification >= 2 ? .none : .high
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - The tab

/// An image tab: a bar with what the picture is and the zoom, and the picture below.
@MainActor
final class ImageViewer: NSView, NSMenuItemValidation {
    let file: ImageFile
    let scrollView = ImageScrollView()
    let infoLabel = NSTextField(labelWithString: "")
    /// The zoom ("48%"), and a menu of zooms to pick from.
    let zoomMenu = NSPopUpButton(frame: .zero, pullsDown: true)
    let fitButton = ToggleButton()
    /// The zoom changed (the status bar shows it).
    var onChange: (() -> Void)?

    init(file: ImageFile) {
        self.file = file
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        build()
        scrollView.show(file.image, size: file.pointSize, frames: file.frameCount)
        scrollView.onZoomChange = { [weak self] in self?.zoomDidChange() }
        zoomDidChange()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private func build() {
        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        infoLabel.stringValue = file.summary
        infoLabel.font = .systemFont(ofSize: 12)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.toolTip = String(localized: "Read-only: Nimopad shows pictures but doesn't edit them.")

        let zoomOut = Self.button(symbol: "minus.magnifyingglass", help: String(localized: "Zoom Out (⌘−)"), action: #selector(zoomOut(_:)), target: self)
        let zoomIn = Self.button(symbol: "plus.magnifyingglass", help: String(localized: "Zoom In (⌘+)"), action: #selector(zoomIn(_:)), target: self)
        zoomMenu.bezelStyle = .accessoryBarAction
        zoomMenu.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        zoomMenu.toolTip = String(localized: "Zoom")
        zoomMenu.setAccessibilityLabel(String(localized: "Zoom"))
        (zoomMenu.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
        zoomMenu.menu = zoomChoices()
        fitButton.title = String(localized: "Fit")
        fitButton.font = .systemFont(ofSize: 11)
        fitButton.setButtonType(.pushOnPushOff)
        fitButton.bezelStyle = .accessoryBarAction
        fitButton.target = self
        fitButton.action = #selector(zoomToFit(_:))
        fitButton.toolTip = String(localized: "Zoom to Fit the window")
        let finder = Self.button(symbol: "folder", help: String(localized: "Show in Finder"), action: #selector(showInFinder(_:)), target: self)

        let left = NSStackView(views: [icon, infoLabel])
        let right = NSStackView(views: [zoomOut, zoomMenu, zoomIn, fitButton, finder])
        right.spacing = 4
        right.setCustomSpacing(10, after: zoomIn)
        right.setCustomSpacing(10, after: fitButton)
        for stack in [left, right] {
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            banner.addSubview(stack)
        }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: topAnchor),
            banner.leadingAnchor.constraint(equalTo: leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: 36),
            left.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            left.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            right.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            zoomMenu.widthAnchor.constraint(equalToConstant: 88),
            scrollView.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 1),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        menu = contextMenu()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Image viewer"))
    }

    static func button(symbol: String, help: String, action: Selector, target: AnyObject) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)!, target: target, action: action)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = true
        button.toolTip = help
        return button
    }

    /// The zoom button's menu: its title (the zoom now), then the choices.
    private func zoomChoices() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "")   // a pull-down's title
        menu.addItem(withTitle: String(localized: "Zoom to Fit"), action: #selector(zoomToFit(_:)), keyEquivalent: "").target = self
        let actual = menu.addItem(withTitle: String(localized: "Actual Size"), action: #selector(actualSize(_:)), keyEquivalent: "")
        actual.target = self
        menu.addItem(.separator())
        for percent in [25, 50, 200, 400] {
            let item = menu.addItem(withTitle: "\(percent)%", action: #selector(zoomToPercent(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
        }
        return menu
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Copy Image"), action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Show in Finder"), action: #selector(showInFinder(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Zoom to Fit"), action: #selector(zoomToFit(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Actual Size"), action: #selector(actualSize(_:)), keyEquivalent: "").target = self
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 36, width: bounds.width, height: 1).fill()   // under the 36 pt banner (flipped view)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func zoomDidChange() {
        zoomMenu.menu?.items.first?.title = scrollView.zoomLabel
        zoomMenu.synchronizeTitleAndSelectedItem()
        fitButton.state = scrollView.isFitting ? .on : .off
        onChange?()
    }

    // MARK: Actions

    @objc func zoomIn(_ sender: Any?) { scrollView.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { scrollView.zoomOut() }
    @objc func actualSize(_ sender: Any?) { scrollView.zoomToActualSize() }
    @objc func zoomToFit(_ sender: Any?) { scrollView.zoomToFit() }
    @objc func zoomToPercent(_ sender: NSMenuItem) { scrollView.zoom(toPercent: sender.tag) }

    /// ⌘C: the picture, for pasting into another app.
    @objc func copy(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([file.image])
    }

    @objc func showInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(zoomToFit(_:)) { item.state = scrollView.isFitting ? .on : .off }
        if item.action == #selector(actualSize(_:)) { item.state = !scrollView.isFitting && abs(scrollView.zoom - 1) < 0.001 ? .on : .off }
        if item.action == #selector(zoomToPercent(_:)) { item.state = !scrollView.isFitting && abs(scrollView.zoom * 100 - CGFloat(item.tag)) < 0.1 ? .on : .off }
        return true
    }
}

// MARK: - SVG preview

/// The picture an SVG file draws, beside its code (View ▸ SVG Preview). Redrawn a moment
/// after typing stops; while the code isn't a valid SVG, the last good picture stays.
@MainActor
final class PicturePreviewView: NSView {
    let scrollView = ImageScrollView()
    private let problemLabel = NSTextField(labelWithString: String(localized: "This SVG can't be drawn yet"))
    private var pending: Task<Void, Never>?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.largestFittingZoom = 8   // a 24-point icon is drawn big enough to see
        problemLabel.font = .systemFont(ofSize: 11)
        problemLabel.textColor = .secondaryLabelColor
        problemLabel.isHidden = true
        problemLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        addSubview(problemLabel)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            problemLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            problemLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "SVG preview"))
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()   // between the code and the picture
    }

    /// Draws `svg` now.
    func render(_ svg: String) {
        pending?.cancel()
        let picture = NSImage(data: Data(svg.utf8))
        let drawable = picture.map { $0.isValid && $0.size.width > 0 && $0.size.height > 0 } ?? false
        problemLabel.isHidden = drawable
        guard drawable, let picture else { return }
        scrollView.image = picture
    }

    /// Draws the text a moment after the last edit.
    func setNeedsRender(_ text: @escaping @MainActor () -> String) {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.render(text())
        }
    }
}
