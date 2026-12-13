import CryptoKit
import Foundation

/// Offline text tools (command palette ⇧⌘P and the Tools menu). Each transforms the
/// selection, or the whole document when nothing is selected. Nothing leaves the Mac.
public struct TextTool: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let group: String
    /// Returns the new text, or throws a message to show (e.g. "Invalid JSON at line 3").
    public let transform: @Sendable (String) throws -> String

    public init(id: String, name: String, group: String, transform: @escaping @Sendable (String) throws -> String) {
        self.id = id
        self.name = name
        self.group = group
        self.transform = transform
    }
}

public struct TextToolError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension TextTool {
    public static let all: [TextTool] = [
        // JSON
        TextTool(id: "json.format", name: "Format JSON", group: "JSON") { try TextTools.formatJSON($0, pretty: true) },
        TextTool(id: "json.minify", name: "Minify JSON", group: "JSON") { try TextTools.formatJSON($0, pretty: false) },
        TextTool(id: "json.sortKeys", name: "Sort JSON Keys", group: "JSON") { try TextTools.formatJSON($0, pretty: true, sortKeys: true) },
        // Lines
        TextTool(id: "lines.sort", name: "Sort Lines (A → Z)", group: "Lines") { TextTools.mapLines($0) { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } } },
        TextTool(id: "lines.sortDesc", name: "Sort Lines (Z → A)", group: "Lines") { TextTools.mapLines($0) { $0.sorted { $0.localizedStandardCompare($1) == .orderedDescending } } },
        TextTool(id: "lines.reverse", name: "Reverse Lines", group: "Lines") { TextTools.mapLines($0) { $0.reversed() } },
        TextTool(id: "lines.unique", name: "Remove Duplicate Lines", group: "Lines") { TextTools.mapLines($0) { lines in var seen = Set<String>(); return lines.filter { seen.insert($0).inserted } } },
        TextTool(id: "lines.removeEmpty", name: "Remove Empty Lines", group: "Lines") { TextTools.mapLines($0) { $0.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } } },
        TextTool(id: "lines.trimTrailing", name: "Trim Trailing Whitespace", group: "Lines") { TextTools.mapLines($0) { $0.map { String($0.reversed().drop { $0 == " " || $0 == "\t" }.reversed()) } } },
        TextTool(id: "lines.join", name: "Join Lines", group: "Lines") { TextTools.joinLines($0) },
        TextTool(id: "lines.number", name: "Number Lines", group: "Lines") { TextTools.mapLines($0) { $0.enumerated().map { "\($0.offset + 1). \($0.element)" } } },
        // Case
        TextTool(id: "case.upper", name: "UPPERCASE", group: "Case") { $0.uppercased() },
        TextTool(id: "case.lower", name: "lowercase", group: "Case") { $0.lowercased() },
        TextTool(id: "case.title", name: "Title Case", group: "Case") { $0.capitalized },
        TextTool(id: "case.camel", name: "camelCase", group: "Case") { TextTools.convertIdentifiers($0, to: .camel) },
        TextTool(id: "case.snake", name: "snake_case", group: "Case") { TextTools.convertIdentifiers($0, to: .snake) },
        TextTool(id: "case.kebab", name: "kebab-case", group: "Case") { TextTools.convertIdentifiers($0, to: .kebab) },
        // Encode
        TextTool(id: "encode.base64", name: "Base64 Encode", group: "Encode") { Data($0.utf8).base64EncodedString() },
        TextTool(id: "decode.base64", name: "Base64 Decode", group: "Encode") { try TextTools.base64Decode($0) },
        TextTool(id: "encode.url", name: "URL Encode", group: "Encode") { $0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowedStrict) ?? $0 },
        TextTool(id: "decode.url", name: "URL Decode", group: "Encode") { $0.removingPercentEncoding ?? $0 },
        TextTool(id: "encode.html", name: "HTML Escape", group: "Encode") { TextTools.htmlEscape($0) },
        TextTool(id: "decode.html", name: "HTML Unescape", group: "Encode") { TextTools.htmlUnescape($0) },
        // Hash
        TextTool(id: "hash.md5", name: "MD5 Hash", group: "Hash") { Insecure.MD5.hash(data: Data($0.utf8)).hex },
        TextTool(id: "hash.sha1", name: "SHA-1 Hash", group: "Hash") { Insecure.SHA1.hash(data: Data($0.utf8)).hex },
        TextTool(id: "hash.sha256", name: "SHA-256 Hash", group: "Hash") { SHA256.hash(data: Data($0.utf8)).hex },
        // Time
        TextTool(id: "time.fromUnix", name: "Unix Timestamp → Date", group: "Time") { try TextTools.unixToDate($0) },
        TextTool(id: "time.toUnix", name: "Date → Unix Timestamp", group: "Time") { try TextTools.dateToUnix($0) },
    ]

    public static func with(id: String) -> TextTool? { all.first { $0.id == id } }
}

/// The implementations, public so they're testable on their own.
public enum TextTools {

    // MARK: JSON

    public static func formatJSON(_ text: String, pretty: Bool, sortKeys: Bool = false) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TextToolError("There is no JSON to format.") }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed])
        } catch {
            throw TextToolError("This isn't valid JSON" + jsonErrorLocation(error, in: trimmed) + ".")
        }
        var options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        if sortKeys { options.insert(.sortedKeys) }
        let data = try JSONSerialization.data(withJSONObject: object, options: options)
        var result = String(decoding: data, as: UTF8.self)
        if pretty {
            // Foundation writes "key" : value — use the common "key": value. Only keys: a key
            // starts its line, and the pattern can't end inside a string (escapes are skipped),
            // so text like "say \" : hi" inside a value is left alone.
            result = result.replacingOccurrences(of: #"(?m)^(\s*"(?:[^"\\]|\\.)*") : "#, with: "$1: ",
                                                 options: .regularExpression)
        }
        return result + (text.unicodeScalars.last == "\n" ? "\n" : "")
    }

    private static func jsonErrorLocation(_ error: Error, in text: String) -> String {
        let info = (error as NSError).userInfo
        if let index = info["NSJSONSerializationErrorIndex"] as? Int {
            let prefix = text.utf8.prefix(index)
            let line = prefix.filter { $0 == 0x0A }.count + 1
            return " (line \(line))"
        }
        return ""
    }

    // MARK: Lines

    /// Applies `transform` to the lines, keeping the original line ending style and
    /// whether the text ended with a line break.
    public static func mapLines(_ text: String, _ transform: ([String]) -> [String]) -> String {
        let ending = LineEnding.detect(in: text) ?? .lf
        // Check the last scalar: Swift treats "\r\n" as ONE Character, so hasSuffix("\n") misses it.
        let hadTrailingBreak = text.unicodeScalars.last.map { $0 == "\n" || $0 == "\r" } ?? false
        var lines = LineEnding.lf.normalize(text).components(separatedBy: "\n")
        if hadTrailingBreak { lines.removeLast() }
        let result = transform(lines).joined(separator: ending.characters)
        return result + (hadTrailingBreak ? ending.characters : "")
    }

    public static func joinLines(_ text: String) -> String {
        LineEnding.lf.normalize(text)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
    }

    // MARK: Case

    public enum IdentifierStyle: Sendable { case camel, snake, kebab }

    /// Converts each identifier-like word (fooBar, foo_bar, foo-bar, "Foo Bar") to `style`.
    public static func convertIdentifiers(_ text: String, to style: IdentifierStyle) -> String {
        mapLines(text) { lines in
            lines.map { line in
                let lead = line.prefix { $0 == " " || $0 == "\t" }
                let words = splitWords(String(line.dropFirst(lead.count)))
                guard !words.isEmpty else { return line }
                switch style {
                case .camel:
                    return lead + words.enumerated().map { $0.offset == 0 ? $0.element.lowercased() : $0.element.capitalized }.joined()
                case .snake: return lead + words.map { $0.lowercased() }.joined(separator: "_")
                case .kebab: return lead + words.map { $0.lowercased() }.joined(separator: "-")
                }
            }
        }
    }

    static func splitWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for char in text {
            if char == "_" || char == "-" || char == " " {
                if !current.isEmpty { words.append(current); current = "" }
            } else if char.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                words.append(current)
                current = String(char)
            } else {
                current.append(char)
            }
            previous = char
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    // MARK: Encoding

    public static func base64Decode(_ text: String) throws -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")   // base64url too
        while cleaned.count % 4 != 0 { cleaned += "=" }
        guard let data = Data(base64Encoded: cleaned) else { throw TextToolError("This isn't valid Base64.") }
        guard let decoded = String(data: data, encoding: .utf8) else { throw TextToolError("The decoded data isn't text.") }
        return decoded
    }

    public static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    public static func htmlUnescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}").replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Time

    public static func unixToDate(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var seconds = Double(trimmed) else { throw TextToolError("Select a Unix timestamp, like 1765536000.") }
        if seconds > 100_000_000_000 { seconds /= 1000 }   // milliseconds
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    public static func dateToUnix(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: trimmed) { return String(Int(date.timeIntervalSince1970)) }
        }
        throw TextToolError("Select a date like 2026-12-12T09:00:00Z.")
    }
}

extension CharacterSet {
    /// Query-safe characters without "&", "=", "+", "?" (which change meaning inside a value).
    static let urlQueryAllowedStrict: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+?/#")
        return set
    }()
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
