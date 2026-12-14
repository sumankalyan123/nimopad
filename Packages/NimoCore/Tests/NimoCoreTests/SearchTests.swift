import Foundation
import Testing
@testable import NimoCore

@Suite("Search — find, whole word, regex, replace")
struct SearchTests {
    @Test("A slow pattern like (a+)+$ stops at its time limit instead of running for minutes")
    func slowPatternStops() throws {
        let search = try TextSearch(query: "(a+)+$", options: SearchOptions(regex: true))
        let text = String(repeating: "a", count: 40) + "b"
        let clock = ContinuousClock()
        var result: (ranges: [NSRange], stopped: Bool) = ([], false)
        let elapsed = clock.measure {
            result = search.ranges(in: text, shouldStop: TextSearch.deadline(after: .milliseconds(200)))
        }
        #expect(result.stopped)
        #expect(elapsed < budget(.seconds(2)))
        let replaced = search.replacingMatches(in: text, with: "x", shouldStop: TextSearch.deadline(after: .milliseconds(200)))
        #expect(replaced.stopped && replaced.count == 0 && replaced.text == text, "nothing is changed")
        let fast = try TextSearch(query: "a+b", options: SearchOptions(regex: true))
        #expect(fast.ranges(in: text, shouldStop: TextSearch.deadline(after: .seconds(1))) == ([NSRange(location: 0, length: 41)], false))
    }

    @Test("Plain search is case-insensitive by default and finds every match")
    func plain() throws {
        let search = try TextSearch(query: "error")
        let text = "Error one\nno problem\nanother ERROR and error\n"
        let matches = search.matches(in: text)
        #expect(matches.map(\.line) == [1, 3, 3])
        #expect(matches.map(\.column) == [1, 9, 19])
        #expect(matches[0].lineText == "Error one")
        #expect((matches[1].lineText as NSString).substring(with: matches[1].rangeInLine) == "ERROR")
    }

    @Test("Case-sensitive and whole-word options")
    func options() throws {
        let text = "cat Cat concat cat_food cat"
        #expect(try TextSearch(query: "cat", options: .init(caseSensitive: true)).ranges(in: text).count == 4)
        #expect(try TextSearch(query: "cat", options: .init(wholeWord: true)).ranges(in: text).count == 3)
        #expect(try TextSearch(query: "cat", options: .init(caseSensitive: true, wholeWord: true)).ranges(in: text).count == 2)
    }

    @Test("Special characters are literal unless regex is on")
    func literal() throws {
        let text = "a.b axb (x) a.b"
        #expect(try TextSearch(query: "a.b").ranges(in: text).count == 2)
        #expect(try TextSearch(query: "a.b", options: .init(regex: true)).ranges(in: text).count == 3)
        #expect(try TextSearch(query: "(x)").ranges(in: text).count == 1)
    }

    @Test("Bad regex and empty query are reported")
    func errors() {
        #expect(throws: SearchError.self) { try TextSearch(query: "(unclosed", options: .init(regex: true)) }
        #expect(throws: SearchError.emptyQuery) { try TextSearch(query: "") }
    }

    @Test("Line numbers with CRLF, CR and emoji")
    func lineNumbers() throws {
        let text = "one\r\ntwo 😀 x\rthree x\nx"
        let matches = try TextSearch(query: "x").matches(in: text)
        #expect(matches.map(\.line) == [2, 3, 4])
        #expect(matches[0].column == 8, "the emoji counts as 2 UTF-16 units, like NSTextView")
    }

    @Test("Long lines are shortened around the match")
    func longLines() throws {
        let text = String(repeating: "a", count: 1_000) + "NEEDLE" + String(repeating: "b", count: 1_000)
        let match = try #require(try TextSearch(query: "needle").matches(in: text).first)
        #expect(match.lineText.hasPrefix("…"))
        #expect((match.lineText as NSString).length <= TextSearch.maxLinePreview + 1)
        #expect((match.lineText as NSString).substring(with: match.rangeInLine) == "NEEDLE")
    }

    @Test("Replace: literal text, regex groups, and $ kept literally in plain mode")
    func replace() throws {
        let plain = try TextSearch(query: "cost").replacingMatches(in: "cost Cost", with: "$5")
        #expect(plain.text == "$5 $5" && plain.count == 2)
        let regex = try TextSearch(query: #"(\w+)@(\w+)"#, options: .init(regex: true))
            .replacingMatches(in: "ann@home bob@work", with: "$2:$1")
        #expect(regex.text == "home:ann work:bob")
        let search = try TextSearch(query: #"(\d+)"#, options: .init(regex: true))
        let range = search.ranges(in: "item 42")[0]
        #expect(search.replacement(for: range, in: "item 42", template: "#$1") == "#42")
    }

    @Test("File name filters")
    func filters() {
        let filter = FileNameFilter("*.swift, *.md")
        #expect(filter.matches("main.swift") && filter.matches("README.MD"))
        #expect(!filter.matches("app.js"))
        #expect(FileNameFilter("").matches("anything"))
        let js = FileNameFilter("*.js !*.min.js")
        #expect(js.matches("app.js") && !js.matches("app.min.js"))
    }

    @Test("Folder scan skips hidden files, .git and node_modules; search reads text files only")
    func folders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        for dir in ["src", ".git", "node_modules/pkg", "docs"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try "let token = 1\nprint(token)\n".write(to: root.appendingPathComponent("src/a.swift"), atomically: true, encoding: .utf8)
        try "no match here".write(to: root.appendingPathComponent("src/b.swift"), atomically: true, encoding: .utf8)
        try "token in docs".write(to: root.appendingPathComponent("docs/notes.md"), atomically: true, encoding: .utf8)
        try "token".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        try "token".write(to: root.appendingPathComponent("node_modules/pkg/i.js"), atomically: true, encoding: .utf8)
        try "token".write(to: root.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0x74, 0x6F, 0x6B, 0x65, 0x6E]).write(to: root.appendingPathComponent("src/image.png"))

        let files = FolderScanner.files(in: root)
        let names = Set(files.map(\.lastPathComponent))
        #expect(names == ["a.swift", "b.swift", "notes.md", "image.png"])
        #expect(FolderScanner.relativePath(of: root.appendingPathComponent("src/a.swift"), in: root) == "src/a.swift")
        #expect(FolderScanner.files(in: root, filter: FileNameFilter("*.md")).map(\.lastPathComponent) == ["notes.md"])

        var results: [FileSearchResult] = []
        let summary = FileSearcher.search(files: files, with: try TextSearch(query: "token")) { results.append($0) }
        #expect(summary.filesWithMatches == 2)
        #expect(summary.matchCount == 3)
        #expect(summary.filesSkipped == 1, "the binary image is skipped")
        #expect(Set(results.map(\.url.lastPathComponent)) == ["a.swift", "notes.md"])

        // Unsaved text of an open tab is searched instead of the file on disk.
        let b = root.appendingPathComponent("src/b.swift").standardizedFileURL
        var withOverride: [FileSearchResult] = []
        _ = FileSearcher.search(files: [b], with: try TextSearch(query: "token"), overrides: [b: "token token"]) { withOverride.append($0) }
        #expect(withOverride.first?.matches.count == 2)
    }

    @Test("Search can be cancelled")
    func cancel() throws {
        let urls = (0..<5).map { URL(fileURLWithPath: "/nonexistent/\($0)") }
        let summary = FileSearcher.search(files: urls, with: try TextSearch(query: "x"), isCancelled: { true }) { _ in }
        #expect(summary.wasCancelled && summary.filesSearched == 0)
    }
}

@Suite("Compare — line and word diff")
struct DiffTests {
    @Test("Identical texts")
    func identical() {
        let result = LineDiff.compare("a\nb\n", "a\nb\n")
        #expect(result.isIdentical)
        #expect(result.rows.count == 2 && result.rows.allSatisfy { $0.kind == .same })
    }

    @Test("Added, removed and changed lines line up side by side")
    func rows() {
        let left = "one\ntwo\nthree\nfour\n"
        let right = "one\n2\nthree\nthree and a half\nfour\nfive\n"
        let result = LineDiff.compare(left, right)
        #expect(result.rows.map(\.kind) == [.same, .changed, .same, .added, .same, .added])
        #expect(result.rows[1].left == 1 && result.rows[1].right == 1)
        #expect(result.rows[3].left == nil && result.rows[3].right == 3)
        #expect(result.hunks == [1..<2, 3..<4, 5..<6])
        #expect(result.addedCount == 2 && result.changedCount == 1 && result.removedCount == 0)
    }

    @Test("Removed lines and empty sides")
    func removed() {
        let result = LineDiff.compare("a\nb\nc", "a\nc")
        #expect(result.rows.map(\.kind) == [.same, .removed, .same])
        #expect(LineDiff.compare("", "x\ny").rows.map(\.kind) == [.added, .added])
        #expect(LineDiff.compare("x", "").rows.map(\.kind) == [.removed])
        #expect(LineDiff.compare("", "").rows.isEmpty)
    }

    @Test("Word diff marks only the changed words")
    func words() {
        let (l, r) = LineDiff.wordChanges("let total = price * 2", "let total = cost * 3")
        let left = "let total = price * 2" as NSString, right = "let total = cost * 3" as NSString
        #expect(l.map { left.substring(with: $0) } == ["price", "2"])
        #expect(r.map { right.substring(with: $0) } == ["cost", "3"])
    }

    @Test("CRLF and LF compare equal; whitespace can be ignored")
    func lineEndingsAndWhitespace() {
        #expect(LineDiff.compare("a\r\nb\r\n", "a\nb\n").isIdentical)
        #expect(!LineDiff.compare("if  x {", "if x {").isIdentical)
        #expect(LineDiff.compare("if  x {", "if x {", options: .init(ignoreWhitespace: true)).isIdentical)
    }
}

@Suite("Myers diff with a work limit")
struct MyersDiffTests {
    /// Small random sequences: the diff must be minimal (same size as Swift's own) and
    /// consistent (what's left unchanged is the same on both sides).
    @Test("Minimal and consistent on 2,000 random cases")
    func randomCases() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let a = (0..<Int.random(in: 0...30, using: &generator)).map { _ in Int.random(in: 0...5, using: &generator) }
            var b = a
            for _ in 0..<Int.random(in: 0...8, using: &generator) {
                switch Int.random(in: 0...2, using: &generator) {
                case 0 where !b.isEmpty: b.remove(at: Int.random(in: 0..<b.count, using: &generator))
                case 1: b.insert(Int.random(in: 0...5, using: &generator), at: Int.random(in: 0...b.count, using: &generator))
                default: if !b.isEmpty { b[Int.random(in: 0..<b.count, using: &generator)] = Int.random(in: 0...5, using: &generator) }
                }
            }
            let (removed, inserted) = try MyersDiff.run(a, b, stepLimit: .max)
            let kept = a.enumerated().filter { !removed[$0.offset] }.map(\.element)
            let keptB = b.enumerated().filter { !inserted[$0.offset] }.map(\.element)
            #expect(kept == keptB, "unchanged lines line up: \(a) → \(b)")
            let edits = removed.filter { $0 }.count + inserted.filter { $0 }.count
            #expect(edits == b.difference(from: a).count, "minimal: \(a) → \(b)")
        }
    }

    @Test("Reordered lines can't slip past the limit")
    func reorderedHitsTheLimit() {
        let lines = (0..<5_000).map { "line \($0)" }
        let shuffled = lines.reversed().joined(separator: "\n")
        #expect(LineDiff.compare(lines.joined(separator: "\n"), shuffled, workLimit: 1_000_000) == nil)
        #expect(LineDiff.compare(lines.joined(separator: "\n"), shuffled, workLimit: .max) != nil)
    }

    @Test("Cancelling stops it")
    func cancel() {
        let a = (0..<20_000).map { "a\($0)" }.joined(separator: "\n")
        let b = (0..<20_000).map { "a\(($0 * 7) % 20_000)" }.joined(separator: "\n")
        #expect(LineDiff.compare(a, b, workLimit: .max, isCancelled: { true }) == nil)
    }
}

@Suite("Multiple cursors")
struct MultiCursorTests {
    @Test("Normalize sorts, removes duplicates and merges overlaps")
    func normalize() {
        let ranges = [NSRange(location: 9, length: 0), NSRange(location: 1, length: 3), NSRange(location: 2, length: 4),
                      NSRange(location: 9, length: 0), NSRange(location: 5, length: 0)]
        #expect(MultiCursor.normalize(ranges) == [NSRange(location: 1, length: 5), NSRange(location: 9, length: 0)])
    }

    @Test("Typing at three carets")
    func typing() {
        let text = "a\nb\nc"
        let carets = [NSRange(location: 0, length: 0), NSRange(location: 2, length: 0), NSRange(location: 4, length: 0)]
        let result = MultiCursor.replace(in: text, ranges: carets, with: ["- ", "- ", "- "])
        #expect(result.text == "- a\n- b\n- c")
        #expect(result.carets.map(\.location) == [2, 6, 10])
    }

    @Test("Replacing selections of different lengths moves later carets correctly")
    func replacing() {
        let text = "foo bar foo"
        let ranges = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
        let result = MultiCursor.replace(in: text, ranges: ranges, with: ["x", "x"])
        #expect(result.text == "x bar x")
        #expect(result.carets.map(\.location) == [1, 7])
    }

    @Test("Backspace and Delete at several carets, emoji-safe")
    func deleting() {
        let text = "a😀b\ncd" as NSString
        let back = MultiCursor.rangesToDeleteBackward([NSRange(location: 3, length: 0), NSRange(location: 0, length: 0),
                                                       NSRange(location: 6, length: 0)], in: text)
        #expect(back == [NSRange(location: 0, length: 0), NSRange(location: 1, length: 2), NSRange(location: 5, length: 1)])
        let forward = MultiCursor.rangesToDeleteForward([NSRange(location: 1, length: 0), NSRange(location: 7, length: 0)], in: text)
        #expect(forward == [NSRange(location: 1, length: 2), NSRange(location: 7, length: 0)])
    }

    @Test("⌘D finds the next occurrence, wrapping and skipping selected ones")
    func nextOccurrence() {
        let text = "item one, item two, item three" as NSString
        let first = NSRange(location: 0, length: 4)
        let second = MultiCursor.nextOccurrence(of: "item", in: text, after: 4, excluding: [first])
        #expect(second == NSRange(location: 10, length: 4))
        let third = MultiCursor.nextOccurrence(of: "item", in: text, after: 30, excluding: [first, second!])
        #expect(third == NSRange(location: 20, length: 4), "wraps to the start and skips taken ones")
        #expect(MultiCursor.nextOccurrence(of: "item", in: text, after: 0, excluding: [first, second!, third!]) == nil)
        #expect(MultiCursor.allOccurrences(of: "ITEM", in: text, caseSensitive: false).count == 3)
        #expect(MultiCursor.wordRange(at: 7, in: text) == NSRange(location: 5, length: 3))
    }

    @Test("Cursor above/below keeps the column, clamped to shorter lines")
    func aboveBelow() {
        let text = "long line\nab\nanother line\n" as NSString
        #expect(MultiCursor.caret(movedFrom: 7, lines: 1, in: text) == 12, "clamped to the end of 'ab'")
        #expect(MultiCursor.caret(movedFrom: 11, lines: 1, in: text) == 14)
        #expect(MultiCursor.caret(movedFrom: 11, lines: -1, in: text) == 1)
        #expect(MultiCursor.caret(movedFrom: 3, lines: -1, in: text) == nil, "first line")
        #expect(MultiCursor.caret(movedFrom: 15, lines: 1, in: text) == 26, "the empty last line")
        #expect(MultiCursor.caret(movedFrom: 26, lines: 1, in: text) == nil)
        #expect(MultiCursor.caret(movedFrom: 1, lines: 1, in: "no break" as NSString) == nil)
    }
}

@Suite("Large files")
struct LargeTextFileTests {
    private func write(_ text: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-large-\(UUID().uuidString).txt")
        try text.data(using: encoding)!.write(to: url)
        return url
    }

    @Test("Indexes lines (LF, CRLF, no final break) and reads any line")
    func lines() throws {
        var text = ""
        for i in 0..<1_000 { text += "line \(i)\(i % 2 == 0 ? "\r\n" : "\n")" }
        text += "last"
        let url = try write(text)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.isIndexed)
        #expect(file.lineCount == 1_001)
        #expect(file.line(0) == "line 0")
        #expect(file.line(63) == "line 63" && file.line(64) == "line 64" && file.line(129) == "line 129")
        #expect(file.line(1_000) == "last")
        #expect(file.line(1_001) == "")
        #expect(file.lineIndex(forByteOffset: 0) == 0)
        let offset = try #require(file.byteRange(ofLine: 500)).lowerBound
        #expect(file.lineIndex(forByteOffset: offset) == 500)
        #expect(file.lineIndex(forByteOffset: offset + 3) == 500)
    }

    @Test("A final line break doesn't add an empty line; empty file has none")
    func edges() throws {
        let a = try write("a\nb\n"), empty = try write("")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: empty) }
        #expect(try LargeTextFile(url: a, indexNow: true).lineCount == 2)
        #expect(try LargeTextFile(url: empty, indexNow: true).lineCount == 0)
    }

    @Test("Finds text forward and backward, wrapping, any case; reports the line")
    func find() throws {
        let url = try write("alpha\nbeta ERROR one\ngamma\nerror two\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        let first = try #require(file.find("error", from: 0))
        #expect(first.line == 1)
        #expect(file.characterRange(of: first) == NSRange(location: 5, length: 5))
        let second = try #require(file.find("error", from: first.byteOffset + 1))
        #expect(second.line == 3)
        #expect(file.find("error", from: second.byteOffset + 1)?.line == 1, "wraps around")
        #expect(file.find("ERROR", from: 0, caseSensitive: true)?.line == 1)
        #expect(file.find("error", from: second.byteOffset, forward: false)?.line == 1)
        #expect(file.find("missing", from: 0) == nil)
    }

    @Test("UTF-8 text with accents and emoji decodes per line; BOM skipped")
    func unicode() throws {
        let url = try write("\u{FEFF}café ☕️\nnaïve 😀\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.line(0) == "café ☕️" && file.line(1) == "naïve 😀")
        let hit = try #require(file.find("😀", from: 0))
        #expect(file.characterRange(of: hit) == NSRange(location: 6, length: 2))
    }

    @Test("Binary and UTF-16 files are refused")
    func refused() throws {
        let binary = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-bin-\(UUID().uuidString)")
        try Data([0, 1, 2, 3, 0, 0, 0xFF, 0x00]).write(to: binary)
        let utf16 = try write("hello\nworld\n", encoding: .utf16LittleEndian)
        defer { try? FileManager.default.removeItem(at: binary); try? FileManager.default.removeItem(at: utf16) }
        #expect(throws: LargeFileError.binary) { try LargeTextFile(url: binary) }
        #expect(throws: LargeFileError.self) { try LargeTextFile(url: utf16) }
    }

    @Test("Indexing a 200,000-line file is quick and exact")
    func manyLines() throws {
        let text = (0..<200_000).map { "row \($0) with some text" }.joined(separator: "\n")
        let url = try write(text)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.lineCount == 200_000)
        #expect(file.line(199_999) == "row 199999 with some text")
        #expect(file.line(123_456) == "row 123456 with some text")
    }

    @Test("Case-insensitive find in a page-sized file never reads past the end")
    func findAtPageBoundary() throws {
        let page = Int(getpagesize())
        var bytes = [UInt8](repeating: 0x61, count: page * 4)          // "aaaa…", exactly 4 pages
        for i in Swift.stride(from: 79, to: bytes.count, by: 80) { bytes[i] = 0x0A }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-aligned-\(UUID().uuidString).log")
        try Data(bytes).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.find("aQ", from: 0, forward: true, caseSensitive: false) == nil)   // used to crash
        #expect(file.find("aQ", from: page * 4, forward: false, caseSensitive: false) == nil)
        #expect(file.find("AA", from: 0, forward: true, caseSensitive: false)?.byteOffset == 0)
    }

}

@Suite("Folder scanning")
struct FolderScannerTests {
    @Test("Folders opened through a link are scanned, keeping the link's path")
    func scanThroughLink() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base.appendingPathComponent("real/sub"), withIntermediateDirectories: true)
        try "x".write(to: base.appendingPathComponent("real/sub/a.txt"), atomically: true, encoding: .utf8)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("real"))
        let files = FolderScanner.files(in: link)
        #expect(files.map { FolderScanner.relativePath(of: $0, in: link) } == ["sub/a.txt"])
        #expect(files.first?.path.hasPrefix(link.path) == true)
    }
}

@Suite("Saved and recent searches")
struct SavedSearchTests {
    @Test("Recent searches: newest first, no duplicates, limited")
    func recents() throws {
        var list: [SavedSearch] = []
        list = SavedSearch.recents(list, adding: SavedSearch(query: "a"))
        list = SavedSearch.recents(list, adding: SavedSearch(query: "b", replacement: "c"))
        list = SavedSearch.recents(list, adding: SavedSearch(query: "a"))
        #expect(list.map(\.query) == ["a", "b"])
        list = SavedSearch.recents(list, adding: SavedSearch(query: "a", options: SearchOptions(regex: true)))
        #expect(list.count == 3, "other options: another search")
        list = SavedSearch.recents(list, adding: SavedSearch(query: ""))
        #expect(list.count == 3, "empty searches aren't kept")
        for n in 0..<30 { list = SavedSearch.recents(list, adding: SavedSearch(query: "q\(n)")) }
        #expect(list.count == 15 && list.first?.query == "q29")
        let data = try JSONEncoder().encode(list)
        #expect(try JSONDecoder().decode([SavedSearch].self, from: data) == list)
    }
}
