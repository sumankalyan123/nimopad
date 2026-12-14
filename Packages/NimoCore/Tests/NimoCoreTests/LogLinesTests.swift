import Foundation
import Testing
@testable import NimoCore

@Suite("Logs — levels, times, growing files, filtering")
struct LogLinesTests {
    @Test("Levels are found near the start of a line")
    func levels() {
        #expect(LogLine.level(in: "2026-12-14 10:00:01 ERROR db: timeout")?.level == .error)
        #expect(LogLine.level(in: "[warn] disk 91% full")?.level == .warning)
        #expect(LogLine.level(in: "level=info msg=started")?.level == .info)
        #expect(LogLine.level(in: "Dec 14 10:00:01 host kernel: FATAL oops")?.level == .error)
        #expect(LogLine.level(in: "DEBUG cache hit")?.level == .debug)
        #expect(LogLine.level(in: "ERRORS are words: errorless")?.level == nil, "only whole words")
        #expect(LogLine.level(in: "just text") == nil)
        let found = LogLine.level(in: "x WARNING y")
        #expect(found?.range == NSRange(location: 2, length: 7))
    }

    @Test("Times in common log formats")
    func times() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let expected = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 11, second: 12)))
        #expect(LogLine.date(in: "2026-12-14T10:11:12Z start", calendar: utc) == expected)
        #expect(LogLine.date(in: "2026-12-14 10:11:12,000 INFO", calendar: utc) == expected)
        #expect(LogLine.date(in: "2026-12-14T12:11:12+02:00 x", calendar: utc) == expected)
        #expect(LogLine.date(in: #"1.2.3.4 - - [14/Dec/2026:10:11:12 +0000] "GET /""#, calendar: utc) == expected)
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 20)))
        #expect(LogLine.date(in: "Dec 14 10:11:12 host sshd[1]: ok", calendar: utc, now: now) == expected)
        let january = try #require(utc.date(from: DateComponents(year: 2027, month: 1, day: 2)))
        #expect(LogLine.date(in: "Dec 14 10:11:12 host", calendar: utc, now: january) == expected, "last year's December")
        #expect(LogLine.date(in: "1797243072 event") == Date(timeIntervalSince1970: 1_797_243_072))
        #expect(LogLine.date(in: "1797243072000 event") == Date(timeIntervalSince1970: 1_797_243_072))
        #expect(LogLine.date(in: "no time here") == nil)
        let fraction = LogLine.date(in: "2026-12-14T10:11:12.250Z", calendar: utc)
        #expect(fraction.map { abs($0.timeIntervalSince(expected) - 0.25) < 0.001 } == true)
    }

    @Test("Jump to time finds the first line at or after it")
    func jump() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let lines = (0..<1000).map { i in
            i % 7 == 3 ? "  continued stack line" : String(format: "2026-12-14 %02d:%02d:00 INFO tick %d", i / 60, i % 60, i)
        }
        let target = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 5, minute: 30)))
        let found = LogLine.firstLine(atOrAfter: target, lineCount: lines.count, calendar: utc) { lines[$0] }
        #expect(found == 330)
        let early = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 13)))
        #expect(LogLine.firstLine(atOrAfter: early, lineCount: lines.count, calendar: utc) { lines[$0] } == 0)
        let late = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15)))
        #expect(LogLine.firstLine(atOrAfter: late, lineCount: lines.count, calendar: utc) { lines[$0] } == 999)
    }

    private func temporaryFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-log-\(UUID().uuidString).log")
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    @Test("A growing file: new lines are read and counted, including after a cut-off line")
    func growing() throws {
        let url = try temporaryFile("one\ntwo\n")
        let file = try LargeTextFile(url: url, indexNow: true)
        #expect(file.lineCount == 2)
        #expect(file.extend() == .unchanged)
        try append("three\nfour", to: url)            // the last line isn't finished yet
        #expect(file.extend() == .grew(from: 8))
        file.buildIndex()
        #expect(file.lineCount == 4)
        #expect(file.line(2) == "three")
        #expect(file.line(3) == "four")
        try append(" more\nfive\n", to: url)
        _ = file.extend()
        file.buildIndex()
        #expect((0..<file.lineCount).map { file.line($0) } == ["one", "two", "three", "four more", "five"])
        // Replaced by another file (saved atomically, or rotated by renaming).
        let replaced = try LargeTextFile(url: url, indexNow: true)
        try "one\ntwo\nthree\nfour more\nfive\nsix\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(replaced.extend() == .shrank)
        // Emptied: the file starts again.
        let emptied = try LargeTextFile(url: url, indexNow: true)
        try "new\n".write(to: url, atomically: false, encoding: .utf8)
        #expect(emptied.extend() == .shrank)

        let empty = try temporaryFile("")
        let grows = try LargeTextFile(url: empty, indexNow: true)
        #expect(grows.lineCount == 0)
        try append("first\n", to: empty)
        _ = grows.extend()
        grows.buildIndex()
        #expect(grows.lineCount == 1 && grows.line(0) == "first")
    }

    @Test("Many lines past the index stride keep the right line starts after growing")
    func growingPastStride() throws {
        let url = try temporaryFile((0..<130).map { "line \($0)\n" }.joined())
        let file = try LargeTextFile(url: url, indexNow: true)
        try append((130..<300).map { "line \($0)\n" }.joined(), to: url)
        _ = file.extend()
        file.buildIndex()
        #expect(file.lineCount == 300)
        for i in [0, 63, 64, 127, 128, 129, 130, 191, 192, 255, 256, 299] { #expect(file.line(i) == "line \(i)", "line \(i)") }
    }

    @Test("Filtering finds matching lines, plain or as a pattern")
    func filtering() throws {
        let text = (0..<500).map { $0 % 10 == 0 ? "ERROR item \($0)" : "info item \($0)" }.joined(separator: "\n")
        let file = try LargeTextFile(url: try temporaryFile(text), indexNow: true)
        let plain = file.lines(matching: "error", options: SearchOptions())
        #expect(plain == Array(stride(from: 0, to: 500, by: 10)))
        #expect(file.lines(matching: "ERROR", options: SearchOptions(caseSensitive: true), from: 250) == Array(stride(from: 250, to: 500, by: 10)))
        let pattern = file.lines(matching: #"item \d*5$"#, options: SearchOptions(regex: true))
        #expect(pattern == Array(stride(from: 5, to: 500, by: 10)))
        #expect(file.lines(matching: "nothing", options: SearchOptions()) == [])
        #expect(file.lines(matching: "item", options: SearchOptions(), limit: 3) == [0, 1, 2])
    }

    @Test("A line filter maps rows to lines both ways, showing or hiding the matches")
    func filterMapping() {
        let matches = [1, 2, 5, 9]
        let only = LineFilter(matches: matches, hides: false)
        #expect(only.rowCount(lineCount: 10) == 4)
        #expect((0..<4).map { only.line(forRow: $0, lineCount: 10) } == [1, 2, 5, 9])
        #expect(only.line(forRow: 4, lineCount: 10) == nil)
        #expect(only.row(forLine: 5) == 2)
        #expect(only.row(forLine: 6) == 3, "a hidden line: the next row")
        let hiding = LineFilter(matches: matches, hides: true)
        #expect(hiding.rowCount(lineCount: 10) == 6)
        #expect((0..<6).map { hiding.line(forRow: $0, lineCount: 10) } == [0, 3, 4, 6, 7, 8])
        #expect(hiding.line(forRow: 6, lineCount: 10) == nil)
        for line in [0, 3, 4, 6, 7, 8] { #expect(hiding.line(forRow: hiding.row(forLine: line), lineCount: 10) == line) }
        #expect(hiding.row(forLine: 5) == 3, "hidden: the next shown row")
        #expect(LineFilter(matches: [], hides: true).line(forRow: 3, lineCount: 10) == 3)
    }
}
