import Foundation

/// Re-indents or minifies XML without changing its content: tags, attributes, quotes,
/// entities, comments and CDATA stay exactly as written; only the white space between tags
/// changes. Elements with text mixed in among their children, and those marked
/// `xml:space="preserve"`, are kept exactly as they are.
///
/// A fragment (several top-level elements, e.g. a selection) is fine; a document that
/// isn't well-formed (an unclosed or mismatched tag) is refused with the line it's on.
enum XMLText {
    static let maxDepth = 1_000

    struct ParseError: Error, Equatable {
        let message: String
        /// UTF-8 offset of the problem.
        let offset: Int
    }

    indirect enum Node: Equatable {
        case element(start: String, children: [Node], end: String, preserve: Bool)
        /// `<a/>`, a comment, a processing instruction, a DOCTYPE.
        case markup(String)
        case cdata(String)
        case text(String)
    }

    // MARK: Reading

    static func parse(_ text: String) throws -> [Node] {
        let bytes = Array(text.utf8)
        let count = bytes.count
        func string(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from..<to], as: UTF8.self) }
        func hasPrefix(_ prefix: String, at index: Int) -> Bool {
            let p = Array(prefix.utf8)
            return index + p.count <= count && Array(bytes[index..<index + p.count]) == p
        }
        /// Index just past `terminator`, searching from `from`.
        func end(of terminator: String, from: Int) -> Int? {
            let t = Array(terminator.utf8)
            var index = from
            while index + t.count <= count {
                if bytes[index] == t[0], Array(bytes[index..<index + t.count]) == t { return index + t.count }
                index += 1
            }
            return nil
        }

        struct Open { let start: String; let name: String; let offset: Int; let preserve: Bool; var children: [Node] }
        var stack: [Open] = []
        var top: [Node] = []
        func append(_ node: Node) {
            if stack.isEmpty { top.append(node) } else { stack[stack.count - 1].children.append(node) }
        }

        var index = 0
        while index < count {
            guard bytes[index] == UInt8(ascii: "<") else {
                var next = index
                while next < count, bytes[next] != UInt8(ascii: "<") { next += 1 }
                append(.text(string(index, next)))
                index = next
                continue
            }
            if hasPrefix("<!--", at: index) {
                guard let stop = end(of: "-->", from: index + 4) else {
                    throw ParseError(message: "a comment is never closed", offset: index)
                }
                append(.markup(string(index, stop)))
                index = stop
            } else if hasPrefix("<![CDATA[", at: index) {
                guard let stop = end(of: "]]>", from: index + 9) else {
                    throw ParseError(message: "a CDATA section is never closed", offset: index)
                }
                append(.cdata(string(index, stop)))
                index = stop
            } else if hasPrefix("<?", at: index) {
                guard let stop = end(of: "?>", from: index + 2) else {
                    throw ParseError(message: "a <? … ?> instruction is never closed", offset: index)
                }
                append(.markup(string(index, stop)))
                index = stop
            } else if hasPrefix("<!", at: index) {
                // <!DOCTYPE …>, possibly with an internal subset in [ … ].
                var next = index + 2, brackets = 0, quote: UInt8 = 0
                while next < count {
                    let byte = bytes[next]
                    if quote != 0 { if byte == quote { quote = 0 } }
                    else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") { quote = byte }
                    else if byte == UInt8(ascii: "[") { brackets += 1 }
                    else if byte == UInt8(ascii: "]") { brackets -= 1 }
                    else if byte == UInt8(ascii: ">"), brackets <= 0 { break }
                    next += 1
                }
                guard next < count else { throw ParseError(message: "a <! … > declaration is never closed", offset: index) }
                append(.markup(string(index, next + 1)))
                index = next + 1
            } else {
                // A start, end or empty tag: up to the ">" that isn't inside quotes.
                var next = index + 1, quote: UInt8 = 0
                while next < count {
                    let byte = bytes[next]
                    if quote != 0 { if byte == quote { quote = 0 } }
                    else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") { quote = byte }
                    else if byte == UInt8(ascii: ">") { break }
                    else if byte == UInt8(ascii: "<") { next = count; break }   // "<a <b>": never closed
                    next += 1
                }
                guard next < count else { throw ParseError(message: "a tag is never closed", offset: index) }
                let raw = string(index, next + 1)
                let isEnd = bytes[index + 1] == UInt8(ascii: "/")
                var nameEnd = index + (isEnd ? 2 : 1)
                let nameStart = nameEnd
                while nameEnd < next, !isNameEnd(bytes[nameEnd]) { nameEnd += 1 }
                let name = string(nameStart, nameEnd)
                guard !name.isEmpty else { throw ParseError(message: "a tag has no name", offset: index) }
                if isEnd {
                    guard let open = stack.popLast() else {
                        throw ParseError(message: "</\(name)> has no opening tag", offset: index)
                    }
                    guard open.name == name else {
                        throw ParseError(message: "</\(name)> doesn't match <\(open.name)>", offset: index)
                    }
                    append(.element(start: open.start, children: open.children, end: raw, preserve: open.preserve))
                } else if bytes[next - 1] == UInt8(ascii: "/") {
                    append(.markup(raw))
                } else {
                    guard stack.count < maxDepth else {
                        throw ParseError(message: "it's nested more than \(maxDepth) levels deep", offset: index)
                    }
                    let preserve = raw.contains("xml:space=\"preserve\"") || raw.contains("xml:space='preserve'")
                    stack.append(Open(start: raw, name: name, offset: index, preserve: preserve, children: []))
                }
                index = next + 1
            }
        }
        if let open = stack.last {
            throw ParseError(message: "<\(open.name)> is never closed", offset: open.offset)
        }
        return top
    }

    private static func isNameEnd(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\n")
            || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "/") || byte == UInt8(ascii: ">")
    }

    // MARK: Writing

    /// Two-space indented, one tag per line; or minified (no white space between tags).
    static func write(_ nodes: [Node], pretty: Bool) -> String {
        var out = ""
        func line(_ text: String, _ depth: Int) {
            guard pretty else { out += text; return }
            if !out.isEmpty { out += "\n" }
            out += String(repeating: "  ", count: depth) + text
        }
        func emit(_ nodes: [Node], depth: Int) {
            for node in nodes {
                switch node {
                case .text(let text):
                    // Only white space between tags reaches here (text mixed in with tags is
                    // kept with its element), plus stray text at the top of a fragment.
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { line(trimmed, depth) }
                case .markup(let text), .cdata(let text):
                    line(text, depth)
                case .element(let start, let children, let end, let preserve):
                    if preserve || keepsInline(children) {
                        line(start + children.map(raw).joined() + end, depth)
                    } else {
                        line(start, depth)
                        emit(children, depth: depth + 1)
                        line(end, depth)
                    }
                }
            }
        }
        emit(nodes, depth: 0)
        return out
    }

    /// Text that matters (not just white space) among the children, or no child tags at all
    /// (`<name>Ada</name>`, `<p>Hi <b>you</b></p>`): the element stays exactly as written.
    private static func keepsInline(_ children: [Node]) -> Bool {
        var hasTags = false
        for child in children {
            switch child {
            case .text(let text):
                if !text.allSatisfy(\.isWhitespace) { return true }
            case .cdata:
                break
            case .markup, .element:
                hasTags = true
            }
        }
        return !hasTags
    }

    private static func raw(_ node: Node) -> String {
        switch node {
        case .text(let text), .markup(let text), .cdata(let text): text
        case .element(let start, let children, let end, _): start + children.map(raw).joined() + end
        }
    }
}
