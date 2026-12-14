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

@Suite("Column editing and macros")
struct ColumnAndMacroTests {
    @Test("Number sequences: start, step, padding, hexadecimal, negatives")
    func numbers() {
        #expect(NumberSequence.make(count: 4, start: 1, step: 1) == ["1", "2", "3", "4"])
        #expect(NumberSequence.make(count: 3, start: 10, step: 5, width: 3) == ["010", "015", "020"])
        #expect(NumberSequence.make(count: 3, start: 2, step: -2) == ["2", "0", "-2"])
        #expect(NumberSequence.make(count: 3, start: 9, step: 1, width: 2, hex: true) == ["09", "0A", "0B"])
        #expect(NumberSequence.make(count: 0, start: 1, step: 1).isEmpty)
        #expect(NumberSequence.make(count: 2, start: Int.max, step: 1) == [String(Int.max), "0"], "no crash on overflow")
    }

    @Test("Macros merge typing, keep commands in order, and round-trip as JSON")
    func macros() throws {
        var macro = Macro(name: "quote")
        macro.append(.insert("\""))
        macro.append(.command("moveToEndOfLine:"))
        macro.append(.insert("\""))
        macro.append(.insert(","))
        macro.append(.find(query: "x", caseSensitive: false, wholeWord: false, regex: true, forward: true))
        macro.append(.action("tool:", tag: 3, object: "sort.lines"))
        #expect(macro.steps.count == 5)
        #expect(macro.steps[2] == .insert("\","))
        let data = try JSONEncoder().encode(macro)
        #expect(try JSONDecoder().decode(Macro.self, from: data) == macro)
    }
}
