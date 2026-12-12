import Testing
@testable import NimoCore

@Suite("Indentation")
struct IndentationTests {

    @Test("Detects 2-space, 4-space and tab indentation")
    func detect() {
        let twoSpaces = "{\n  \"a\": {\n    \"b\": 1\n  }\n}\n"
        #expect(Indentation.detect(in: twoSpaces) == Indentation(usesTabs: false, width: 2))

        let fourSpaces = "def f():\n    if x:\n        return 1\n    return 2\n"
        #expect(Indentation.detect(in: fourSpaces) == Indentation(usesTabs: false, width: 4))

        let tabs = "func a() {\n\tif b {\n\t\tc()\n\t}\n}\n"
        #expect(Indentation.detect(in: tabs)?.usesTabs == true)
    }

    @Test("Too little indented text → no opinion")
    func unknown() {
        #expect(Indentation.detect(in: "plain\ntext\nonly") == nil)
        #expect(Indentation.detect(in: "") == nil)
    }

    @Test("Ignores block-comment style single spaces")
    func blockComment() {
        let text = "/**\n * doc\n * more\n */\nfunc a() {\n    b()\n    c()\n}\n"
        #expect(Indentation.detect(in: text) == Indentation(usesTabs: false, width: 4))
    }

    @Test("Converts tabs ↔ spaces, keeping the visual column")
    func convert() {
        let tabbed = "a\n\tb\n\t\tc\n  \td\n"
        let spaces = Indentation.convertLeadingWhitespace(in: tabbed, to: Indentation(usesTabs: false, width: 4))
        #expect(spaces == "a\n    b\n        c\n    d\n")
        let back = Indentation.convertLeadingWhitespace(in: spaces, to: Indentation(usesTabs: true, width: 4))
        #expect(back == "a\n\tb\n\t\tc\n\td\n")
    }

    @Test("Conversion keeps CRLF line endings and inner whitespace")
    func convertKeepsRest() {
        let text = "\tx = 1\t# comment\r\n\ty\r\n"
        let out = Indentation.convertLeadingWhitespace(in: text, to: Indentation(usesTabs: false, width: 2))
        #expect(out == "  x = 1\t# comment\r\n  y\r\n")
    }

    @Test("Width is clamped and unit is correct")
    func unit() {
        #expect(Indentation(usesTabs: false, width: 0).width == 1)
        #expect(Indentation(usesTabs: false, width: 3).unit == "   ")
        #expect(Indentation(usesTabs: true, width: 8).unit == "\t")
        #expect(Indentation(usesTabs: false, width: 2).label == "Spaces: 2")
    }
}
