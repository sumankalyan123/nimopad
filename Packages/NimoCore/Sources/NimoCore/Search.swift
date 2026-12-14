import Foundation

/// How to match: plain text (default), whole words, case, or a regular expression.
public struct SearchOptions: Sendable, Equatable, Codable {
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.regex = regex
    }
}

public enum SearchError: Error, Equatable, Sendable {
    case emptyQuery
    /// The regular expression doesn't compile (message from the regex engine).
    case invalidPattern(String)
}

/// One match, with what a results list needs to show it.
public struct TextMatch: Sendable, Equatable {
    /// UTF-16 range in the whole text (what NSTextView uses).
    public var range: NSRange
    /// 1-based line and column (column counts UTF-16 units, like the status bar).
    public var line: Int
    public var column: Int
    /// The line the match is on (shortened around the match when very long).
    public var lineText: String
    /// Where the match is inside `lineText`.
    public var rangeInLine: NSRange
}

/// A compiled search. Plain text and whole words are turned into a regular expression too,
/// so every mode behaves the same way (and replacing uses one code path).
public struct TextSearch: @unchecked Sendable {   // NSRegularExpression is immutable and thread-safe
    public let query: String
    public let options: SearchOptions
    private let expression: NSRegularExpression

    /// Lines longer than this are shortened around the match in results.
    public static let maxLinePreview = 240

    public init(query: String, options: SearchOptions = SearchOptions()) throws {
        guard !query.isEmpty else { throw SearchError.emptyQuery }
        self.query = query
        self.options = options
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = "(?<![\\p{L}\\p{N}_])(?:" + pattern + ")(?![\\p{L}\\p{N}_])" }
        var flags: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        do {
            expression = try NSRegularExpression(pattern: pattern, options: flags)
        } catch {
            throw SearchError.invalidPattern(error.localizedDescription)
        }
    }

    /// Ranges of every match (empty matches, e.g. from `^`, are skipped).
    public func ranges(in text: String, limit: Int = .max) -> [NSRange] {
        ranges(in: text, limit: limit, shouldStop: { false }).ranges
    }

    /// Like `ranges(in:limit:)`, but asks `shouldStop` now and then, even in the middle of one
    /// slow match: a pattern like `(a+)+$` can run for minutes. When it says yes, returns what
    /// was found so far with `stopped` true.
    public func ranges(in text: String, limit: Int = .max, shouldStop: () -> Bool) -> (ranges: [NSRange], stopped: Bool) {
        var found: [NSRange] = []
        var stopped = false
        let whole = NSRange(location: 0, length: (text as NSString).length)
        expression.enumerateMatches(in: text, options: [.reportProgress], range: whole) { result, _, stop in
            if shouldStop() { stopped = true; stop.pointee = true; return }
            guard let range = result?.range, range.length > 0 else { return }
            found.append(range)
            if found.count >= limit { stop.pointee = true }
        }
        return (found, stopped)
    }

    /// A `shouldStop` for searches that must not run longer than `limit`, or past cancellation
    /// of the task they run in.
    public static func deadline(after limit: Duration) -> @Sendable () -> Bool {
        let end = ContinuousClock.now + limit
        return { Task.isCancelled || ContinuousClock.now > end }
    }

    /// Matches with line numbers and a preview of their line.
    public func matches(in text: String, limit: Int = 10_000) -> [TextMatch] {
        matches(in: text, limit: limit, shouldStop: { false }).matches
    }

    /// Like `matches(in:limit:)`, but stops (keeping what it found) when `shouldStop` says so.
    public func matches(in text: String, limit: Int = 10_000, shouldStop: () -> Bool) -> (matches: [TextMatch], stopped: Bool) {
        let (found, stopped) = ranges(in: text, limit: limit, shouldStop: shouldStop)
        return (lines(for: found, in: text), stopped)
    }

    private func lines(for found: [NSRange], in text: String) -> [TextMatch] {
        guard !found.isEmpty else { return [] }
        let string = text as NSString
        var results: [TextMatch] = []
        results.reserveCapacity(found.count)
        var line = 1
        var scanned = 0                     // characters before `scanned` are counted in `line`
        for range in found {
            line += Self.lineBreaks(in: string, from: scanned, to: range.location)
            scanned = range.location
            let lineRange = Self.contentRange(ofLineAt: range.location, in: string)
            var previewRange = lineRange
            var prefix = ""
            if lineRange.length > Self.maxLinePreview {
                // Keep some text before the match and as much after as fits.
                let start = max(lineRange.location, range.location - 60)
                let end = min(NSMaxRange(lineRange), max(range.location + range.length, start + Self.maxLinePreview))
                previewRange = NSRange(location: start, length: end - start)
                if start > lineRange.location { prefix = "…" }
            }
            let preview = prefix + string.substring(with: previewRange)
            let inLine = NSRange(location: range.location - previewRange.location + (prefix as NSString).length,
                                 length: min(range.length, NSMaxRange(previewRange) - range.location))
            results.append(TextMatch(range: range, line: line, column: range.location - lineRange.location + 1,
                                     lineText: preview, rangeInLine: inLine))
        }
        return results
    }

    /// Replaces every match. `template` is literal text unless the search is a regular
    /// expression, where `$1`… insert captured groups.
    public func replacingMatches(in text: String, with template: String) -> (text: String, count: Int) {
        let result = replacingMatches(in: text, with: template, shouldStop: { false })
        return (result.text, result.count)
    }

    /// Like `replacingMatches(in:with:)`, but gives up (changing nothing) when `shouldStop` says so.
    public func replacingMatches(in text: String, with template: String,
                                 shouldStop: () -> Bool) -> (text: String, count: Int, stopped: Bool) {
        let replacement = options.regex ? template : NSRegularExpression.escapedTemplate(for: template)
        let output = NSMutableString(string: text)
        var replaced = 0
        var results: [NSTextCheckingResult] = []
        var stopped = false
        expression.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: output.length)) { result, _, stop in
            if shouldStop() { stopped = true; stop.pointee = true; return }
            if let result { results.append(result) }
        }
        if stopped { return (text, 0, true) }
        // Replace back to front so earlier ranges stay valid; skip empty matches like `ranges`.
        for result in results.reversed() where result.range.length > 0 {
            let piece = expression.replacementString(for: result, in: text, offset: 0, template: replacement)
            output.replaceCharacters(in: result.range, with: piece)
            replaced += 1
        }
        return replaced > 0 ? (output as String, replaced, false) : (text, 0, false)
    }

    /// The replacement for one match found by this search (for replacing inside an editor).
    public func replacement(for range: NSRange, in text: String, template: String) -> String {
        guard options.regex else { return template }
        // Transparent bounds: lookbehind and lookahead see the text around the match.
        guard let result = expression.firstMatch(in: text, options: [.withTransparentBounds, .withoutAnchoringBounds], range: range),
              result.range == range else { return template }
        return expression.replacementString(for: result, in: text, offset: 0, template: template)
    }

    // MARK: Helpers

    /// Line breaks in `string[from..<to]` (CRLF counts once, a lone CR counts).
    static func lineBreaks(in string: NSString, from: Int, to: Int) -> Int {
        var count = 0
        var index = from
        while index < to {
            let char = string.character(at: index)
            if char == 0x0A { count += 1 }
            else if char == 0x0D, index + 1 >= string.length || string.character(at: index + 1) != 0x0A { count += 1 }
            index += 1
        }
        return count
    }

    /// The line containing `location`, without its line break.
    static func contentRange(ofLineAt location: Int, in string: NSString) -> NSRange {
        var start = 0, end = 0, contentsEnd = 0
        string.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }
}

// MARK: - Folders

/// File-name patterns like `*.swift, *.md` (empty = every file). A pattern starting with
/// `!` excludes: `*.js, !*.min.js`.
public struct FileNameFilter: Sendable, Equatable {
    public let include: [String]
    public let exclude: [String]

    public init(_ patterns: String) {
        let parts = patterns.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        include = parts.filter { !$0.hasPrefix("!") }
        exclude = parts.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
    }

    public var isEmpty: Bool { include.isEmpty && exclude.isEmpty }

    public func matches(_ fileName: String) -> Bool {
        if exclude.contains(where: { Self.glob($0, fileName) }) { return false }
        return include.isEmpty || include.contains { Self.glob($0, fileName) }
    }

    /// Shell-style wildcard match, case-insensitive (`*`, `?`, `[abc]`).
    static func glob(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern.lowercased(), name.lowercased(), 0) == 0
    }
}

/// Lists the files in a folder tree for searching and quick filtering.
public enum FolderScanner {
    /// Folders that are almost never what you're searching for (and can be huge).
    public static let skippedFolders: Set<String> = [
        ".git", ".svn", ".hg", "node_modules", ".build", "DerivedData", "Pods", ".Trash", "__pycache__", ".venv",
    ]

    /// Every regular file under `root` (hidden files and skipped folders left out), in
    /// folder order, at most `limit`.
    public static func files(in root: URL, filter: FileNameFilter = FileNameFilter(""), limit: Int = 100_000,
                             isCancelled: () -> Bool = { false }) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        // A folder opened through a link (~/work → /Volumes/Data/work) is listed where it
        // points (URL-based listing refuses a link), and the files keep `root`'s path.
        let listed = root.resolvingSymlinksInPath()
        let rebase = listed.standardizedFileURL.path != root.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(
            at: listed, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in enumerator {
            if isCancelled() || found.count >= limit { break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if skippedFolders.contains(url.lastPathComponent) { enumerator.skipDescendants() }
                continue
            }
            // A link to a file counts as that file (a link to a folder isn't followed: loops).
            let isFile = values?.isRegularFile == true || (values?.isSymbolicLink == true &&
                (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true)
            guard isFile, filter.matches(url.lastPathComponent) else { continue }
            found.append(rebase ? root.appendingPathComponent(relativePath(of: url, in: listed)) : url)
        }
        return found
    }

    /// `url`'s path inside `root` ("Sources/App/main.swift").
    public static func relativePath(of url: URL, in root: URL) -> String {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(base.count + 1))
    }
}

// MARK: - Find in Files

/// Matches found in one file.
public struct FileSearchResult: Sendable, Equatable {
    public var url: URL
    public var matches: [TextMatch]
    /// The match list was cut off at the per-file limit.
    public var isTruncated: Bool
}

public struct FileSearchSummary: Sendable, Equatable {
    public var filesSearched = 0
    public var filesWithMatches = 0
    public var matchCount = 0
    /// Binary, unreadable or very large files that were skipped.
    public var filesSkipped = 0
    /// Files where the search took longer than `FileSearcher.timeLimitPerFile` (a slow pattern).
    public var filesTimedOut = 0
    public var wasCancelled = false
    public init() {}
}

/// Searches many files. Pure Foundation, so it can run off the main thread.
public enum FileSearcher {
    /// Files bigger than this are skipped (use large-file mode to search those).
    public static let maxFileSize = 32 * 1024 * 1024
    public static let maxMatchesPerFile = 1_000
    /// A pattern like `(a+)+$` can take minutes on one file; the search moves on after this.
    public static let timeLimitPerFile: Duration = .seconds(3)
    /// Replacing in one file gives up (changing nothing) after this.
    public static let replaceTimeLimit: Duration = .seconds(30)

    /// Searches `files` in order. `overrides` gives text to use instead of the file on disk
    /// (open tabs with unsaved changes). Calls `onResult` for each file with matches.
    public static func search(files: [URL], with search: TextSearch, overrides: [URL: String] = [:],
                              isCancelled: () -> Bool = { false },
                              onResult: (FileSearchResult) -> Void) -> FileSearchSummary {
        var summary = FileSearchSummary()
        for url in files {
            if isCancelled() { summary.wasCancelled = true; break }
            guard let text = overrides[url.standardizedFileURL] ?? read(url) else {
                summary.filesSkipped += 1
                continue
            }
            let deadline = TextSearch.deadline(after: timeLimitPerFile)
            let (matches, stopped) = search.matches(in: text, limit: maxMatchesPerFile + 1) { isCancelled() || deadline() }
            if stopped {
                if isCancelled() { summary.wasCancelled = true; break }
                summary.filesTimedOut += 1
                continue
            }
            summary.filesSearched += 1
            guard !matches.isEmpty else { continue }
            let truncated = matches.count > maxMatchesPerFile
            let kept = truncated ? Array(matches.prefix(maxMatchesPerFile)) : matches
            summary.filesWithMatches += 1
            summary.matchCount += kept.count
            onResult(FileSearchResult(url: url, matches: kept, isTruncated: truncated))
        }
        return summary
    }

    /// The file's text, or nil for binary, unreadable or oversized files.
    public static func read(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileSize,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let decoded = try? TextCodec.decode(data) else { return nil }
        return decoded.text
    }

    /// Replaces in a file's text (for files that aren't open). Returns nil when nothing changed.
    public static func replace(in text: String, with search: TextSearch, template: String) -> (text: String, count: Int)? {
        let result = search.replacingMatches(in: text, with: template, shouldStop: TextSearch.deadline(after: replaceTimeLimit))
        return result.count > 0 ? (result.text, result.count) : nil
    }
}

/// A search kept for later (saved by name, or one of the recent ones): what to find, what to
/// put instead, and the options.
public struct SavedSearch: Codable, Sendable, Equatable {
    public var name: String
    public var query: String
    public var replacement: String
    public var options: SearchOptions

    public init(name: String = "", query: String, replacement: String = "", options: SearchOptions = SearchOptions()) {
        self.name = name
        self.query = query
        self.replacement = replacement
        self.options = options
    }

    /// A recent-searches list with `search` first: no duplicates (same query, replacement
    /// and options), at most `limit`.
    public static func recents(_ list: [SavedSearch], adding search: SavedSearch, limit: Int = 15) -> [SavedSearch] {
        guard !search.query.isEmpty else { return list }
        var unnamed = search
        unnamed.name = ""
        return Array(([unnamed] + list.filter { $0.query != unnamed.query || $0.replacement != unnamed.replacement || $0.options != unnamed.options })
            .prefix(limit))
    }
}
