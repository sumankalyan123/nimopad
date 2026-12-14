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
        let thickness = (CGFloat(digits) * digitWidth + 26).rounded()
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
        var line = index.lineNumber(at: characters.location)
        while line <= index.lineCount {
            let start = index.startOffset(ofLine: line)
            if start > NSMaxRange(characters) { break }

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
                label.draw(at: NSPoint(x: ruleThickness - size.width - 14, y: y), withAttributes: attributes)
            }
            line += 1
        }
    }
}
