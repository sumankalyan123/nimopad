import Foundation
import Testing
@testable import NimoCore

@Suite("LineIndex — line numbers")
struct LineIndexTests {

    @Test("Counts lines for every line-ending style")
    func counts() {
        #expect(LineIndex("").lineCount == 1)
        #expect(LineIndex("one line").lineCount == 1)
        #expect(LineIndex("a\nb\nc").lineCount == 3)
        #expect(LineIndex("a\r\nb\r\nc").lineCount == 3)
        #expect(LineIndex("a\rb\rc").lineCount == 3)
        #expect(LineIndex("trailing\n").lineCount == 2)
        #expect(LineIndex("\n\n\n").lineCount == 4)
    }

    @Test("Maps offsets to lines and back")
    func lookup() {
        let index = LineIndex("ab\r\ncd\nef")   // starts: 0, 4, 7
        #expect(index.lineStarts == [0, 4, 7])
        #expect(index.lineNumber(at: 0) == 1)
        #expect(index.lineNumber(at: 3) == 1)   // the LF of CRLF still belongs to line 1
        #expect(index.lineNumber(at: 4) == 2)
        #expect(index.lineNumber(at: 8) == 3)
        #expect(index.lineNumber(at: 999) == 3)
        #expect(index.startOffset(ofLine: 2) == 4)
        #expect(index.startOffset(ofLine: 0) == 0)    // clamped (T-E03)
        #expect(index.startOffset(ofLine: 99) == 7)   // clamped (T-E03)
    }

    @Test("Emoji and CJK count as UTF-16 units")
    func unicode() {
        let index = LineIndex("👋🏽\n日本")
        #expect(index.lineStarts == [0, ("👋🏽" as NSString).length + 1])
    }

    @Test("CRLF split across the internal read buffer")
    func chunkBoundary() {
        let text = String(repeating: "x", count: 16_383) + "\r\n" + "y"
        let index = LineIndex(text)
        #expect(index.lineCount == 2)
        #expect(index.lineStarts == [0, 16_385])
    }

    @Test("Incremental updates match a full rescan — specific tricky edits")
    func tricky() {
        // (text, edit location, deleted length, inserted text)
        let cases: [(String, Int, Int, String)] = [
            ("a\rb", 2, 0, "\n"),        // CR then LF inserted → becomes CRLF
            ("a\r\nb", 2, 1, ""),        // delete LF of CRLF → lone CR
            ("a\r\nb", 1, 1, ""),        // delete CR of CRLF → lone LF
            ("ab\ncd", 0, 5, ""),        // delete everything
            ("", 0, 0, "x\ny\r\nz\r"),   // insert into empty
            ("a\nb", 1, 0, "\r"),        // CR before LF → CRLF
            ("line1\nline2\nline3", 6, 6, "X"),
        ]
        for (text, location, deleted, inserted) in cases {
            check(text: text, location: location, deleted: deleted, inserted: inserted)
        }
    }

    @Test("Incremental updates match a full rescan — 2,000 random edits")
    func randomized() {
        var rng = SeededRandom(seed: 42)
        let alphabet: [Character] = ["a", "b", "\n", "\r", " ", "é"]
        var text = ""
        var index = LineIndex(text)
        for _ in 0..<2_000 {
            let ns = text as NSString
            let location = Int.random(in: 0...ns.length, using: &rng)
            let deleted = Int.random(in: 0...min(4, ns.length - location), using: &rng)
            let inserted = String((0..<Int.random(in: 0...4, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
            let newText = ns.replacingCharacters(in: NSRange(location: location, length: deleted), with: inserted)
            let insertedLength = (inserted as NSString).length
            index.update(newText as NSString,
                         editedRange: NSRange(location: location, length: insertedLength),
                         changeInLength: insertedLength - deleted)
            text = newText
            #expect(index == LineIndex(text), "after editing to \(text.debugDescription)")
            if index != LineIndex(text) { return }
        }
    }

    private func check(text: String, location: Int, deleted: Int, inserted: String) {
        var index = LineIndex(text)
        let newText = (text as NSString).replacingCharacters(in: NSRange(location: location, length: deleted), with: inserted)
        let insertedLength = (inserted as NSString).length
        index.update(newText as NSString, editedRange: NSRange(location: location, length: insertedLength),
                     changeInLength: insertedLength - deleted)
        #expect(index == LineIndex(newText), "\(text.debugDescription) → \(newText.debugDescription)")
    }
}

/// Small deterministic random generator, so failures are reproducible.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
