import AppKit

/// TextKit 1 layout manager with two extras:
/// - comfortable line height (text vertically centred in taller lines),
/// - "Show Invisibles": draws · for spaces, → for tabs, ¬ for line breaks.
final class EditorLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    var showsInvisibles = false {
        didSet { if oldValue != showsInvisibles { invalidateAllDisplay() } }
    }
    var lineHeightMultiple: CGFloat = 1.35 {
        didSet { if oldValue != lineHeightMultiple { invalidateAllLayout() } }
    }
    var editorFont: NSFont = .monospacedSystemFont(ofSize: 14, weight: .regular) {
        didSet { invalidateAllLayout() }
    }
    var invisiblesColor: NSColor = .tertiaryLabelColor

    override init() {
        super.init()
        delegate = self
        allowsNonContiguousLayout = true   // big files: lay out only what's visible
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Height of one line of text, including the extra spacing.
    var lineHeight: CGFloat { (defaultLineHeight(for: editorFont) * lineHeightMultiple).rounded() }

    /// Rectangle of the empty line after the last line break (or of the only line of an
    /// empty document). AppKit's `extraLineFragmentRect` is zero until layout has run, and
    /// is never taller than the font, so compute it ourselves when needed.
    func emptyLastLineRect() -> NSRect {
        let extra = extraLineFragmentRect
        if extra.height > 0 { return NSRect(x: extra.minX, y: extra.minY, width: extra.width, height: lineHeight) }
        let glyphCount = numberOfGlyphs
        guard glyphCount > 0 else { return NSRect(x: 0, y: 0, width: 1, height: lineHeight) }
        let last = lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
        return NSRect(x: 0, y: last.maxY, width: 1, height: lineHeight)
    }

    private func invalidateAllLayout() {
        let length = textStorage?.length ?? 0
        invalidateLayout(forCharacterRange: NSRange(location: 0, length: length), actualCharacterRange: nil)
    }

    private func invalidateAllDisplay() {
        invalidateDisplay(forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0))
    }

    // MARK: Line height

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        let target = lineHeight
        let current = lineFragmentRect.pointee.height
        guard target > current else { return false }
        let extra = target - current
        lineFragmentRect.pointee.size.height = target
        lineFragmentUsedRect.pointee.size.height = target
        baselineOffset.pointee += extra / 2
        return true
    }

    // MARK: Invisibles

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard showsInvisibles, let storage = textStorage else { return }

        let text = storage.mutableString
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [.font: editorFont, .foregroundColor: invisiblesColor]

        for index in characters.location..<NSMaxRange(characters) {
            let symbol: String
            switch text.character(at: index) {
            case 0x20: symbol = "·"            // space
            case 0x09: symbol = "→"            // tab
            case 0x0A: symbol = "¬"            // LF (also the LF of CRLF)
            case 0x0D:                         // CR: only if not followed by LF
                if index + 1 < text.length, text.character(at: index + 1) == 0x0A { continue }
                symbol = "¬"
            case 0xA0: symbol = "°"            // non-breaking space
            default: continue
            }
            let glyph = glyphIndexForCharacter(at: index)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let baseline = location(forGlyphAt: glyph)
            let point = NSPoint(x: origin.x + fragment.minX + baseline.x,
                                y: origin.y + fragment.minY + baseline.y - editorFont.ascender)
            (symbol as NSString).draw(at: point, withAttributes: attributes)
        }
    }
}
