import Foundation

/// Finds the bracket that matches the one at a given position: ( ) [ ] { }.
public enum BracketMatcher {
    static let open: [unichar: unichar] = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D]   // ( [ {
    static let close: [unichar: unichar] = [0x29: 0x28, 0x5D: 0x5B, 0x7D: 0x7B]  // ) ] }

    /// UTF-16 offset of the bracket matching the one at `offset`, or `nil` if there is
    /// no bracket there or no match within `limit` characters (keeps huge files fast).
    public static func matchingOffset(in text: NSString, bracketAt offset: Int, limit: Int = 100_000) -> Int? {
        guard offset >= 0, offset < text.length else { return nil }
        let char = text.character(at: offset)
        if let partner = open[char] {
            var depth = 0
            let end = min(text.length, offset + limit)
            for i in offset..<end {
                let c = text.character(at: i)
                if c == char { depth += 1 } else if c == partner { depth -= 1; if depth == 0 { return i } }
            }
        } else if let partner = close[char] {
            var depth = 0
            let start = max(0, offset - limit)
            for i in stride(from: offset, through: start, by: -1) {
                let c = text.character(at: i)
                if c == char { depth += 1 } else if c == partner { depth -= 1; if depth == 0 { return i } }
            }
        }
        return nil
    }
}

/// Parses what the user types into "Go to Line": `120`, `120:8`, `120,8` or ` 120 `.
public enum GoToLineInput {
    public static func parse(_ input: String) -> (line: Int, column: Int?)? {
        let parts = input.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == ":" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...2).contains(parts.count), let line = Int(parts[0]), line >= 1 else { return nil }
        if parts.count == 2 {
            guard let column = Int(parts[1]), column >= 1 else { return nil }
            return (line, column)
        }
        return (line, nil)
    }
}
