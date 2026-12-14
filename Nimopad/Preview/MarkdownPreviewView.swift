import AppKit

/// The live Markdown preview shown beside the editor (View ▸ Markdown Preview, ⇧⌘M).
/// Read-only, selectable, links clickable; refreshes ~0.3 s after typing stops.
@MainActor
final class MarkdownPreviewView: NSView {
    let textView = NSTextView()
    private let scrollView = NSScrollView()
    private var pendingRender: DispatchWorkItem?
    private(set) var renderCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.textContainerInset = NSSize(width: 24, height: 20)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "Markdown preview"))
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private var theme: Theme = .paper

    func apply(theme: Theme) {
        self.theme = theme
        textView.backgroundColor = theme.background
        textView.drawsBackground = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).intersection(dirtyRect).fill()
    }

    /// Re-renders soon (coalesces fast typing).
    func setNeedsRender(_ markdown: @escaping () -> String) {
        pendingRender?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.render(markdown()) }
        }
        pendingRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func render(_ markdown: String) {
        var style = MarkdownRenderer.Style()
        style.text = theme.text
        style.secondary = theme.tokens[.comment] ?? .secondaryLabelColor
        style.accent = theme.accent
        style.codeText = theme.text
        style.codeBackground = theme.isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.045)
        let visibleFraction = scrollFraction
        textView.textStorage?.setAttributedString(MarkdownRenderer.render(markdown, style: style))
        scrollFraction = visibleFraction
        renderCount += 1
    }

    /// Position as a fraction of the document (used to keep the preview near the editor).
    var scrollFraction: CGFloat {
        get {
            let height = textView.frame.height - scrollView.contentSize.height
            return height > 0 ? scrollView.contentView.bounds.origin.y / height : 0
        }
        set {
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)
            let height = textView.frame.height - scrollView.contentSize.height
            guard height > 0 else { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(1, newValue)) * height))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
