import Foundation

/// Splits one line of text into coloured tokens. Pure logic — fast, no dependencies,
/// fully unit-tested. State that spans lines (block comments, triple-quoted strings,
/// fenced code…) is passed in and returned, so only visible lines need lexing.
public struct Lexer: Sendable {
    public let language: Language

    public init(language: Language) {
        self.language = language
    }

    /// Tokenizes `range` of `text` (one line, without its line break).
    public func tokenize(_ text: NSString, line range: NSRange, state: LexState) -> (tokens: [Token], end: LexState) {
        var scanner = LineScanner(text: text, range: range)
        switch language.family {
        case .plain: return ([], .normal)
        case .code, .json: return codeLine(&scanner, state: state)
        case .yaml: return yamlLine(&scanner, state: state)
        case .ini: return iniLine(&scanner, state: state)
        case .markup: return markupLine(&scanner, state: state)
        case .css: return cssLine(&scanner, state: state)
        case .markdown: return markdownLine(&scanner, state: state)
        case .log: return logLine(&scanner)
        case .diff: return diffLine(&scanner)
        case .csv: return (csvLine(&scanner), .normal)
        }
    }

    // MARK: Code (C-like, Python, SQL, shell… and JSON)

    private func codeLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        var tokens: [Token] = []
        var state = state
        var i = 0
        let n = s.count

        while i < n {
            switch state {
            case .blockComment(let k):
                let close = language.blockComments[k].close
                if let end = s.find(close, from: i) {
                    tokens.append(s.token(i, end + close.utf16.count, .comment))
                    i = end + close.utf16.count
                    state = .normal
                } else {
                    tokens.append(s.token(i, n, .comment))
                    i = n
                }
                continue
            case .string(let k):
                let (end, closed) = scanString(&s, from: i, rule: language.strings[k])
                tokens.append(s.token(i, end, .string))
                i = end
                if closed { state = .normal }
                continue
            default:
                break
            }

            let c = s[i]
            if isSpace(c) { i += 1; continue }

            // Line comments (YAML-style "#" must not be inside a word: handled by order here).
            if let comment = language.lineComments.first(where: { s.matches($0, at: i) }),
               !(comment == "#" && language.variablePrefixes.contains("$") && i > 0 && s[i - 1] == 0x24) {
                tokens.append(s.token(i, n, .comment))
                break
            }
            if let k = language.blockComments.firstIndex(where: { s.matches($0.open, at: i) }) {
                let open = language.blockComments[k].open
                let close = language.blockComments[k].close
                let contentStart = i + open.utf16.count
                if let end = s.find(close, from: contentStart) {
                    tokens.append(s.token(i, end + close.utf16.count, .comment))
                    i = end + close.utf16.count
                } else {
                    tokens.append(s.token(i, n, .comment))
                    state = .blockComment(k)
                    i = n
                }
                continue
            }
            if let k = language.strings.firstIndex(where: { s.matches($0.delimiter, at: i) }) {
                let rule = language.strings[k]
                let (end, closed) = scanString(&s, from: i + rule.delimiter.utf16.count, rule: rule)
                var kind = TokenKind.string
                if language.family == .json, s.nextNonSpace(from: end) == 0x3A { kind = .property }   // "key":
                tokens.append(s.token(i, end, kind))
                i = end
                if !closed && rule.multiline { state = .string(k) }
                continue
            }
            if isDigit(c) || (c == 0x2E && i + 1 < n && isDigit(s[i + 1])) {
                let end = scanNumber(&s, from: i)
                tokens.append(s.token(i, end, .number))
                i = end
                continue
            }
            if let prefix = language.decoratorPrefix, c == prefix.utf16.first!, i + 1 < n, isIdentStart(s[i + 1]) {
                var end = i + 1
                while end < n, isIdentPart(s[end]) || s[end] == 0x2E { end += 1 }
                tokens.append(s.token(i, end, .attribute))
                i = end
                continue
            }
            if language.variablePrefixes.contains(where: { $0.utf16.first == c }), i + 1 < n,
               isIdentStart(s[i + 1]) || s[i + 1] == 0x7B || isDigit(s[i + 1]) {   // $name ${name} $1
                var end = i + 1
                if s[end] == 0x7B { while end < n, s[end] != 0x7D { end += 1 }; end = min(n, end + 1) }
                else { while end < n, isIdentPart(s[end]) { end += 1 } }
                tokens.append(s.token(i, end, .variable))
                i = end
                continue
            }
            if isIdentStart(c) || (c == 0x23 && i + 1 < n && isIdentStart(s[i + 1])) {   // also #include
                var end = i + 1
                while end < n, isIdentPart(s[end]) { end += 1 }
                if end < n, s[end] == 0x3F, language.id == "ruby" { end += 1 }          // defined?
                let word = s.string(i, end)
                if let kind = classify(word, next: s.nextNonSpace(from: end)) {
                    tokens.append(s.token(i, end, kind))
                }
                i = end
                continue
            }
            i += 1
        }
        return (tokens, state)
    }

    private func classify(_ word: String, next: unichar?) -> TokenKind? {
        let key = language.caseInsensitive ? word.lowercased() : word
        if language.keywords.contains(key) { return .keyword }
        if language.constants.contains(key) { return .constant }
        if language.types.contains(key) { return .type }
        if word.first == "#" { return nil }
        if next == 0x28 { return .function }                                   // name(
        if language.capitalizedAreTypes, let first = word.unicodeScalars.first,
           CharacterSet.uppercaseLetters.contains(first) { return .type }
        return nil
    }

    /// Scans a string body starting after its opening delimiter. Returns the end offset
    /// (after the closing delimiter, or line end) and whether it closed.
    private func scanString(_ s: inout LineScanner, from start: Int, rule: StringRule) -> (Int, Bool) {
        var i = start
        let n = s.count
        let delimiter = rule.delimiter == "[[" ? "]]" : rule.delimiter
        let length = delimiter.utf16.count
        while i < n {
            if rule.backslashEscapes && s[i] == 0x5C { i += 2; continue }
            if s.matches(delimiter, at: i) {
                if rule.doubledEscapes && s.matches(delimiter, at: i + length) { i += 2 * length; continue }
                return (i + length, true)
            }
            i += 1
        }
        return (n, false)
    }

    private func scanNumber(_ s: inout LineScanner, from start: Int) -> Int {
        var i = start
        let n = s.count
        if s[i] == 0x30, i + 1 < n, [0x78, 0x58, 0x62, 0x42, 0x6F, 0x4F].contains(s[i + 1]) {   // 0x 0b 0o
            i += 2
            while i < n, isHexDigit(s[i]) || s[i] == 0x5F { i += 1 }
            return i
        }
        while i < n {
            let c = s[i]
            if isDigit(c) || c == 0x2E || c == 0x5F { i += 1; continue }
            if (c == 0x65 || c == 0x45), i + 1 < n, isDigit(s[i + 1]) || s[i + 1] == 0x2D || s[i + 1] == 0x2B { i += 2; continue }
            break
        }
        while i < n, isIdentPart(s[i]) { i += 1 }   // suffixes: 10px, 1.5f, 42u, 3L
        return i
    }

    // MARK: YAML

    private func yamlLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        var tokens: [Token] = []
        let n = s.count
        var i = 0
        while i < n, isSpace(s[i]) { i += 1 }
        if s.matches("---", at: 0) || s.matches("...", at: 0) { return ([s.token(0, n, .meta)], .normal) }
        if i < n, s[i] == 0x2D, i + 1 == n || isSpace(s[i + 1]) {                 // "- " list item
            tokens.append(s.token(i, i + 1, .punctuation))
            i += 1
            while i < n, isSpace(s[i]) { i += 1 }
        }
        // key:
        var keyEnd = i
        if i < n, s[i] != 0x23, s[i] != 0x22, s[i] != 0x27 {
            while keyEnd < n, s[keyEnd] != 0x3A, s[keyEnd] != 0x23 { keyEnd += 1 }
            if keyEnd < n, s[keyEnd] == 0x3A, keyEnd + 1 == n || isSpace(s[keyEnd + 1]) {
                tokens.append(s.token(i, keyEnd, .property))
                i = keyEnd + 1
            }
        }
        while i < n {
            let c = s[i]
            if c == 0x23, i == 0 || isSpace(s[i - 1]) { tokens.append(s.token(i, n, .comment)); break }
            if c == 0x22 || c == 0x27 {
                let rule = language.strings.first { $0.delimiter.utf16.first == c }!
                let (end, _) = scanString(&s, from: i + 1, rule: rule)
                tokens.append(s.token(i, end, .string))
                i = end
                continue
            }
            if (c == 0x26 || c == 0x2A), i + 1 < n, isIdentStart(s[i + 1]) {            // &anchor *alias
                var end = i + 1
                while end < n, isIdentPart(s[end]) || s[end] == 0x2D { end += 1 }
                tokens.append(s.token(i, end, .attribute))
                i = end
                continue
            }
            if isDigit(c) || (c == 0x2D && i + 1 < n && isDigit(s[i + 1])) {
                let start = i
                let end = scanNumber(&s, from: c == 0x2D ? i + 1 : i)
                if end == n || isSpace(s[end]) || s[end] == 0x2C || s[end] == 0x5D || s[end] == 0x7D {
                    tokens.append(s.token(start, end, .number))
                }
                i = end
                continue
            }
            if isIdentStart(c) || c == 0x7E {
                var end = i + 1
                while end < n, isIdentPart(s[end]) { end += 1 }
                if language.constants.contains(s.string(i, end).lowercased()) && (end == n || isSpace(s[end]) || s[end] == 0x2C) {
                    tokens.append(s.token(i, end, .constant))
                }
                i = end
                continue
            }
            i += 1
        }
        return (tokens, .normal)
    }

    // MARK: INI / TOML / properties

    private func iniLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        if case .string = state {
            // Inside a TOML multi-line string.
            return codeLine(&s, state: state)
        }
        let n = s.count
        var i = 0
        while i < n, isSpace(s[i]) { i += 1 }
        guard i < n else { return ([], .normal) }
        if s[i] == 0x3B || s[i] == 0x23 { return ([s.token(i, n, .comment)], .normal) }
        if s[i] == 0x5B {                                                            // [section]
            let end = s.find("]", from: i).map { $0 + 1 } ?? n
            return ([s.token(i, end, .type)], .normal)
        }
        var tokens: [Token] = []
        var keyEnd = i
        while keyEnd < n, s[keyEnd] != 0x3D, s[keyEnd] != 0x3A { keyEnd += 1 }
        if keyEnd < n {
            var trimmed = keyEnd
            while trimmed > i, isSpace(s[trimmed - 1]) { trimmed -= 1 }
            tokens.append(s.token(i, trimmed, .property))
            var rest = LineScanner(text: s.text, range: NSRange(location: s.base + keyEnd + 1, length: n - keyEnd - 1))
            let (valueTokens, end) = codeLine(&rest, state: .normal)
            tokens += valueTokens
            return (tokens, end)
        }
        return (tokens, .normal)
    }

    // MARK: HTML / XML

    private func markupLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        var tokens: [Token] = []
        var state = state
        var i = 0
        let n = s.count
        var lastAttribute = ""
        while i < n {
            if case .embedded(let embedded, let inner) = state {
                // CSS / JavaScript up to its closing tag, coloured by its own lexer.
                let close = closingTag(embedded.tagName, in: s, from: i)
                let stop = close ?? n
                if stop > i {
                    let (innerTokens, innerEnd) = Lexer(language: embedded.language)
                        .tokenize(s.text, line: NSRange(location: s.base + i, length: stop - i), state: inner)
                    tokens += innerTokens
                    state = close == nil ? .embedded(embedded, innerEnd) : .normal
                } else {
                    state = .normal
                }
                i = stop
                continue
            }
            if state == .markupComment {
                if let end = s.find("-->", from: i) {
                    tokens.append(s.token(i, end + 3, .comment))
                    i = end + 3
                    state = .normal
                } else {
                    tokens.append(s.token(i, n, .comment))
                    i = n
                }
                continue
            }
            var opening: EmbeddedLanguage?
            if case .markupTagOpening(let embedded) = state { opening = embedded }
            if state == .markupTag || opening != nil {
                let c = s[i]
                if c == 0x3E || (c == 0x2F && i + 1 < n && s[i + 1] == 0x3E) || (c == 0x3F && i + 1 < n && s[i + 1] == 0x3E) {
                    let length = c == 0x3E ? 1 : 2
                    tokens.append(s.token(i, i + length, .tag))
                    i += length
                    // `<style>` / `<script>` (not `<script … />`): their content comes next.
                    if let opening, length == 1 { state = .embedded(opening, .normal) } else { state = .normal }
                    continue
                }
                if c == 0x22 || c == 0x27 {
                    let close = s.find(String(UnicodeScalar(c)!), from: i + 1)
                    let end = close.map { $0 + 1 } ?? n
                    if let close, close > i + 1, language.id == "html", lastAttribute == "style" {
                        // style="width: 10px; color: red": CSS between the quotes.
                        tokens.append(s.token(i, i + 1, .string))
                        tokens += Lexer(language: EmbeddedLanguage.css.language)
                            .tokenize(s.text, line: NSRange(location: s.base + i + 1, length: close - i - 1), state: .normal).tokens
                        tokens.append(s.token(close, close + 1, .string))
                    } else {
                        tokens.append(s.token(i, end, .string))
                    }
                    lastAttribute = ""
                    i = end
                    continue
                }
                if isIdentStart(c) {
                    var end = i + 1
                    while end < n, isIdentPart(s[end]) || s[end] == 0x2D || s[end] == 0x3A || s[end] == 0x2E { end += 1 }
                    tokens.append(s.token(i, end, .attribute))
                    lastAttribute = s.string(i, end).lowercased()
                    i = end
                    continue
                }
                i += 1
                continue
            }
            // normal text
            if s.matches("<!--", at: i) {
                state = .markupComment
                continue
            }
            if s[i] == 0x3C, i + 1 < n, isIdentStart(s[i + 1]) || s[i + 1] == 0x2F || s[i + 1] == 0x21 || s[i + 1] == 0x3F {
                var end = i + 1
                if s[end] == 0x2F || s[end] == 0x21 || s[end] == 0x3F { end += 1 }
                let nameStart = i + 1
                while end < n, isIdentPart(s[end]) || s[end] == 0x2D || s[end] == 0x3A || s[end] == 0x2E { end += 1 }
                tokens.append(s.token(i, end, .tag))
                state = .markupTag
                if language.id == "html", end > nameStart, s[nameStart] != 0x2F {
                    switch s.string(nameStart, end).lowercased() {
                    case "style": state = .markupTagOpening(.css)
                    case "script": state = .markupTagOpening(.javaScript)
                    default: break
                    }
                }
                i = end
                continue
            }
            if s[i] == 0x26, let semi = s.find(";", from: i), semi - i < 12 {                 // &amp;
                tokens.append(s.token(i, semi + 1, .constant))
                i = semi + 1
                continue
            }
            i += 1
        }
        return (tokens, state)
    }

    /// Where `</name` starts (any letter case), from `from` on this line.
    private func closingTag(_ name: String, in s: LineScanner, from: Int) -> Int? {
        let units = Array(name.utf16)
        var i = from
        while i + 1 + units.count < s.count {
            if s[i] == 0x3C, s[i + 1] == 0x2F {
                var matched = true
                for (offset, unit) in units.enumerated() {
                    var c = s[i + 2 + offset]
                    if c >= 0x41, c <= 0x5A { c += 0x20 }
                    if c != unit { matched = false; break }
                }
                if matched {
                    let after = i + 2 + units.count
                    if after >= s.count || !isIdentPart(s[after]) { return i }
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: CSS

    private func cssLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        var (tokens, end) = codeLine(&s, state: state)
        // Properties: "name:" followed by a value. At the start of a line only when the line
        // isn't a selector ("a:hover {"); right after "{" or ";" always ("p { color: red; }").
        let n = s.count
        let line = s.string(0, n)
        let lineIsDeclaration = line.contains(";") || !line.contains("{")
        func inCommentOrString(_ at: Int) -> Bool {
            let location = s.base + at
            return tokens.contains { ($0.kind == .comment || $0.kind == .string)
                                     && $0.location <= location && location < $0.location + $0.length }
        }
        var i = 0
        var afterBrace = false   // the previous non-space character was "{" or ";"
        var atLineStart = true
        while i < n {
            let c = s[i]
            if isSpace(c) { i += 1; continue }
            if (isIdentStart(c) || c == 0x2D), atLineStart ? lineIsDeclaration : afterBrace {
                var keyEnd = i
                while keyEnd < n, isIdentPart(s[keyEnd]) || s[keyEnd] == 0x2D { keyEnd += 1 }
                var colon = keyEnd
                while colon < n, isSpace(s[colon]) { colon += 1 }
                if keyEnd > i, colon < n, s[colon] == 0x3A, !(colon + 1 < n && s[colon + 1] == 0x3A), !inCommentOrString(i) {
                    tokens.removeAll { $0.location >= s.base + i && $0.location < s.base + keyEnd }
                    tokens.append(s.token(i, keyEnd, .property))
                }
                i = max(keyEnd, i + 1)
                afterBrace = false
                atLineStart = false
                continue
            }
            afterBrace = (c == 0x7B || c == 0x3B) && !inCommentOrString(i)
            atLineStart = false
            i += 1
        }
        // Hex colours.
        var j = 0
        while j < n {
            if s[j] == 0x23, j + 1 < n, isHexDigit(s[j + 1]), j > 0, isSpace(s[j - 1]) || s[j - 1] == 0x3A || s[j - 1] == 0x2C {
                var e = j + 1
                while e < n, isHexDigit(s[e]) { e += 1 }
                if [4, 5, 7, 9].contains(e - j) {
                    tokens.removeAll { $0.location >= s.base + j && $0.location < s.base + e }
                    tokens.append(s.token(j, e, .number))
                }
                j = e
                continue
            }
            j += 1
        }
        tokens.sort { $0.location < $1.location }
        return (tokens, end)
    }

    // MARK: Markdown

    private func markdownLine(_ s: inout LineScanner, state: LexState) -> ([Token], LexState) {
        let n = s.count
        var i = 0
        while i < n, i < 4, s[i] == 0x20 { i += 1 }
        let fence = s.matches("```", at: i) || s.matches("~~~", at: i)
        if state == .markdownFence {
            return fence ? ([s.token(0, n, .meta)], .normal) : (n > 0 ? [s.token(0, n, .code)] : [], .markdownFence)
        }
        if fence { return ([s.token(0, n, .meta)], .markdownFence) }
        if i < n, s[i] == 0x23 {                                                        // # Heading
            var level = i
            while level < n, s[level] == 0x23 { level += 1 }
            if level - i <= 6, level == n || isSpace(s[level]) { return ([s.token(0, n, .heading)], .normal) }
        }
        if i < n, s[i] == 0x3E { return ([s.token(0, n, .comment)], .normal) }          // > quote
        if s.matches("---", at: 0) || s.matches("***", at: 0) || s.matches("___", at: 0) {
            let line = s.string(0, n).trimmingCharacters(in: .whitespaces)
            if Set(line).count == 1 { return ([s.token(0, n, .meta)], .normal) }
        }

        var tokens: [Token] = []
        // List marker.
        var j = i
        if j < n, [0x2D, 0x2A, 0x2B].contains(s[j]), j + 1 < n, s[j + 1] == 0x20 {
            tokens.append(s.token(j, j + 1, .punctuation))
            j += 2
        } else {
            var k = j
            while k < n, isDigit(s[k]) { k += 1 }
            if k > j, k < n, s[k] == 0x2E || s[k] == 0x29, k + 1 < n, s[k + 1] == 0x20 {
                tokens.append(s.token(j, k + 1, .punctuation))
                j = k + 2
            }
        }
        // Inline: `code`, **strong**, *em* / _em_, [link](url), <http://…>
        while j < n {
            let c = s[j]
            if c == 0x60, let end = s.find("`", from: j + 1) {
                tokens.append(s.token(j, end + 1, .code)); j = end + 1; continue
            }
            if (c == 0x2A || c == 0x5F), j + 1 < n, s[j + 1] == c {
                let marker = String(repeating: String(UnicodeScalar(c)!), count: 2)
                if let end = s.find(marker, from: j + 2), end > j + 2 {
                    tokens.append(s.token(j, end + 2, .strong)); j = end + 2; continue
                }
            }
            if (c == 0x2A || c == 0x5F), j + 1 < n, !isSpace(s[j + 1]), c == 0x2A || j == 0 || !isIdentPart(s[j - 1]) {
                if let end = s.find(String(UnicodeScalar(c)!), from: j + 1), end > j + 1, !isSpace(s[end - 1]) {
                    tokens.append(s.token(j, end + 1, .emphasis)); j = end + 1; continue
                }
            }
            if c == 0x5B, let close = s.find("]", from: j + 1), close + 1 < n, s[close + 1] == 0x28,
               let paren = s.find(")", from: close + 2) {
                tokens.append(s.token(j, paren + 1, .link)); j = paren + 1; continue
            }
            if c == 0x3C, s.matches("<http", at: j), let end = s.find(">", from: j) {
                tokens.append(s.token(j, end + 1, .link)); j = end + 1; continue
            }
            j += 1
        }
        return (tokens, .normal)
    }

    // MARK: Logs

    private static let errorWords: Set<String> = ["ERROR", "ERR", "FATAL", "CRITICAL", "CRIT", "SEVERE", "FAIL", "FAILED", "FAILURE", "PANIC", "EXCEPTION", "EMERG", "ALERT"]
    private static let warningWords: Set<String> = ["WARN", "WARNING"]
    private static let infoWords: Set<String> = ["INFO", "NOTICE"]
    private static let debugWords: Set<String> = ["DEBUG", "TRACE", "VERBOSE", "FINE"]

    /// Colours for CSV columns, in turn ("rainbow CSV").
    static let columnKinds: [TokenKind] = [.keyword, .string, .number, .type, .function, .property, .constant, .attribute]

    /// One token per field, coloured by its column. Quoted fields may hold the delimiter.
    private func csvLine(_ s: inout LineScanner) -> [Token] {
        let n = s.count
        guard n > 0 else { return [] }
        var counts: [UInt16: Int] = [0x2C: 0, 0x09: 0, 0x3B: 0, 0x7C: 0]
        var quoted = false
        for i in 0..<n {
            if s[i] == 0x22 { quoted.toggle() } else if !quoted, counts[s[i]] != nil { counts[s[i], default: 0] += 1 }
        }
        let delimiter: UInt16 = counts[0x09]! > 0 ? 0x09 : [0x3B, 0x7C, 0x2C].max { counts[$0]! < counts[$1]! || (counts[$0]! == counts[$1]! && $1 == 0x2C) }!
        var tokens: [Token] = []
        var column = 0, start = 0
        quoted = false
        var i = 0
        while i <= n {
            if i < n, s[i] == 0x22 { quoted.toggle() }
            if i == n || (!quoted && s[i] == delimiter) {
                if i > start { tokens.append(s.token(start, i, Self.columnKinds[column % Self.columnKinds.count])) }
                if i < n { tokens.append(s.token(i, i + 1, .punctuation)) }
                column += 1
                start = i + 1
            }
            i += 1
        }
        return tokens
    }

    private func logLine(_ s: inout LineScanner) -> ([Token], LexState) {
        var tokens: [Token] = []
        let n = s.count
        var i = 0
        while i < n {
            let c = s[i]
            if isDigit(c) {
                // Timestamps / dates / times / IPs: digits with - : . , T / separators.
                var end = i
                var separators = 0
                while end < n, isDigit(s[end]) || [0x2D, 0x3A, 0x2E, 0x2C, 0x2F, 0x54, 0x5A].contains(s[end])
                    || (s[end] == 0x20 && end + 1 < n && isDigit(s[end + 1]) && separators >= 2) {
                    if !isDigit(s[end]) { separators += 1 }
                    end += 1
                }
                let text = s.string(i, end)
                let isIP = text.split(separator: ".").count == 4 && !text.contains(":") && !text.contains("-")
                tokens.append(s.token(i, end, separators >= 2 && !isIP ? .comment : .number))
                i = end
                continue
            }
            if c == 0x22 {
                let end = s.find("\"", from: i + 1).map { $0 + 1 } ?? n
                tokens.append(s.token(i, end, .string))
                i = end
                continue
            }
            if isIdentStart(c) {
                var end = i + 1
                while end < n, isIdentPart(s[end]) { end += 1 }
                let word = s.string(i, end).uppercased()
                if Self.errorWords.contains(word) { tokens.append(s.token(i, end, .error)) }
                else if Self.warningWords.contains(word) { tokens.append(s.token(i, end, .warning)) }
                else if Self.infoWords.contains(word) { tokens.append(s.token(i, end, .info)) }
                else if Self.debugWords.contains(word) { tokens.append(s.token(i, end, .debug)) }
                i = end
                continue
            }
            i += 1
        }
        return (tokens, .normal)
    }

    // MARK: Diff

    private func diffLine(_ s: inout LineScanner) -> ([Token], LexState) {
        let n = s.count
        guard n > 0 else { return ([], .normal) }
        if s.matches("+++", at: 0) || s.matches("---", at: 0) || s.matches("diff ", at: 0) || s.matches("index ", at: 0) {
            return ([s.token(0, n, .meta)], .normal)
        }
        if s.matches("@@", at: 0) { return ([s.token(0, n, .heading)], .normal) }
        if s[0] == 0x2B { return ([s.token(0, n, .added)], .normal) }
        if s[0] == 0x2D { return ([s.token(0, n, .removed)], .normal) }
        return ([], .normal)
    }
}

// MARK: - Character helpers

@inline(__always) func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A || c == 0xA0 }
@inline(__always) func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }
@inline(__always) func isHexDigit(_ c: unichar) -> Bool { isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }
@inline(__always) func isIdentStart(_ c: unichar) -> Bool {
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c > 0x7F
}
@inline(__always) func isIdentPart(_ c: unichar) -> Bool { isIdentStart(c) || isDigit(c) }

/// One line's characters, read once into a buffer.
struct LineScanner {
    let text: NSString
    let base: Int
    let count: Int
    private let chars: [unichar]

    init(text: NSString, range: NSRange) {
        self.text = text
        base = range.location
        count = range.length
        var buffer = [unichar](repeating: 0, count: range.length)
        if range.length > 0 {
            buffer.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: range) }
        }
        chars = buffer
    }

    subscript(i: Int) -> unichar { chars[i] }

    func matches(_ string: String, at i: Int) -> Bool {
        var j = i
        for unit in string.utf16 {
            guard j < count, chars[j] == unit else { return false }
            j += 1
        }
        return !string.isEmpty
    }

    func find(_ string: String, from i: Int) -> Int? {
        guard let first = string.utf16.first else { return nil }
        var j = max(0, i)
        while j < count {
            if chars[j] == first, matches(string, at: j) { return j }
            j += 1
        }
        return nil
    }

    func nextNonSpace(from i: Int) -> unichar? {
        var j = i
        while j < count, isSpace(chars[j]) { j += 1 }
        return j < count ? chars[j] : nil
    }

    func string(_ start: Int, _ end: Int) -> String {
        String(utf16CodeUnits: Array(chars[start..<end]), count: end - start)
    }

    func token(_ start: Int, _ end: Int, _ kind: TokenKind) -> Token {
        Token(base + start, end - start, kind)
    }
}

/// Remembers the lexer state at the start of each line, so colouring a screenful in the
/// middle of a big file only needs the lines above it lexed once.
public struct SyntaxStateCache: Sendable {
    /// states[i] = state at the start of 0-based line i. Valid for i < states.count.
    private var states: [LexState] = [.normal]

    public init() {}

    /// Lines after `line` (0-based) may have changed state.
    public mutating func invalidate(afterLine line: Int) {
        if states.count > line + 1 { states.removeSubrange((line + 1)...) }
    }

    public mutating func reset() { states = [.normal] }

    /// State at the start of 0-based `line`, lexing earlier lines as needed. Lines longer
    /// than `maxLineLength` aren't lexed (they aren't coloured either): the next line starts
    /// fresh, as the highlighter does, so a multi-megabyte minified line costs nothing.
    public mutating func state(atLine line: Int, lexer: Lexer, text: NSString, lines: LineIndex,
                               maxLineLength: Int = .max) -> LexState {
        while states.count <= line {
            let current = states.count - 1
            let range = Self.contentRange(ofLine: current, text: text, lines: lines)
            if range.length > maxLineLength {
                states.append(.normal)
                continue
            }
            let (_, end) = lexer.tokenize(text, line: range, state: states[current])
            states.append(end)
        }
        return states[line]
    }

    /// How many lines' start states are known (lines 0 ..< knownLines).
    public var knownLines: Int { states.count }

    /// Lexes at most `maxLines` more lines toward `line`, for catching up a little at a time
    /// (jumping to the end of a big file shouldn't lex a million lines while you wait).
    /// Returns true once the state of `line` is known.
    public mutating func advance(toward line: Int, maxLines: Int, lexer: Lexer, text: NSString, lines: LineIndex,
                                 maxLineLength: Int = .max) -> Bool {
        let target = min(line, states.count - 1 + maxLines)
        _ = state(atLine: target, lexer: lexer, text: text, lines: lines, maxLineLength: maxLineLength)
        return states.count > line
    }

    /// The range of a 0-based line without its line break.
    public static func contentRange(ofLine line: Int, text: NSString, lines: LineIndex) -> NSRange {
        let start = lines.startOffset(ofLine: line + 1)
        var end = line + 1 < lines.lineCount ? lines.startOffset(ofLine: line + 2) : text.length
        while end > start, end - 1 < text.length, [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: max(0, end - start))
    }
}
