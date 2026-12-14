import Foundation

/// JSON kept exactly as written: key order, duplicate keys, the text of every number and
/// every string (escapes included). Used to re-indent without changing the content.
/// (`JSONSerialization` reorders keys, rewrites numbers — `19.90` → `19.899999999999999` —
/// and drops duplicate keys.)
enum JSONText {
    indirect enum Value: Equatable, Sendable {
        /// Members in order; `key` is the key's text as written, quotes included.
        case object([Member])
        case array([Value])
        /// A string (with its quotes), number, `true`, `false` or `null`, as written.
        case scalar(String)
    }

    struct Member: Equatable, Sendable {
        var key: String
        var value: Value
    }

    struct ParseError: Error {
        /// Byte offset of the problem.
        var offset: Int
        /// Nested deeper than `maxDepth` (valid JSON, but too deep to handle safely).
        var tooDeep = false
    }

    /// The pretty-printed text would be larger than the budget (deep nesting multiplies the
    /// indentation: 20 KB of brackets can become hundreds of megabytes).
    struct OutputTooLarge: Error {}

    /// Deeper than this is refused: each level is a few stack frames, and real data rarely
    /// goes past a few dozen. 256 fits even a 512 KB secondary thread in a debug build
    /// (about 1 KB a level there; 500 levels overflowed it).
    static let maxDepth = 256

    // MARK: Reading

    static func parse(_ text: String) throws -> Value {
        var reader = Reader(bytes: Array(text.utf8))
        reader.skipSpace()
        let value = try reader.value(depth: 0)
        reader.skipSpace()
        guard reader.atEnd else { throw ParseError(offset: reader.index) }
        return value
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        var atEnd: Bool { index >= bytes.count }

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func value(depth: Int) throws -> Value {
            guard depth < JSONText.maxDepth else { throw ParseError(offset: index, tooDeep: true) }
            guard index < bytes.count else { throw ParseError(offset: index) }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .scalar(try string())
            case UInt8(ascii: "t"): return .scalar(try literal("true"))
            case UInt8(ascii: "f"): return .scalar(try literal("false"))
            case UInt8(ascii: "n"): return .scalar(try literal("null"))
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .scalar(try number())
            default: throw ParseError(offset: index)
            }
        }

        mutating func object(depth: Int) throws -> Value {
            index += 1                                   // {
            var members: [Member] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object([]) }
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw ParseError(offset: index) }
                let key = try string()
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw ParseError(offset: index) }
                index += 1
                skipSpace()
                members.append(Member(key: key, value: try value(depth: depth + 1)))
                skipSpace()
                guard index < bytes.count else { throw ParseError(offset: index) }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
                throw ParseError(offset: index)
            }
        }

        mutating func array(depth: Int) throws -> Value {
            index += 1                                   // [
            var items: [Value] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array([]) }
            while true {
                skipSpace()
                items.append(try value(depth: depth + 1))
                skipSpace()
                guard index < bytes.count else { throw ParseError(offset: index) }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                throw ParseError(offset: index)
            }
        }

        /// A string literal, quotes and escapes kept as written (escapes checked: \" \\ \/
        /// \b \f \n \r \t and \uXXXX).
        mutating func string() throws -> String {
            let start = index
            index += 1                                   // opening quote
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: "\\") {
                    guard index + 1 < bytes.count else { throw ParseError(offset: index) }
                    let escaped = bytes[index + 1]
                    if escaped == UInt8(ascii: "u") {
                        guard index + 6 <= bytes.count,
                              bytes[(index + 2)..<(index + 6)].allSatisfy({ Self.isHexDigit($0) }) else {
                            throw ParseError(offset: index)
                        }
                        index += 6
                    } else {
                        guard "\"\\/bfnrt".utf8.contains(escaped) else { throw ParseError(offset: index) }
                        index += 2
                    }
                    continue
                }
                if byte == UInt8(ascii: "\"") {
                    index += 1
                    return String(decoding: bytes[start..<index], as: UTF8.self)
                }
                if byte < 0x20 { throw ParseError(offset: index) }
                index += 1
            }
            throw ParseError(offset: start)
        }

        /// A number exactly as JSON allows it: -?(0|[1-9]digits)(.digits)?([eE][+-]?digits)?
        /// Any size (1e400 is valid JSON); its text is kept as written.
        mutating func number() throws -> String {
            let start = index
            func digits() -> Int {
                let from = index
                while index < bytes.count, Self.isDigit(bytes[index]) { index += 1 }
                return index - from
            }
            if bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard index < bytes.count, Self.isDigit(bytes[index]) else { throw ParseError(offset: index) }
            if bytes[index] == UInt8(ascii: "0") { index += 1 } else { _ = digits() }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                guard digits() > 0 else { throw ParseError(offset: index) }
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                index += 1
                if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
                guard digits() > 0 else { throw ParseError(offset: index) }
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
        static func isHexDigit(_ byte: UInt8) -> Bool {
            isDigit(byte) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
        }

        mutating func literal(_ word: String) throws -> String {
            let word = Array(word.utf8)
            guard index + word.count <= bytes.count, Array(bytes[index..<index + word.count]) == word else {
                throw ParseError(offset: index)
            }
            index += word.count
            return String(decoding: word, as: UTF8.self)
        }
    }

    // MARK: Writing

    /// Two-space indented ("key": value), or minified. `sortKeys` orders each object's
    /// members by key (stable, so duplicate keys keep their order).
    /// Throws `OutputTooLarge` once the text passes `limit` UTF-8 bytes.
    static func write(_ value: Value, pretty: Bool, sortKeys: Bool, limit: Int = .max) throws -> String {
        var out = ""
        try write(value, pretty: pretty, sortKeys: sortKeys, depth: 0, limit: limit, into: &out)
        return out
    }

    private static func write(_ value: Value, pretty: Bool, sortKeys: Bool, depth: Int, limit: Int,
                              into out: inout String) throws {
        func newline(_ level: Int) throws {
            guard pretty else { return }
            out += "\n" + String(repeating: "  ", count: level)
            if out.utf8.count > limit { throw OutputTooLarge() }
        }
        switch value {
        case .scalar(let text):
            out += text
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                try newline(depth + 1)
                try write(item, pretty: pretty, sortKeys: sortKeys, depth: depth + 1, limit: limit, into: &out)
            }
            try newline(depth)
            out += "]"
        case .object(let members):
            guard !members.isEmpty else { out += "{}"; return }
            let ordered = sortKeys
                ? members.enumerated().sorted { a, b in
                    a.element.key != b.element.key ? a.element.key < b.element.key : a.offset < b.offset
                  }.map(\.element)
                : members
            out += "{"
            for (index, member) in ordered.enumerated() {
                if index > 0 { out += "," }
                try newline(depth + 1)
                out += member.key + (pretty ? ": " : ":")
                try write(member.value, pretty: pretty, sortKeys: sortKeys, depth: depth + 1, limit: limit, into: &out)
            }
            try newline(depth)
            out += "}"
        }
    }
}
