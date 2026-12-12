import Foundation
import Testing
@testable import NimoCore

@Suite("Editor logic")
struct EditorLogicTests {

    @Test("Matches nested brackets in both directions")
    func brackets() {
        let text = "f(a[1], {b: (c)})" as NSString
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 1) == 16)   // ( → )
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 16) == 1)   // ) → (
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 3) == 5)    // [ → ]
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 8) == 15)   // { → }
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 12) == 14)
    }

    @Test("No match, not a bracket, or out of range → nil")
    func noMatch() {
        let text = "((a)" as NSString
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 0) == nil)
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 2) == nil)
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 99) == nil)
        #expect(BracketMatcher.matchingOffset(in: "" as NSString, bracketAt: 0) == nil)
    }

    @Test("Search limit keeps huge files fast")
    func limit() {
        let text = ("(" + String(repeating: "x", count: 1_000) + ")") as NSString
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 0, limit: 100) == nil)
        #expect(BracketMatcher.matchingOffset(in: text, bracketAt: 0) == 1_001)
    }

    @Test("Go to Line input", arguments: [
        ("120", 120, nil), ("120:8", 120, 8), (" 7 , 3 ", 7, 3), ("1", 1, nil),
    ] as [(String, Int, Int?)])
    func goToLine(input: String, line: Int, column: Int?) {
        let parsed = GoToLineInput.parse(input)
        #expect(parsed?.line == line)
        #expect(parsed?.column == column)
    }

    @Test("Go to Line rejects nonsense", arguments: ["", "abc", "0", "-3", "5:0", "1:2:3", "5:x"])
    func goToLineInvalid(input: String) {
        #expect(GoToLineInput.parse(input) == nil)
    }
}
