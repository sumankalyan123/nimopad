import Foundation

/// A CSV / TSV file read into rows (RFC 4180: quoted fields may hold the delimiter, line
/// breaks and doubled quotes).
public struct CSVTable: Sendable, Equatable {
    public var rows: [[String]]
    public var delimiter: Character
    /// Rows past `maxRows` weren't read.
    public var isTruncated: Bool

    /// The most likely delimiter: tab, semicolon, pipe or comma — whichever splits the first
    /// lines into the same number of fields most consistently.
    public static func detectDelimiter(in text: String) -> Character {
        let sample = text.split(separator: "\n", maxSplits: 20, omittingEmptySubsequences: true).prefix(20).map(String.init)
        var best: (Character, Int) = (",", 0)
        for candidate in ["\t", ";", "|", ","] as [Character] {
            let counts = sample.map { line in Self.parse(line, delimiter: candidate, maxRows: 1).rows.first?.count ?? 1 }
            guard let first = counts.first, first > 1 else { continue }
            let score = counts.filter { $0 == first }.count * 100 + first
            if score > best.1 { best = (candidate, score) }
        }
        return best.0
    }

    /// Parses `text`; at most `maxRows` rows.
    public static func parse(_ text: String, delimiter: Character? = nil, maxRows: Int = 100_000) -> CSVTable {
        let delimiter = delimiter ?? detectDelimiter(in: text)
        let separator = delimiter.unicodeScalars.first!
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false, fieldStarted = false
        let scalars = Array(text.unicodeScalars)
        var i = 0
        func endField() { row.append(String(field)); field = .init(); fieldStarted = false }
        func endRow() { endField(); rows.append(row); row = [] }
        while i < scalars.count {
            let c = scalars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else {
                    field.append(c)
                }
            } else if c == "\"" && !fieldStarted {
                quoted = true
                fieldStarted = true
            } else if c == separator {
                endField()
            } else if c == "\n" || c == "\r" {
                if c == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                endRow()
                if rows.count >= maxRows { return CSVTable(rows: rows, delimiter: delimiter, isTruncated: i + 1 < scalars.count) }
            } else {
                field.append(c)
                fieldStarted = true
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty || fieldStarted { endRow() }
        return CSVTable(rows: rows, delimiter: delimiter, isTruncated: false)
    }

    /// The widest row's field count.
    public var columnCount: Int { rows.map(\.count).max() ?? 0 }
}

/// A JSON document as a tree for browsing: keys in the order written, values as written,
/// and each node's path (`.items[3].name`).
public final class JSONNode: Sendable {
    public enum Kind: Sendable, Equatable { case object, array, string, number, bool, null }

    /// The member's key (decoded), or nil for array items and the root.
    public let key: String?
    /// The position in its array, or nil.
    public let index: Int?
    public let kind: Kind
    /// For scalars: the value as written (strings with their quotes and escapes).
    public let text: String
    public let children: [JSONNode]
    /// jq-style path from the root: `.`, `.name`, `.items[3]`, `.["odd key"]`.
    public let path: String
    let value: JSONText.Value

    init(_ value: JSONText.Value, key: String?, index: Int?, path: String) {
        self.key = key
        self.index = index
        self.path = path
        self.value = value
        switch value {
        case .object(let members):
            kind = .object
            text = ""
            children = members.map { member in
                let name = (try? JSONDecoder().decode(String.self, from: Data(member.key.utf8))) ?? member.key
                return JSONNode(member.value, key: name, index: nil, path: JSONNode.join(path, key: name))
            }
        case .array(let items):
            kind = .array
            text = ""
            children = items.enumerated().map { offset, item in
                JSONNode(item, key: nil, index: offset, path: (path == "." ? "" : path) + "[\(offset)]")
            }
        case .scalar(let raw):
            text = raw
            children = []
            switch raw.first {
            case "\"": kind = .string
            case "t", "f": kind = .bool
            case "n": kind = .null
            default: kind = .number
            }
        }
    }

    /// Parses JSON text (throws for invalid JSON).
    public static func parse(_ text: String) throws -> JSONNode {
        JSONNode(try JSONText.parse(text), key: nil, index: nil, path: ".")
    }

    private static func join(_ path: String, key: String) -> String {
        let base = path == "." ? "" : path
        let simple = !key.isEmpty && key.first.map { $0.isLetter || $0 == "_" } == true
            && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        if simple { return base + "." + key }
        let quoted = (try? String(decoding: JSONEncoder().encode(key), as: UTF8.self)) ?? "\"\(key)\""
        return base + ".[" + quoted + "]"
    }

    /// What a string value says (escapes decoded); other scalars as written.
    public var displayValue: String {
        switch kind {
        case .string: return (try? JSONDecoder().decode(String.self, from: Data(text.utf8))) ?? text
        case .object: return children.count == 1 ? "{1 key}" : "{\(children.count) keys}"
        case .array: return children.count == 1 ? "[1 item]" : "[\(children.count) items]"
        default: return text
        }
    }

    /// The node as JSON text (pretty-printed for objects and arrays), for Copy Value.
    public var json: String {
        (try? JSONText.write(value, pretty: true, sortKeys: false)) ?? text
    }
}
