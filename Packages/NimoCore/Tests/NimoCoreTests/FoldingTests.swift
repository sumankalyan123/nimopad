import Foundation
import Testing
@testable import NimoCore

@Suite("Code folding")
struct FoldingTests {
    private func regions(_ text: String, _ id: String) throws -> [FoldRegion] {
        Folding.regions(in: text, language: try #require(Language.with(id: id)))
    }
    private func pairs(_ text: String, _ id: String) throws -> [[Int]] {
        try regions(text, id).map { [$0.startLine, $0.endLine] }
    }

    @Test("Braces fold their inside; the closing line stays; strings and comments don't count")
    func braces() throws {
        let swift = """
        struct A {
            func b() {
                let s = "{ not a block"
                // } nor this
                print(s)
            }
        }
        """
        #expect(try pairs(swift, "swift") == [[1, 6], [2, 5]])
    }

    @Test("JSON objects and arrays")
    func json() throws {
        let json = "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {}\n}"
        #expect(try pairs(json, "json") == [[1, 6], [2, 4]])
    }

    @Test("Python and YAML fold by indentation; trailing blank lines stay out")
    func indentation() throws {
        let python = "def a():\n    x = 1\n\n    if x:\n        y = 2\n\n\ndef b():\n    pass\n"
        #expect(try pairs(python, "python") == [[1, 5], [4, 5], [8, 9]])
        let yaml = "server:\n  port: 80\n  tls:\n    on: true\nname: x\n"
        #expect(try pairs(yaml, "yaml") == [[1, 4], [3, 4]])
    }

    @Test("HTML tags, void elements, embedded CSS and JavaScript, comments")
    func html() throws {
        let html = """
        <html>
        <head>
          <meta charset="utf-8">
          <style>
            body {
              margin: 0;
            }
          </style>
        </head>
        <!-- a
          comment
        -->
        <body><br>
          <p>hi</p>
        </body>
        </html>
        """
        let found = try pairs(html, "html")
        #expect(found.contains([1, 15]), "html")
        #expect(found.contains([2, 8]), "head")
        #expect(found.contains([4, 7]), "style")
        #expect(found.contains([5, 6]), "the CSS rule inside <style>")
        #expect(found.contains([10, 11]), "the comment")
        #expect(found.contains([13, 14]), "body (the <br> doesn't confuse it)")
    }

    @Test("XML keeps tag names as written")
    func xml() throws {
        let xml = "<a>\n  <B>\n    <c/>\n  </B>\n</a>"
        #expect(try pairs(xml, "xml") == [[1, 4], [2, 3]])
    }

    @Test("Markdown: sections by heading level, and fenced code")
    func markdown() throws {
        let md = """
        # Title
        intro
        ## One
        text
        ```
        code
        ```
        ## Two
        more

        # Next
        end
        """
        #expect(try pairs(md, "markdown") == [[1, 9], [3, 7], [5, 7], [8, 9], [11, 12]])
    }

    @Test("Multi-line comments fold; plain text folds by indentation")
    func commentsAndPlain() throws {
        let c = "/*\n * docs\n * more\n */\nint x;"
        #expect(try pairs(c, "c") == [[1, 3]])
        let plain = "Shopping\n  milk\n  eggs\nDone"
        #expect(try pairs(plain, "plain") == [[1, 3]])
    }

    @Test("A huge text still folds, by indentation")
    func huge() throws {
        let block = "group {\n    item\n}\n"
        let text = String(repeating: block, count: Folding.lexingLimit / block.utf16.count + 10)
        let found = try regions(text, "swift")
        #expect(found.first == FoldRegion(startLine: 1, endLine: 2))
    }
}
