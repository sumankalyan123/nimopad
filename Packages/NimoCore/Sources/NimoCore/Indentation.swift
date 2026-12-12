/// How a document indents lines.
public struct Indentation: Sendable, Equatable, Codable {
    public var usesTabs: Bool
    /// Spaces per indent level (also the visual width of a tab).
    public var width: Int

    public init(usesTabs: Bool, width: Int) {
        self.usesTabs = usesTabs
        self.width = max(1, min(width, 16))
    }

    /// The text inserted when the user presses Tab.
    public var unit: String { usesTabs ? "\t" : String(repeating: " ", count: width) }

    /// Status bar label, e.g. "Spaces: 4" or "Tab Size: 4".
    public var label: String { usesTabs ? "Tab Size: \(width)" : "Spaces: \(width)" }

    /// Guesses the indentation style of `text`. Returns `nil` when there is too little
    /// indented text to tell (then the user's default applies).
    public static func detect(in text: String, maxLines: Int = 2_000) -> Indentation? {
        var tabLines = 0, spaceLines = 0
        var widthVotes: [Int: Int] = [:]
        var previousSpaces = 0

        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(maxLines) {
            guard let first = line.first, first == "\t" || first == " " else {
                if !line.isEmpty { previousSpaces = 0 }
                continue
            }
            if first == "\t" {
                tabLines += 1
                continue
            }
            let spaces = line.prefix(while: { $0 == " " }).count
            // A line of only spaces, or a 1-space indent (e.g. " * " in block comments), says little.
            guard spaces < line.count, spaces >= 2 else { continue }
            spaceLines += 1
            let step = abs(spaces - previousSpaces)
            if step >= 2 && step <= 8 { widthVotes[step, default: 0] += 1 }
            previousSpaces = spaces
        }

        guard tabLines + spaceLines >= 2 else { return nil }
        if tabLines > spaceLines { return Indentation(usesTabs: true, width: 4) }
        let width = widthVotes.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key ?? 4
        return Indentation(usesTabs: false, width: width)
    }

    /// Leading whitespace of the line, used for auto-indent on Return.
    public static func leadingWhitespace(of line: Substring) -> Substring {
        line.prefix(while: { $0 == " " || $0 == "\t" })
    }

    /// Converts leading tabs to spaces (or spaces to tabs) in every line.
    public static func convertLeadingWhitespace(in text: String, to target: Indentation) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            let lead = leadingWhitespace(of: line)
            // Visual column of the indent: tabs advance to the next multiple of width.
            var column = 0
            for c in lead { column = c == "\t" ? (column / target.width + 1) * target.width : column + 1 }
            let newLead = target.usesTabs
                ? String(repeating: "\t", count: column / target.width) + String(repeating: " ", count: column % target.width)
                : String(repeating: " ", count: column)
            result += newLead
            result += line[lead.endIndex...]
            lineStart = lineEnd
        }
        return result
    }
}
