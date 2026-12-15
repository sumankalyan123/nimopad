import Foundation

/// What a right-click landed on in the text: a web link, or something that looks like a
/// file path ("src/app.py", "./README.md:12", "/var/log/system.log").
public enum ClickTarget: Equatable, Sendable {
    case link(URL)
    /// A path as written, and the line number after it ("app.py:42"), if any.
    case path(String, line: Int?)

    /// The link or path at `index` (a UTF-16 offset) in `text`, if there is one.
    public static func at(_ index: Int, in text: NSString) -> ClickTarget? {
        guard text.length > 0 else { return nil }
        let index = min(max(index, 0), text.length - 1)
        let lineRange = text.lineRange(for: NSRange(location: index, length: 0))
        guard lineRange.length <= 4_000 else { return nil }          // minified files: not worth it
        let line = text.substring(with: lineRange)
        let offset = index - lineRange.location
        if let link = link(in: line, at: offset) { return .link(link) }
        return path(in: line, at: offset)
    }

    static func link(in line: String, at offset: Int) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(location: 0, length: (line as NSString).length)
        for match in detector.matches(in: line, range: range) where NSLocationInRange(offset, match.range) || NSMaxRange(match.range) == offset {
            // Only web and mail links: a bare "app.py" is a file, not app.py the website.
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  ["http", "https", "mailto"].contains(scheme) else { continue }
            let written = (line as NSString).substring(with: match.range).lowercased()
            if scheme == "mailto" || written.hasPrefix("http") || written.hasPrefix("www.") { return url }
        }
        return nil
    }

    /// Characters a path is made of (quotes, brackets and spaces end it).
    private static let pathCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "/._-~+@%:\\")
        return set
    }()

    static func path(in line: String, at offset: Int) -> ClickTarget? {
        let text = line as NSString
        guard offset < text.length, let scalar = Unicode.Scalar(text.character(at: offset)),
              pathCharacters.contains(scalar) else { return nil }
        var start = offset, end = offset
        while start > 0, let s = Unicode.Scalar(text.character(at: start - 1)), pathCharacters.contains(s) { start -= 1 }
        while end < text.length, let s = Unicode.Scalar(text.character(at: end)), pathCharacters.contains(s) { end += 1 }
        var token = text.substring(with: NSRange(location: start, length: end - start))
        // "app.py:42:7" → app.py, line 42; trailing punctuation from a sentence goes.
        var lineNumber: Int?
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 2, let number = Int(parts[1]), number > 0 {
            lineNumber = number
            token = String(parts[0])
        } else if token.hasSuffix(":") {
            token.removeLast()
        }
        while let last = token.last, ".,;:".contains(last) { token.removeLast() }
        // A path has a folder or a file type: "app.py", "src/app", "~/notes" — not "hello".
        let name = (token as NSString).lastPathComponent
        let hasType = name.contains(".") && !name.hasPrefix(".") || name.hasPrefix(".") && name.count > 1
        guard token.count > 1, token.contains("/") || hasType,
              !token.contains("://"), token.rangeOfCharacter(from: .letters) != nil,
              Double(token) == nil else { return nil }
        return .path(token, line: lineNumber)
    }
}

/// "Show lines like this" in the log viewer: a pattern that matches `line` with its numbers,
/// times and ids allowed to differ — so one "Timeout after 3000ms (request 8f3a9c21)" finds
/// them all.
public enum SimilarLines {
    public static func pattern(for line: String, maxLength: Int = 240) -> String {
        let text = String(line.trimmingCharacters(in: .whitespaces).prefix(maxLength))
        var pattern = ""
        var pending = ""          // plain text not yet escaped
        let characters = Array(text)
        var i = 0
        func flush() {
            if !pending.isEmpty { pattern += NSRegularExpression.escapedPattern(for: pending); pending = "" }
        }
        while i < characters.count {
            // A run of hex digits with at least one number and 6+ long: an id.
            var j = i
            while j < characters.count, characters[j].isHexDigit { j += 1 }
            let run = characters[i..<j]
            let wordBefore = i > 0 && (characters[i - 1].isLetter)
            let wordAfter = j < characters.count && characters[j].isLetter
            if run.count >= 6, run.contains(where: \.isNumber), !wordBefore, !wordAfter {
                flush()
                pattern += "[0-9a-fA-F]+"
                i = j
                continue
            }
            if characters[i].isNumber {
                var k = i
                while k < characters.count, characters[k].isNumber { k += 1 }
                flush()
                pattern += "\\d+"
                i = k
                continue
            }
            pending.append(characters[i])
            i += 1
        }
        flush()
        return pattern
    }
}
