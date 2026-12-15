import AppKit
import NimoCore

/// The line-number column on the left of the editor.
/// Only the visible lines are drawn, so it stays fast in huge files.
@MainActor
final class LineNumberGutter: NSRulerView {
    private weak var textView: NSTextView?
    private let lineIndex: () -> LineIndex
    private var numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    var theme: Theme = .paper { didSet { needsDisplay = true } }
    /// Vertical centre (gutter coordinates) of each line number drawn last time — used by tests.
    private(set) var lastDrawnLabels: [Int: CGFloat] = [:]
    /// Folding: whether a line starts a block, and whether it's folded (an arrow is drawn).
    var foldMark: ((Int) -> EditorViewController.FoldMark)?
    /// An arrow was clicked.
    var onToggleFold: ((Int) -> Void)?
    /// The arrows drawn last time, by line (tests).
    private(set) var lastDrawnFoldMarks: [Int: EditorViewController.FoldMark] = [:]
    /// Room on the right for the arrows.
    static let foldColumnWidth: CGFloat = 14

    init(scrollView: NSScrollView, textView: NSTextView, lineIndex: @escaping () -> LineIndex) {
        self.textView = textView
        self.lineIndex = lineIndex
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 44
        // Since macOS 14 views don't clip to their bounds by default, and AppKit may hand us
        // a dirty rect far larger than the gutter. Without clipping, filling it paints over
        // the whole editor (the "blank window" bug).
        clipsToBounds = true
    }

    required init(coder: NSCoder) { fatalError("Not used") }

    override var isFlipped: Bool { true }

    func setFontSize(_ editorFontSize: CGFloat) {
        numberFont = .monospacedDigitSystemFont(ofSize: (editorFontSize * 0.85).rounded(), weight: .regular)
        updateThickness()
        needsDisplay = true
    }

    /// Widens the gutter when line numbers get more digits (999 → 1000).
    func updateThickness() {
        let digits = max(3, String(lineIndex().lineCount).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let thickness = (CGFloat(digits) * digitWidth + 26 + Self.foldColumnWidth - 6).rounded()
        if abs(thickness - ruleThickness) > 0.5 {
            let old = ruleThickness
            ruleThickness = thickness
            onThicknessChange?(old)
        }
    }

    /// The column got wider or narrower (more digits): the editor moves its text to match.
    var onThicknessChange: ((_ old: CGFloat) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let area = dirtyRect.intersection(bounds)
        theme.gutterBackground.setFill()
        area.fill()
        theme.separator.setFill()
        NSRect(x: bounds.maxX - 1, y: area.minY, width: 1, height: area.height).fill()
        drawHashMarksAndLabels(in: area)
    }

    private func layoutLineHeight(_ layoutManager: NSLayoutManager) -> CGFloat {
        (layoutManager as? EditorLayoutManager)?.lineHeight ?? 18
    }

    private static func arrow(_ name: String, colour: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [colour])))
    }

    /// ⌄ for a block that can fold, › (in the accent colour) for one that's folded.
    private func drawFoldArrow(_ mark: EditorViewController.FoldMark, centreY: CGFloat) {
        let folded = mark == .folded
        let colour = folded ? theme.accent : (isHovered ? theme.gutterCurrentText : theme.gutterText.withAlphaComponent(0.7))
        guard let image = Self.arrow(folded ? "chevron.right" : "chevron.down", colour: colour) else { return }
        let size = image.size
        let x = ruleThickness - Self.foldColumnWidth + (Self.foldColumnWidth - size.width) / 2 - 3
        image.draw(in: NSRect(x: x, y: centreY - size.height / 2, width: size.width, height: size.height))
    }

    // MARK: Clicks and hover

    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// The line at a point in the gutter.
    func line(at point: NSPoint) -> Int? {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
        let inText = textView.convert(point, from: self)
        let inContainer = NSPoint(x: 0, y: inText.y - textView.textContainerOrigin.y)
        let length = (textView.string as NSString).length
        guard length > 0 else { return 1 }
        let glyph = layoutManager.glyphIndex(for: inContainer, in: container)
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        // The start of that line (a fold's line: its first, visible line).
        let fragmentGlyphs = NSRange(location: glyph, length: 0)
        var effective = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: fragmentGlyphs.location, effectiveRange: &effective)
        let lineStart = layoutManager.characterIndexForGlyph(at: effective.location)
        return lineIndex().lineNumber(at: min(lineStart, character))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let line = line(at: point), let mark = foldMark?(line), mark != .none {
            onToggleFold?(line)
            needsDisplay = true
            return
        }
        super.mouseDown(with: event)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let index = lineIndex()
        let length = (textView.string as NSString).length
        let origin = textView.textContainerOrigin

        var visible = textView.visibleRect
        visible.origin.x -= origin.x
        visible.origin.y -= origin.y
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        var characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // The empty last line has no glyphs; make sure it's still considered visible.
        if NSMaxRange(characters) >= length - 1 { characters.length = max(0, length - characters.location) }

        let selection = textView.selectedRange()
        let currentLine = index.lineNumber(at: selection.location)
        let offsetY = convert(NSPoint.zero, from: textView).y
        let numberHeight = numberFont.ascender - numberFont.descender

        lastDrawnLabels = [:]
        lastDrawnFoldMarks = [:]
        let editorLayout = layoutManager as? EditorLayoutManager
        var line = index.lineNumber(at: characters.location)
        while line <= index.lineCount {
            let start = index.startOffset(ofLine: line)
            if start > NSMaxRange(characters) { break }
            // Lines folded away have no number: carry on after the fold.
            if let hidden = editorLayout?.hiddenRange(containing: start), start > hidden.location {
                line = index.lineNumber(at: NSMaxRange(hidden)) + 1
                continue
            }

            let fragment: NSRect
            if start >= length {
                // Empty last line (or empty document).
                fragment = (layoutManager as? EditorLayoutManager)?.emptyLastLineRect() ?? layoutManager.extraLineFragmentRect
            } else {
                let glyph = layoutManager.glyphIndexForCharacter(at: start)
                fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            if fragment.height > 0 {
                lastDrawnLabels[line] = offsetY + origin.y + fragment.midY
                let isCurrent = line == currentLine && selection.length == 0
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: numberFont,
                    .foregroundColor: isCurrent ? theme.gutterCurrentText : theme.gutterText,
                ]
                let label = String(line) as NSString
                let size = label.size(withAttributes: attributes)
                let y = offsetY + origin.y + fragment.minY + (fragment.height - numberHeight) / 2
                label.draw(at: NSPoint(x: ruleThickness - size.width - Self.foldColumnWidth - 4, y: y), withAttributes: attributes)
                if let mark = foldMark?(line), mark != .none {
                    lastDrawnFoldMarks[line] = mark
                    drawFoldArrow(mark, centreY: offsetY + origin.y + fragment.minY + min(fragment.height, layoutLineHeight(layoutManager)) / 2)
                }
            }
            line += 1
        }
    }
}
