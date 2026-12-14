import AppKit
import NimoCore

/// Colours the visible part of the editor. Colours are TextKit "temporary attributes":
/// display-only, never saved into the file and never part of undo. Only the lines on
/// screen (plus a margin) are lexed, so huge files stay fast.
@MainActor
final class SyntaxHighlighter {
    private weak var textView: NSTextView?
    private let lineIndex: () -> LineIndex
    private var lexer: Lexer
    private var cache = SyntaxStateCache()
    private var pending = false
    /// Lines longer than this (minified files) are left uncoloured to keep typing fast.
    static let maxLineLength = 20_000
    /// Lines lexed per pass when catching up far down a file (a few milliseconds' work).
    static let catchUpSlice = 5_000
    /// True while still catching up (for tests).
    var isCatchingUp: Bool { pending }

    var language: Language {
        didSet {
            guard oldValue != language else { return }
            lexer = Lexer(language: language)
            cache.reset()
            setNeedsHighlight()
        }
    }
    var theme: Theme = .paper { didSet { setNeedsHighlight() } }

    init(textView: NSTextView, language: Language, lineIndex: @escaping () -> LineIndex) {
        self.textView = textView
        self.language = language
        self.lineIndex = lineIndex
        lexer = Lexer(language: language)
    }

    /// The text changed at `location`: lines from there on may lex differently.
    func textDidChange(at location: Int) {
        let line = lineIndex().lineNumber(at: location) - 1
        cache.invalidate(afterLine: max(0, line - 1))
        setNeedsHighlight()
    }

    /// Recolour soon (coalesces many calls into one pass after layout).
    func setNeedsHighlight() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = false
                self?.highlightVisible()
            }
        }
    }

    /// Colours the lines currently on screen (plus a margin).
    func highlightVisible() {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let text = (textView.textStorage?.mutableString ?? NSMutableString()) as NSString
        guard text.length > 0 else { return }
        let lines = lineIndex()

        var visible = textView.visibleRect.insetBy(dx: 0, dy: -textView.visibleRect.height)   // one screen margin
        visible.origin.y = max(0, visible.origin.y - textView.textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let firstLine = lines.lineNumber(at: characters.location) - 1
        let lastLine = lines.lineNumber(at: max(characters.location, NSMaxRange(characters) - 1)) - 1

        let start = lines.startOffset(ofLine: firstLine + 1)
        let end = lastLine + 1 < lines.lineCount ? lines.startOffset(ofLine: lastLine + 2) : text.length
        let whole = NSRange(location: start, length: max(0, min(end, text.length) - start))
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: whole)
        guard language.family != .plain else { return }

        // Far below what's been lexed (a jump to the end of a big file): catch up a slice at a
        // time between screen updates, and colour the screen once the state there is known.
        if firstLine - cache.knownLines > Self.catchUpSlice {
            if !cache.advance(toward: firstLine, maxLines: Self.catchUpSlice, lexer: lexer, text: text, lines: lines,
                              maxLineLength: Self.maxLineLength) {
                setNeedsHighlight()
                return
            }
        }
        var state = cache.state(atLine: firstLine, lexer: lexer, text: text, lines: lines, maxLineLength: Self.maxLineLength)
        for line in firstLine...lastLine {
            let range = SyntaxStateCache.contentRange(ofLine: line, text: text, lines: lines)
            if range.length > Self.maxLineLength { state = .normal; continue }
            let (tokens, next) = lexer.tokenize(text, line: range, state: state)
            for token in tokens where token.length > 0 {
                let tokenRange = NSRange(location: token.location, length: token.length)
                layoutManager.addTemporaryAttribute(.foregroundColor, value: theme.color(for: token.kind), forCharacterRange: tokenRange)
                if token.kind == .link {
                    layoutManager.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: tokenRange)
                }
            }
            state = next
        }
    }

    /// The token kinds currently applied at an offset (used by tests).
    func colorAt(_ offset: Int) -> NSColor? {
        textView?.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: offset, effectiveRange: nil) as? NSColor
    }
}
