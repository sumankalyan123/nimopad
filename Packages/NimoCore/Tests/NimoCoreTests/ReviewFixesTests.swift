import Foundation
import Testing
@testable import NimoCore

/// Bugs found by the code review and readiness audit of 2026-12-14 (0.1.5).
@Suite("Review fixes — large files, cursors, JSON, diff, encodings")
struct ReviewFixesTests {
    private func write(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-review-\(UUID().uuidString).txt")
        try Data(bytes).write(to: url)
        return url
    }

    // MARK: Large files

    @Test("Copying a whole line (maxLength .max) doesn't overflow")
    func wholeLine() throws {
        let url = try write(Array("first line\r\nsecond\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.line(0, maxLength: .max) == "first line")
        #expect(file.line(1, maxLength: .max) == "second")
    }

    @Test("A UTF-8 character cut at the 256 KB sample edge still reads as UTF-8")
    func sampleEdge() throws {
        var bytes = [UInt8](repeating: 0x61, count: 262_142)
        bytes += Array("😀\nhello 🌍 мир\n".utf8)   // the emoji straddles byte 262,144
        let url = try write(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.encoding == .utf8)
        #expect(file.line(1) == "hello 🌍 мир")
    }

    @Test("A file shortened by another program reads short instead of crashing")
    func shrunk() throws {
        var text = ""
        for i in 0..<200_000 { text += "line \(i) with some text\n" }
        let url = try write(Array(text.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 100)   // like `> app.log` or log rotation
        try handle.close()
        file.buildIndex()
        #expect(file.isIndexed)
        #expect(file.line(0) == "line 0 with some text")
        #expect(file.line(3_000) == "")
        _ = file.find("line 199999", from: 0)
        _ = file.find("missing", from: 4_000_000, forward: false)
        _ = file.line(10, maxLength: .max)
    }

    @Test("A deleted file still reads (the tab keeps showing it)")
    func deleted() throws {
        let url = try write(Array("one\ntwo\n".utf8))
        let file = try LargeTextFile(url: url, indexNow: true)
        try FileManager.default.removeItem(at: url)
        #expect(file.line(1) == "two")
    }

    @Test("Lines are read the same through the block cache, across block edges and long lines")
    func blocks() throws {
        var lines: [String] = []
        for i in 0..<20_000 { lines.append(String(repeating: "x", count: i % 97) + "#\(i)") }
        lines.insert(String(repeating: "L", count: 700_000), at: 5)   // spans several blocks
        let url = try write(Array((lines.joined(separator: "\n") + "\n").utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.lineCount == lines.count)
        for index in [0, 4, 5, 6, 63, 64, 65, 127, 128, 9_999, 20_000] {
            #expect(file.line(index, maxLength: .max) == lines[index])
        }
        #expect(file.line(5).count == 20_002)   // cut at 20,000 + " …"
        let hit = try #require(file.find("#19999", from: 0))
        #expect(hit.line == 20_000)
        #expect(file.find("#19999", from: hit.byteOffset, forward: false)?.line == 20_000)
    }

    @Test("Long-line check counts CR-only line breaks")
    func longestLine() {
        #expect(LargeTextFile.longestLineLength(in: Data("ab\rcde\rf".utf8)) == 3)
        #expect(LargeTextFile.longestLineLength(in: Data("ab\r\ncdef\n".utf8)) == 4)
        #expect(LargeTextFile.longestLineLength(in: Data("abc".utf8)) == 3)
    }

    @Test("A half character at the end of a sample is dropped, a whole one kept")
    func utf8Tail() {
        let emoji = Array("😀".utf8)
        #expect(TextCodec.droppingIncompleteUTF8Tail(Data([0x61] + emoji.prefix(2))) == Data([0x61]))
        #expect(TextCodec.droppingIncompleteUTF8Tail(Data([0x61] + emoji)) == Data([0x61] + emoji))
        #expect(TextCodec.droppingIncompleteUTF8Tail(Data("abc".utf8)) == Data("abc".utf8))
    }

    // MARK: Editing

    @Test("A caret at the start of a selection merges into it (no double typing)")
    func caretAtSelectionStart() {
        let merged = MultiCursor.normalize([NSRange(location: 5, length: 3), NSRange(location: 5, length: 0)])
        #expect(merged == [NSRange(location: 5, length: 3)])
        let atEnd = MultiCursor.normalize([NSRange(location: 5, length: 3), NSRange(location: 8, length: 0)])
        #expect(atEnd == [NSRange(location: 5, length: 3)])
    }

    @Test("Select All Occurrences stops at its limit")
    func occurrencesLimit() {
        let text = String(repeating: "a ", count: 100) as NSString
        #expect(MultiCursor.allOccurrences(of: "a", in: text, limit: 10).count == 10)
        #expect(MultiCursor.allOccurrences(of: "a", in: text).count == 100)
    }

    // MARK: Text tools

    @Test("Base64 wrapped over several lines decodes")
    func wrappedBase64() throws {
        let original = String(repeating: "Nimopad wraps base64 at 76 characters. ", count: 6)
        let encoded = Data(original.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        #expect(encoded.contains("\r\n"))
        #expect(try TextTools.base64Decode(encoded) == original)
        #expect(try TextTools.base64Decode("  aGk=\n") == "hi")
    }

    @Test("HTML Unescape handles &apos; and numeric entities, in one pass")
    func htmlEntities() {
        #expect(TextTools.htmlUnescape("&apos;&#123;&#x1F600;&#X41;") == "'{😀A")
        #expect(TextTools.htmlUnescape("&amp;lt; &lt;b&gt;") == "&lt; <b>")
        #expect(TextTools.htmlUnescape("a & b &unknown; &#0; &") == "a & b &unknown; &#0; &")
    }

    @Test("JSON nested deeper than 256 levels is refused, not formatted")
    func jsonDepth() throws {
        let fine = String(repeating: "[", count: 250) + String(repeating: "]", count: 250)
        #expect(try TextTools.formatJSON(fine, pretty: false) == fine)
        let deep = String(repeating: "[", count: 9_999) + String(repeating: "]", count: 9_999)
        #expect(throws: TextToolError.self) { try TextTools.formatJSON(deep, pretty: true) }
        do {
            _ = try TextTools.formatJSON(deep, pretty: true)
        } catch let error as TextToolError {
            #expect(error.localizedDescription.contains("256"))
        }
    }

    @Test("JSON whose indentation would explode is refused")
    func jsonBlowUp() {
        // 250 levels, then 40,000 values each indented by 500 spaces: over 20 MB.
        let inner = Array(repeating: "0", count: 40_000).joined(separator: ",")
        let text = String(repeating: "[", count: 250) + inner + String(repeating: "]", count: 250)
        #expect(throws: TextToolError.self) { try TextTools.formatJSON(text, pretty: true) }
        #expect((try? TextTools.formatJSON(text, pretty: false)) != nil, "minifying is fine")
    }

    @Test("JSON error lines count CR-only and CRLF line breaks")
    func jsonErrorLine() {
        #expect(TextTools.lineNumber(atByte: 7, in: "{\r\"a\":\r") == 3)
        #expect(TextTools.lineNumber(atByte: 8, in: "{\r\n\"a\":\r\nx") == 3)
        #expect(TextTools.lineNumber(atByte: 0, in: "x") == 1)
    }

    // MARK: Compare and colouring

    @Test("Word diff of a huge single line is quick and marks the changed part")
    func longLineWordDiff() {
        let left = (0..<15_000).map { "alpha_\($0)" }.joined(separator: " ")
        let right = (0..<15_000).map { "beta_\($0)" }.joined(separator: " ")
        let clock = ContinuousClock()
        var changes: (left: [NSRange], right: [NSRange]) = ([], [])
        let elapsed = clock.measure { changes = LineDiff.wordChanges(left, right) }
        #expect(elapsed < budget(.seconds(2)))
        #expect(!changes.left.isEmpty && !changes.right.isEmpty)

        let result = LineDiff.compare(left, right, workLimit: LineDiff.interactiveWorkLimit)
        #expect(result?.rows.count == 1)
    }

    @Test("When the word budget runs out, the line is marked from first to last difference")
    func changedSpan() {
        var budget = 0
        let (l, r) = LineDiff.wordChanges("let a = 1;", "let b = 1;", budget: &budget, isCancelled: { false })
        #expect(l == [NSRange(location: 4, length: 1)])
        #expect(r == [NSRange(location: 4, length: 1)])
        // Small lines still get the word-level result.
        #expect(LineDiff.wordChanges("one two three", "one 2 three").left == [NSRange(location: 4, length: 3)])
    }

    @Test("The colouring cache doesn't lex lines it won't colour")
    func longLineLexing() {
        let long = "/*" + String(repeating: "x", count: 30_000)
        let text = (long + "\nvar a = 1;\n") as NSString
        let lines = LineIndex(text)
        let lexer = Lexer(language: .javascript)
        var cache = SyntaxStateCache()
        #expect(cache.state(atLine: 1, lexer: lexer, text: text, lines: lines, maxLineLength: 20_000) == .normal)
        var full = SyntaxStateCache()
        #expect(full.state(atLine: 1, lexer: lexer, text: text, lines: lines) != .normal)
    }

    // MARK: Find in Files

    @Test("Links to files are searched; links to folders aren't followed")
    func symlinkedFiles() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-links-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let target = base.appendingPathComponent("outside.txt")
        try Data("hello".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        try Data("x".utf8).write(to: root.appendingPathComponent("plain.txt"))
        let names = FolderScanner.files(in: root).map(\.lastPathComponent).sorted()
        #expect(names == ["link.txt", "plain.txt"])
    }

    @Test("Replace still counts and skips empty matches after dropping the extra scan")
    func replaceCount() throws {
        let search = try TextSearch(query: "o", options: .init())
        #expect(search.replacingMatches(in: "foo boo", with: "0") == ("f00 b00", 4))
        let none = try TextSearch(query: "z", options: .init())
        #expect(none.replacingMatches(in: "foo", with: "0") == ("foo", 0))
    }
}
