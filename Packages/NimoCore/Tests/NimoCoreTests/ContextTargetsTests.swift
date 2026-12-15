import Foundation
import Testing
@testable import NimoCore

@Suite("Right-click targets")
struct ContextTargetsTests {
    func target(_ text: String, at marker: String) -> ClickTarget? {
        let index = (text as NSString).range(of: marker).location
        return ClickTarget.at(index, in: text as NSString)
    }

    @Test("Web links under the click")
    func links() {
        #expect(target("see https://nimopad.app/docs for more", at: "nimopad") == .link(URL(string: "https://nimopad.app/docs")!))
        #expect(target("mail me@example.com today", at: "example") == .link(URL(string: "mailto:me@example.com")!))
        #expect(target("plain words here", at: "words") == nil)
    }

    @Test("File paths, with a line number after them")
    func paths() {
        #expect(target("open src/app.py now", at: "app") == .path("src/app.py", line: nil))
        #expect(target("Error at Sources/main.swift:42:7: boom", at: "main") == .path("Sources/main.swift", line: 42))
        #expect(target("(see ./README.md).", at: "README") == .path("./README.md", line: nil))
        #expect(target("log is at /var/log/system.log", at: "system") == .path("/var/log/system.log", line: nil))
        #expect(target("config: ~/notes/todo.txt,", at: "todo") == .path("~/notes/todo.txt", line: nil))
        #expect(target("app.py", at: "app") == .path("app.py", line: nil), "a file name alone")
        #expect(target("version 1.5 is out", at: "1.5") == nil, "a number isn't a path")
        #expect(target("hello world", at: "hello") == nil, "a word isn't a path")
        #expect(target("x", at: "x") == nil)
        #expect(ClickTarget.at(0, in: "") == nil)
    }

    @Test("Lines like this: numbers, times and ids may differ")
    func similarLines() throws {
        let line = "2026-12-15 07:39:22.481 ERROR [api] Timeout after 3000ms (request 8f3a9c21) on db-3"
        let pattern = SimilarLines.pattern(for: line)
        let regex = try NSRegularExpression(pattern: pattern)
        func matches(_ s: String) -> Bool { regex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
        #expect(matches(line))
        #expect(matches("2026-12-16 11:02:05.007 ERROR [api] Timeout after 15ms (request 77aa00bc11) on db-12"))
        #expect(!matches("2026-12-15 07:39:22.481 ERROR [api] Connected (request 8f3a9c21) on db-3"))
        #expect(!matches("2026-12-15 07:39:22.481 WARN [api] Timeout after 3000ms (request 8f3a9c21) on db-3"))
        let literal = try NSRegularExpression(pattern: SimilarLines.pattern(for: "a.b (c) [d]"))
        func literalMatches(_ s: String) -> Bool { literal.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
        #expect(literalMatches("a.b (c) [d]"))
        #expect(!literalMatches("axb (c) [d]"), "the rest is taken literally")
        #expect(SimilarLines.pattern(for: "deadbeef") == "deadbeef", "a word made of hex letters stays")
    }
}
