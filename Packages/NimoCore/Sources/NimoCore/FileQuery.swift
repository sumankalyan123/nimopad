import Foundation

/// What you type in the sidebar's "Filter files" box. Words narrow the list together, in
/// any order, and a few marks make a word more precise:
///
/// | Typed            | Finds files…                                            |
/// |------------------|---------------------------------------------------------|
/// | `image`          | whose name has those letters in order (or a folder has the word) |
/// | `tests image`    | that match every word                                   |
/// | `docs/`, `ui/btn`| whose path matches (a word with a `/`)                  |
/// | `.md`            | ending in .md                                           |
/// | `*.swift`, `a?c` | matching the wildcards (`*`, `?`, `[abc]`)              |
/// | `^Image`, `Tests.swift$` | whose name starts / ends with that               |
/// | `"view model"`   | whose name or path has exactly that                     |
/// | `/Release\d+/`   | whose name matches the regular expression (its path, when it has a `/`) |
/// | `!test`          | without that: any of the above after a `!` leaves files out |
///
/// Everything ignores case.
public struct FileQuery: @unchecked Sendable {   // NSRegularExpression is immutable
    public enum Term {
        /// A plain word: in order in the name (best: side by side), or a folder has it.
        case fuzzy(String)
        /// A word with a `/`: in order in the path.
        case path(String)
        /// "quoted": exactly this in the name or path.
        case exact(String)
        /// `^word`, `word$`, `^word$`: the name starts / ends with it / is it.
        case anchored(String, start: Bool, end: Bool)
        /// Has `*`, `?` or `[`: shell wildcards (the path when the pattern has a `/`).
        case glob(String)
        /// `/pattern/`: a regular expression (the path when it has a `/`).
        case regex(NSRegularExpression, onPath: Bool)
    }

    public let include: [Term]
    public let exclude: [Term]
    /// A regular expression that isn't valid (yet): nothing matches until it is.
    public let invalidPattern: String?

    public var isEmpty: Bool { include.isEmpty && exclude.isEmpty }

    /// A file that matched: higher scores first; `highlights` are character offsets of the
    /// file name to mark.
    public struct Match: Equatable, Sendable {
        public let score: Int
        public let highlights: [Int]
    }

    public init(_ text: String) {
        var include: [Term] = [], exclude: [Term] = []
        var invalidPattern: String?
        for token in Self.tokens(text) {
            var body = token.text
            let negated = body.hasPrefix("!") && body.count > 1
            if negated { body.removeFirst() }
            let term: Term?
            if token.quoted {
                term = .exact(body)
            } else if body.hasPrefix("/") {
                // A regular expression; the closing / is optional while you type.
                var pattern = String(body.dropFirst())
                if pattern.hasSuffix("/") && !pattern.hasSuffix("\\/") { pattern.removeLast() }
                if pattern.isEmpty {
                    term = nil
                } else if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    term = .regex(regex, onPath: pattern.contains("/"))
                } else {
                    invalidPattern = pattern
                    term = nil
                }
            } else if body.contains(where: { "*?[".contains($0) }) {
                term = .glob(body)
            } else if body.count > 1, body.hasPrefix("^") || (body.hasSuffix("$") && !body.hasSuffix("\\$")) {
                let start = body.hasPrefix("^"), end = body.hasSuffix("$")
                var core = body
                if start { core.removeFirst() }
                if end { core.removeLast() }
                term = core.isEmpty ? nil : .anchored(core, start: start, end: end)
            } else if body.count > 1, body.hasPrefix("."), !body.dropFirst().contains(where: { $0 == "." || $0 == "/" }) {
                term = .anchored(body, start: false, end: true)          // .md: the file type
            } else if body.contains("/") {
                term = .path(body)
            } else {
                term = .fuzzy(body)
            }
            guard let term else { continue }
            if negated { exclude.append(term) } else { include.append(term) }
        }
        self.include = include
        self.exclude = exclude
        self.invalidPattern = invalidPattern
    }

    /// The query's words: split at spaces, except inside "quotes" or a /regular expression/.
    static func tokens(_ text: String) -> [(text: String, quoted: Bool)] {
        var tokens: [(String, Bool)] = []
        var current = ""
        var quoted = false, inQuotes = false, inRegex = false
        var previous: Character = " "
        for char in text {
            if inQuotes {
                if char == "\"" { inQuotes = false } else { current.append(char) }
            } else if inRegex {
                current.append(char)
                if char == "/" && previous != "\\" { inRegex = false }
            } else if char == " " || char == "\t" {
                if !current.isEmpty || quoted { tokens.append((current, quoted)) }
                current = ""
                quoted = false
            } else if char == "\"" && (current.isEmpty || current == "!") {
                inQuotes = true
                quoted = true
            } else {
                current.append(char)
                if char == "/" && (current == "/" || current == "!/") { inRegex = true }
            }
            previous = char
        }
        if !current.isEmpty || (quoted && !current.isEmpty) { tokens.append((current, quoted)) }
        return tokens.filter { !$0.0.isEmpty }
    }

    /// Whether `path` (inside its folder: "Sources/App/main.swift") matches, and how well.
    public func match(path: String) -> Match? {
        guard invalidPattern == nil else { return nil }
        let name = (path as NSString).lastPathComponent
        let lowerName = name.lowercased(), lowerPath = path.lowercased()
        for term in exclude where Self.excludes(term, name: lowerName, path: lowerPath) { return nil }
        var score = 0
        var highlights = Set<Int>()
        for term in include {
            guard let (points, marks) = Self.score(term, name: name, lowerName: lowerName, path: path, lowerPath: lowerPath) else { return nil }
            score += points
            highlights.formUnion(marks)
        }
        return Match(score: score, highlights: highlights.sorted())
    }

    // MARK: Matching one word

    private static func score(_ term: Term, name: String, lowerName: String, path: String, lowerPath: String) -> (Int, [Int])? {
        switch term {
        case .fuzzy(let word):
            let lower = word.lowercased()
            if let range = lowerName.range(of: lower) {
                // Side by side in the name: the best kind of match.
                let start = lowerName.distance(from: lowerName.startIndex, to: range.lowerBound)
                let atWordStart = start == 0 || isWordStart(name, at: start)
                let bonus = (start == 0 ? 40 : 0) + (atWordStart ? 20 : 0) + (lowerName == lower ? 40 : 0)
                return (100 + bonus + lower.count, Array(start..<start + lower.count))
            }
            if let points = FuzzyMatch.score(word, name) {
                return (points, FuzzyMatch.matchedOffsets(word, name) ?? [])
            }
            // A folder on the way: "tests image" finds NimopadTests/ImageViewerTests.swift.
            let folders = lowerPath.dropLast(lowerName.count)
            return folders.contains(lower) ? (30, []) : nil
        case .path(let pattern):
            return FuzzyMatch.score(pattern, path).map { ($0, []) }
        case .exact(let text):
            let lower = text.lowercased()
            if let range = lowerName.range(of: lower) {
                let start = lowerName.distance(from: lowerName.startIndex, to: range.lowerBound)
                return (120, Array(start..<start + lower.count))
            }
            return lowerPath.contains(lower) ? (40, []) : nil
        case .anchored(let text, let start, let end):
            let lower = text.lowercased()
            if start && end { return lowerName == lower ? (200, Array(0..<name.count)) : nil }
            if start { return lowerName.hasPrefix(lower) ? (140, Array(0..<lower.count)) : nil }
            guard lowerName.hasSuffix(lower) else { return nil }
            return (60, Array(name.count - lower.count..<name.count))
        case .glob(let pattern):
            return FileNameFilter.glob(pattern, pattern.contains("/") ? path : name) ? (60, []) : nil
        case .regex(let regex, let onPath):
            let target = onPath ? path : name
            guard let found = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) else { return nil }
            guard !onPath, let range = Range(found.range, in: name) else { return (80, []) }
            let start = name.distance(from: name.startIndex, to: range.lowerBound)
            return (80, Array(start..<start + name[range].count))
        }
    }

    /// Leaving out is strict: a plain word leaves out files whose path *has* it (not
    /// letters scattered through it, which would hide far too much).
    private static func excludes(_ term: Term, name: String, path: String) -> Bool {
        switch term {
        case .fuzzy(let word), .exact(let word): return path.contains(word.lowercased())
        case .path(let text): return path.contains(text.lowercased())
        default: return score(term, name: name, lowerName: name, path: path, lowerPath: path) != nil
        }
    }

    private static func isWordStart(_ name: String, at offset: Int) -> Bool {
        let characters = Array(name)
        guard offset > 0, offset < characters.count else { return offset == 0 }
        let before = characters[offset - 1], here = characters[offset]
        return !before.isLetter || (here.isUppercase && before.isLowercase)
    }
}
