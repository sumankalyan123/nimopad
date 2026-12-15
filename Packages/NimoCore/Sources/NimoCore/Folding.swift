import Foundation

/// A block of lines that can be folded away: `startLine` stays visible (with a ⋯ marker at
/// its end); lines `startLine + 1 … endLine` are hidden. Lines count from 1.
public struct FoldRegion: Sendable, Hashable {
    public let startLine: Int
    public let endLine: Int

    public init(startLine: Int, endLine: Int) {
        self.startLine = startLine
        self.endLine = endLine
    }

    public func contains(line: Int) -> Bool { line >= startLine && line <= endLine }
}

/// Finds the foldable blocks of a text, for any language:
///
/// - brackets `{ } [ ] ( )` spanning lines, outside strings and comments (code, JSON, CSS,
///   and the CSS / JavaScript inside HTML);
/// - tags spanning lines (HTML, XML);
/// - Markdown sections (a heading up to the next heading of the same or a higher level) and
///   fenced code blocks;
/// - comments spanning lines;
/// - indentation, for everything else (Python, YAML, plain text…) and for code whose
///   brackets don't say more.
///
/// Where both a bracket (or tag) and the indentation start a block on the same line, the
/// bracket wins. A closing line (`}`, `</div>`) stays visible.
public enum Folding {
    /// Bigger texts are folded by indentation only (lexing them would take too long).
    public static let lexingLimit = 4 * 1024 * 1024

    public static func regions(in text: String, language: Language) -> [FoldRegion] {
        regions(in: text as NSString, language: language)
    }

    public static func regions(in text: NSString, language: Language, isCancelled: () -> Bool = { false }) -> [FoldRegion] {
        let lines = LineIndex(text)
        let lineCount = lines.lineCount
        guard lineCount > 1 else { return [] }
        var explicit: [Int: Int] = [:]   // start line → end line
        func add(_ start: Int, _ end: Int) {
            guard end > start else { return }
            explicit[start] = max(explicit[start] ?? 0, end)
        }

        if language.family == .markdown {
            markdownRegions(text, lines: lines, add: add)
        } else if language.family != .plain, language.family != .log, language.family != .csv,
                  text.length <= lexingLimit {
            lexedRegions(text, lines: lines, language: language, isCancelled: isCancelled, add: add)
        }
        if isCancelled() { return [] }

        var result = explicit
        if language.family != .markdown {
            for region in indentationRegions(text, lines: lines) where result[region.startLine] == nil {
                result[region.startLine] = region.endLine
            }
        }
        return result.map { FoldRegion(startLine: $0.key, endLine: $0.value) }.sorted { $0.startLine < $1.startLine }
    }

    // MARK: Brackets, tags, comments

    private static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input",
                                                    "link", "meta", "param", "source", "track", "wbr"]

    private static func lexedRegions(_ text: NSString, lines: LineIndex, language: Language,
                                     isCancelled: () -> Bool, add: (Int, Int) -> Void) {
        let lexer = Lexer(language: language)
        let isMarkup = language.family == .markup
        let isHTML = language.id == "html"
        var state = LexState.normal
        var brackets: [(char: unichar, line: Int)] = []
        var tags: [(name: String, line: Int)] = []
        var commentStart: Int?
        var pendingTag: (name: String, line: Int)?   // a start tag whose ">" hasn't come yet

        for line in 1...lines.lineCount {
            if line % 2_000 == 0, isCancelled() { return }
            let range = SyntaxStateCache.contentRange(ofLine: line - 1, text: text, lines: lines)
            let startState = state
            let (tokens, end) = lexer.tokenize(text, line: range, state: state)
            state = end

            // A comment that runs over lines: from where it starts to the line before it ends.
            let inCommentAtEnd: Bool = {
                if case .blockComment = end { return true }
                return end == .markupComment
            }()
            let inCommentAtStart: Bool = {
                if case .blockComment = startState { return true }
                if case .embedded(_, .blockComment) = startState { return true }
                return startState == .markupComment
            }()
            let embeddedComment: Bool = { if case .embedded(_, .blockComment) = end { return true }; return false }()
            if (inCommentAtEnd || embeddedComment), !inCommentAtStart { commentStart = line }
            if inCommentAtStart, !(inCommentAtEnd || embeddedComment), let start = commentStart {
                add(start, line - 1)
                commentStart = nil
            }

            // Characters inside strings or comments don't count as brackets.
            var skip: [NSRange] = []
            for token in tokens where token.kind == .string || token.kind == .comment {
                skip.append(NSRange(location: token.location, length: token.length))
            }

            if isMarkup {
                for token in tokens where token.kind == .tag {
                    let word = text.substring(with: NSRange(location: token.location, length: token.length))
                    if word == ">" {
                        if let tag = pendingTag { tags.append(tag) }
                        pendingTag = nil
                    } else if word == "/>" || word == "?>" {
                        pendingTag = nil
                    } else if word.hasPrefix("</") {
                        let name = normalized(String(word.dropFirst(2)), html: isHTML)
                        if let index = tags.lastIndex(where: { $0.name == name }) {
                            add(tags[index].line, line - 1)
                            tags.removeSubrange(index...)
                        }
                    } else if word.hasPrefix("<"), !word.hasPrefix("<!"), !word.hasPrefix("<?") {
                        let name = normalized(String(word.dropFirst()), html: isHTML)
                        pendingTag = isHTML && voidElements.contains(name) ? nil : (name, line)
                    }
                }
            }

            // Brackets: in code, and in the CSS / JavaScript of an HTML page.
            let bracketsCount: Bool = {
                if !isMarkup { return true }
                if case .embedded = startState { return true }
                if case .embedded = end { return true }
                return false
            }()
            guard bracketsCount, range.length > 0 else { continue }
            var chars = [unichar](repeating: 0, count: range.length)
            chars.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: range) }
            var skipIndex = 0
            for (offset, c) in chars.enumerated() {
                let location = range.location + offset
                while skipIndex < skip.count, NSMaxRange(skip[skipIndex]) <= location { skipIndex += 1 }
                if skipIndex < skip.count, skip[skipIndex].location <= location { continue }
                switch c {
                case 0x7B, 0x5B, 0x28:   // { [ (
                    brackets.append((c, line))
                case 0x7D, 0x5D, 0x29:   // } ] )
                    let opener: unichar = c == 0x7D ? 0x7B : (c == 0x5D ? 0x5B : 0x28)
                    if let index = brackets.lastIndex(where: { $0.char == opener }) {
                        add(brackets[index].line, line - 1)
                        brackets.removeSubrange(index...)
                    }
                default:
                    break
                }
            }
        }
    }

    private static func normalized(_ name: String, html: Bool) -> String {
        html ? name.lowercased() : name
    }

    // MARK: Markdown

    private static func markdownRegions(_ text: NSString, lines: LineIndex, add: (Int, Int) -> Void) {
        var headings: [(level: Int, line: Int)] = []
        var fenceStart: Int?
        var fence = ""
        var lastContentLine = 0
        func closeHeadings(atLevel level: Int, before line: Int) {
            while let last = headings.last, last.level >= level {
                add(last.line, min(lastContentLine, line - 1))
                headings.removeLast()
            }
        }
        for line in 1...lines.lineCount {
            let content = text.substring(with: SyntaxStateCache.contentRange(ofLine: line - 1, text: text, lines: lines))
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            if let start = fenceStart {
                if trimmed.hasPrefix(fence) {
                    add(start, line)   // the closing fence folds away too
                    fenceStart = nil
                }
                lastContentLine = line
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fenceStart = line
                fence = String(trimmed.prefix(3))
                lastContentLine = line
                continue
            }
            if content.hasPrefix("#") {
                let level = content.prefix { $0 == "#" }.count
                if level <= 6, content.count == level || content.dropFirst(level).first == " " {
                    closeHeadings(atLevel: level, before: line)
                    headings.append((level, line))
                }
            }
            if !trimmed.isEmpty { lastContentLine = line }
        }
        closeHeadings(atLevel: 1, before: lines.lineCount + 1)
    }

    // MARK: Indentation

    /// A line followed by more deeply indented lines folds them (blank lines inside count;
    /// trailing blank lines don't).
    static func indentationRegions(_ text: NSString, lines: LineIndex) -> [FoldRegion] {
        var result: [FoldRegion] = []
        var open: [(indent: Int, line: Int)] = []
        var lastNonBlank = 0
        for line in 1...lines.lineCount {
            guard let indent = indentation(ofLine: line, text: text, lines: lines) else { continue }   // blank
            while let top = open.last, indent <= top.indent {
                if lastNonBlank > top.line { result.append(FoldRegion(startLine: top.line, endLine: lastNonBlank)) }
                open.removeLast()
            }
            open.append((indent, line))
            lastNonBlank = line
        }
        while let top = open.popLast() {
            if lastNonBlank > top.line { result.append(FoldRegion(startLine: top.line, endLine: lastNonBlank)) }
        }
        return result
    }

    /// Columns of leading white space (a tab counts 4), or nil for a blank line.
    private static func indentation(ofLine line: Int, text: NSString, lines: LineIndex) -> Int? {
        let range = SyntaxStateCache.contentRange(ofLine: line - 1, text: text, lines: lines)
        var columns = 0
        var index = range.location
        while index < NSMaxRange(range) {
            switch text.character(at: index) {
            case 0x20: columns += 1
            case 0x09: columns += 4 - columns % 4
            default: return columns
            }
            index += 1
        }
        return nil
    }
}
