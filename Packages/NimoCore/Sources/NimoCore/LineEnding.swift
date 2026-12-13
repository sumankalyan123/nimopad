/// The line-ending style of a text file.
public enum LineEnding: String, Sendable, Codable, CaseIterable {
    /// `\n` — macOS, Linux
    case lf
    /// `\r\n` — Windows
    case crlf
    /// `\r` — classic Mac OS
    case cr

    /// The characters this line ending writes.
    public var characters: String {
        switch self {
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }

    /// Short label for the status bar.
    public var label: String {
        switch self {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        }
    }

    /// Detects the dominant line ending in `text`.
    /// Returns `nil` when the text has no line breaks at all.
    /// Ties are broken in the order LF, CRLF, CR.
    public static func detect(in text: String) -> LineEnding? {
        var lf = 0, crlf = 0, cr = 0
        // Work on unicode scalars: Swift treats "\r\n" as ONE Character.
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r":
                if previousWasCR { cr += 1 }
                previousWasCR = true
            case "\n":
                if previousWasCR { crlf += 1 } else { lf += 1 }
                previousWasCR = false
            default:
                if previousWasCR { cr += 1 }
                previousWasCR = false
            }
        }
        if previousWasCR { cr += 1 }

        let counts: [(LineEnding, Int)] = [(.lf, lf), (.crlf, crlf), (.cr, cr)]
        guard let best = counts.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        // max(by:) returns the LAST maximum; prefer the first for stable tie-breaking.
        return counts.first(where: { $0.1 == best.1 })?.0
    }

    /// True when `text` uses more than one kind of line ending.
    public static func isMixed(_ text: String) -> Bool {
        var seen = Set<LineEnding>()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r":
                if previousWasCR { seen.insert(.cr) }
                previousWasCR = true
            case "\n":
                seen.insert(previousWasCR ? .crlf : .lf)
                previousWasCR = false
            default:
                if previousWasCR { seen.insert(.cr) }
                previousWasCR = false
            }
            if seen.count > 1 { return true }
        }
        if previousWasCR { seen.insert(.cr) }
        return seen.count > 1
    }

    /// Returns `text` with every line ending (LF, CRLF or CR) replaced by `self`.
    public func normalize(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\r" {
                result.append(contentsOf: characters.unicodeScalars)
                previousWasCR = true
            } else if scalar == "\n" {
                if !previousWasCR { result.append(contentsOf: characters.unicodeScalars) }
                previousWasCR = false
            } else {
                result.append(scalar)
                previousWasCR = false
            }
        }
        return String(result)
    }
}
