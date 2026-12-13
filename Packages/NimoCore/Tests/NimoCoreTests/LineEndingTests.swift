import Testing
@testable import NimoCore

@Suite("LineEnding")
struct LineEndingTests {

    @Test("Detects the dominant line ending", arguments: [
        ("a\nb\nc", LineEnding.lf),
        ("a\r\nb\r\nc", LineEnding.crlf),
        ("a\rb\rc", LineEnding.cr),
        ("a\r\nb\r\nc\nd", LineEnding.crlf),   // mixed, CRLF wins
        ("a\nb\r\n", LineEnding.lf),           // tie → LF
        ("trailing CR\r", LineEnding.cr),
    ])
    func detect(text: String, expected: LineEnding) {
        #expect(LineEnding.detect(in: text) == expected)
    }

    @Test("No line breaks → nil")
    func detectNone() {
        #expect(LineEnding.detect(in: "") == nil)
        #expect(LineEnding.detect(in: "single line") == nil)
    }

    @Test("Normalize converts every style", arguments: LineEnding.allCases)
    func normalize(target: LineEnding) {
        let mixed = "one\ntwo\r\nthree\rfour"
        let e = target.characters
        #expect(target.normalize(mixed) == "one\(e)two\(e)three\(e)four")
    }

    @Test("Normalize keeps text without line breaks and Unicode intact")
    func normalizeUnicode() {
        let text = "Grüße 👋🏽 日本語"
        #expect(LineEnding.lf.normalize(text) == text)
    }

    @Test("Round trip: normalize then detect")
    func roundTrip() {
        for target in LineEnding.allCases {
            let out = target.normalize("a\nb\r\nc\rd")
            #expect(LineEnding.detect(in: out) == target)
        }
    }

    @Test("Mixed line endings are recognised")
    func mixed() {
        #expect(!LineEnding.isMixed("a\nb\nc"))
        #expect(!LineEnding.isMixed("a\r\nb\r\n"))
        #expect(!LineEnding.isMixed("a\rb\r"))
        #expect(!LineEnding.isMixed("no breaks"))
        #expect(LineEnding.isMixed("a\r\nb\nc"))
        #expect(LineEnding.isMixed("a\rb\nc"))
        #expect(LineEnding.isMixed("a\r\nb\r"))
    }
}
