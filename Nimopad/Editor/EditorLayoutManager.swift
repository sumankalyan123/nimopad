import AppKit

/// TextKit 1 layout manager with three extras:
/// - comfortable line height (text vertically centred in taller lines),
/// - "Show Invisibles": draws · for spaces, → for tabs, ¬ for line breaks,
/// - folding: folded text gets no glyphs and no line breaks, and a ⋯ pill is drawn where it
///   starts. The text itself is untouched.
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

    // MARK: Folding

    /// Folded character ranges (each from the end of a block's first line to the end of its
    /// last line), sorted. One may lie inside another: it stays folded when the outer opens.
    private(set) var folds: [NSRange] = []
    /// The union of `folds`: what's hidden, sorted and not overlapping.
    private var hidden: [NSRange] = []
    var foldMarkerColor: NSColor = .secondaryLabelColor
    var foldMarkerBackground: NSColor = .quaternaryLabelColor

    func fold(_ range: NSRange) {
        guard range.length > 0, !folds.contains(range) else { return }
        folds.append(range)
        foldsDidChange(touching: range)
    }

    func unfold(_ range: NSRange) {
        guard let index = folds.firstIndex(of: range) else { return }
        folds.remove(at: index)
        foldsDidChange(touching: range)
    }

    /// Opens the folds that make up a hidden stretch (folds inside them stay folded).
    func unfoldOutermost(in hiddenRange: NSRange) {
        let inside = folds.filter { NSIntersectionRange($0, hiddenRange).length == $0.length }
        let outer = inside.filter { fold in !inside.contains { $0 != fold && NSIntersectionRange($0, fold).length == fold.length && $0.length > fold.length } }
        guard !outer.isEmpty else { return }
        folds.removeAll { fold in outer.contains(fold) }
        foldsDidChange(touching: hiddenRange)
    }

    func unfoldAll() {
        guard !folds.isEmpty else { return }
        let all = hidden
        folds = []
        for range in all { foldsDidChange(touching: range) }
    }

    /// Whether the character is folded away.
    func isHidden(_ index: Int) -> Bool { hiddenRange(containing: index) != nil }

    /// The outermost fold holding `index`.
    func hiddenRange(containing index: Int) -> NSRange? {
        var low = 0, high = hidden.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = hidden[mid]
            if index < range.location { high = mid - 1 }
            else if index >= NSMaxRange(range) { low = mid + 1 }
            else { return range }
        }
        return nil
    }

    private func foldsDidChange(touching range: NSRange) {
        folds.sort { $0.location < $1.location || ($0.location == $1.location && $0.length > $1.length) }
        hidden = []
        for fold in folds {
            if let last = hidden.last, fold.location < NSMaxRange(last) {
                hidden[hidden.count - 1] = NSUnionRange(last, fold)
            } else {
                hidden.append(fold)
            }
        }
        let length = textStorage?.length ?? 0
        let safe = NSIntersectionRange(range, NSRange(location: 0, length: length))
        invalidateGlyphs(forCharacterRange: safe, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: safe, actualCharacterRange: nil)
        invalidateDisplay(forCharacterRange: NSRange(location: 0, length: length))
    }

    /// Edits move the folds after them; an edit inside (or touching) a fold opens it.
    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        var opened: [NSRange] = []
        if editMask.contains(.editedCharacters), !folds.isEmpty {
            let old = NSRange(location: newCharRange.location, length: newCharRange.length - delta)
            folds = folds.compactMap { fold in
                if NSMaxRange(old) <= fold.location {   // before it (typing at the end of its first line too)
                    return NSRange(location: fold.location + delta, length: fold.length)
                }
                if old.location > NSMaxRange(fold) { return fold }
                opened.append(fold)
                return nil
            }
            hidden = []
            for fold in folds.sorted(by: { $0.location < $1.location }) {
                if let last = hidden.last, fold.location < NSMaxRange(last) { hidden[hidden.count - 1] = NSUnionRange(last, fold) }
                else { hidden.append(fold) }
            }
        }
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                             invalidatedRange: invalidatedCharRange)
        if !opened.isEmpty {
            // (After the edit is laid out: the opened text gets its glyphs back.)
            // (Text layout only ever happens on the main thread.)
            nonisolated(unsafe) weak let manager = self
            DispatchQueue.main.async {
                guard let self = manager, let length = self.textStorage?.length else { return }
                for range in opened {
                    let safe = NSIntersectionRange(NSRange(location: max(0, range.location - 1), length: range.length + 2),
                                                   NSRange(location: 0, length: length))
                    self.invalidateGlyphs(forCharacterRange: safe, changeInLength: 0, actualCharacterRange: nil)
                    self.invalidateLayout(forCharacterRange: safe, actualCharacterRange: nil)
                }
                self.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: length))
                self.onFoldsOpenedByEdit?()
            }
        }
    }

    /// An edit opened folds (the gutter redraws its arrows).
    var onFoldsOpenedByEdit: (() -> Void)?

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard !hidden.isEmpty, glyphRange.length > 0 else { return 0 }
        let first = characterIndexes[0], last = characterIndexes[glyphRange.length - 1]
        // Nothing folded in this run of glyphs: AppKit's own.
        guard hidden.contains(where: { $0.location <= last && NSMaxRange($0) > first }) else { return 0 }
        var changed = [NSLayoutManager.GlyphProperty](UnsafeBufferPointer(start: properties, count: glyphRange.length))
        for index in 0..<glyphRange.length where isHidden(characterIndexes[index]) {
            // Line breaks keep their kind (they're told to take no room below); the rest vanish.
            if !changed[index].contains(.controlCharacter) { changed[index] = .null }
        }
        changed.withUnsafeBufferPointer { buffer in
            setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        }
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        isHidden(charIndex) ? .zeroAdvancement : action
    }

    /// Where a fold's ⋯ pill is drawn (text container coordinates), after its first line.
    func markerRect(for fold: NSRange) -> NSRect? {
        guard fold.location > 0 || fold.length > 0, let container = textContainers.first,
              fold.location <= (textStorage?.length ?? 0) else { return nil }
        let glyph = glyphIndexForCharacter(at: max(0, fold.location - 1))
        let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        guard used.height > 0 else { return nil }
        let lastVisible = fold.location > 0 ? boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container) : .zero
        let x = (fold.location > 0 ? lastVisible.maxX : used.minX) + 6
        let height = min(used.height - 4, (editorFont.ascender - editorFont.descender) + 2)
        return NSRect(x: x, y: used.midY - height / 2, width: 26, height: height)
    }

    /// The fold whose ⋯ pill is at `point` (text container coordinates).
    func fold(atMarker point: NSPoint) -> NSRange? {
        hidden.first { range in markerRect(for: range)?.insetBy(dx: -3, dy: -2).contains(point) == true }
    }

    private func drawFoldMarkers(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard !hidden.isEmpty else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        for range in hidden where range.location >= characters.location - 1 && range.location <= NSMaxRange(characters) {
            guard var rect = markerRect(for: range) else { continue }
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            foldMarkerBackground.setFill()
            pill.fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(9, editorFont.pointSize * 0.8), weight: .bold),
                .foregroundColor: foldMarkerColor,
            ]
            let dots = "⋯" as NSString
            let size = dots.size(withAttributes: attributes)
            dots.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
    }

    // MARK: Invisibles

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        drawFoldMarkers(forGlyphRange: glyphsToShow, at: origin)
        guard showsInvisibles, let storage = textStorage else { return }

        let text = storage.mutableString
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [.font: editorFont, .foregroundColor: invisiblesColor]

        for index in characters.location..<NSMaxRange(characters) where !isHidden(index) {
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
