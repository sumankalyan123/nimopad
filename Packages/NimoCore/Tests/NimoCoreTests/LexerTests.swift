import Foundation
import Testing
@testable import NimoCore

@Suite("Syntax colouring")
struct LexerTests {

    /// Lexes every line of `text` and returns (token text, kind) pairs in order.
    private func lex(_ text: String, _ language: Language) -> [(String, TokenKind)] {
        let ns = text as NSString
        let lines = LineIndex(ns)
        let lexer = Lexer(language: language)
        var state = LexState.normal
        var result: [(String, TokenKind)] = []
        for line in 0..<lines.lineCount {
            let range = SyntaxStateCache.contentRange(ofLine: line, text: ns, lines: lines)
            let (tokens, end) = lexer.tokenize(ns, line: range, state: state)
            for token in tokens { result.append((ns.substring(with: NSRange(location: token.location, length: token.length)), token.kind)) }
            state = end
        }
        return result
    }

    private func kind(of word: String, in tokens: [(String, TokenKind)]) -> TokenKind? {
        tokens.first { $0.0 == word }?.1
    }

    @Test("Python: keywords, strings, comments, numbers, decorators, functions")
    func python() {
        let t = lex("@app.route\ndef greet(name):\n    # say hi\n    return f\"hi {name}\" * 3\n", .python)
        #expect(kind(of: "@app.route", in: t) == .attribute)
        #expect(kind(of: "def", in: t) == .keyword)
        #expect(kind(of: "greet", in: t) == .function)
        #expect(kind(of: "# say hi", in: t) == .comment)
        #expect(kind(of: "return", in: t) == .keyword)
        #expect(kind(of: "\"hi {name}\"", in: t) == .string)
        #expect(kind(of: "3", in: t) == .number)
    }

    @Test("Python triple-quoted string spans lines")
    func pythonDocstring() {
        let t = lex("x = \"\"\"line one\nline two\"\"\"\ny = 1", .python)
        #expect(t.contains { $0.0 == "\"\"\"line one" && $0.1 == .string })
        #expect(t.contains { $0.0 == "line two\"\"\"" && $0.1 == .string })
        #expect(kind(of: "1", in: t) == .number)
    }

    @Test("SQL is case-insensitive and handles '' escapes and -- comments")
    func sql() {
        let t = lex("SELECT name, COUNT(*) FROM users WHERE note = 'it''s' -- comment\nselect 1;", .sql)
        #expect(kind(of: "SELECT", in: t) == .keyword)
        #expect(kind(of: "select", in: t) == .keyword)
        #expect(kind(of: "FROM", in: t) == .keyword)
        #expect(kind(of: "'it''s'", in: t) == .string)
        #expect(kind(of: "-- comment", in: t) == .comment)
        #expect(kind(of: "COUNT", in: t) == .function)
    }

    @Test("JSON: keys are properties, values are strings, true/null constants")
    func json() {
        let t = lex("{\"name\": \"nimo\", \"port\": 8080, \"debug\": true, \"x\": null}", .json)
        #expect(kind(of: "\"name\"", in: t) == .property)
        #expect(kind(of: "\"nimo\"", in: t) == .string)
        #expect(kind(of: "8080", in: t) == .number)
        #expect(kind(of: "true", in: t) == .constant)
        #expect(kind(of: "null", in: t) == .constant)
    }

    @Test("C-style block comment spans lines; code after it is coloured")
    func blockComment() {
        let t = lex("let a = 1 /* start\nmiddle\nend */ let b = \"s\"", .javascript)
        #expect(t.filter { $0.1 == .comment }.map(\.0) == ["/* start", "middle", "end */"])
        #expect(t.filter { $0.0 == "let" }.count == 2)
        #expect(kind(of: "\"s\"", in: t) == .string)
    }

    @Test("Escaped quotes don't end a string")
    func escapes() {
        let t = lex("s = \"a \\\" b\" + c", .javascript)
        #expect(kind(of: "\"a \\\" b\"", in: t) == .string)
    }

    @Test("Swift: types, constants, attributes")
    func swift() {
        let t = lex("@MainActor final class View: NSView { let x: Int = nil }", .swift)
        #expect(kind(of: "@MainActor", in: t) == .attribute)
        #expect(kind(of: "class", in: t) == .keyword)
        #expect(kind(of: "NSView", in: t) == .type)
        #expect(kind(of: "Int", in: t) == .type)
        #expect(kind(of: "nil", in: t) == .constant)
    }

    @Test("Shell variables and comments")
    func shell() {
        let t = lex("echo \"$HOME\" ${PATH} $1 # note", .shell)
        #expect(kind(of: "echo", in: t) == .keyword)
        #expect(kind(of: "${PATH}", in: t) == .variable)
        #expect(kind(of: "$1", in: t) == .variable)
        #expect(kind(of: "# note", in: t) == .comment)
    }

    @Test("YAML keys, values, comments, list items")
    func yaml() {
        let t = lex("name: nimopad # app\nversion: 1.4\nenabled: true\nitems:\n  - \"one\"\n", .yaml)
        #expect(kind(of: "name", in: t) == .property)
        #expect(kind(of: "# app", in: t) == .comment)
        #expect(kind(of: "1.4", in: t) == .number)
        #expect(kind(of: "true", in: t) == .constant)
        #expect(kind(of: "\"one\"", in: t) == .string)
    }

    @Test("INI / TOML sections and keys")
    func ini() {
        let t = lex("[server]\nport = 8080\nname = \"x\"\n; comment", .toml)
        #expect(kind(of: "[server]", in: t) == .type)
        #expect(kind(of: "port", in: t) == .property)
        #expect(kind(of: "8080", in: t) == .number)
        #expect(kind(of: "; comment", in: t) == .comment)
    }

    @Test("HTML tags, attributes, strings, comments across lines")
    func html() {
        let t = lex("<div class=\"box\">hi &amp; bye</div>\n<!-- a\nb -->", .html)
        #expect(kind(of: "<div", in: t) == .tag)
        #expect(kind(of: "class", in: t) == .attribute)
        #expect(kind(of: "\"box\"", in: t) == .string)
        #expect(kind(of: "&amp;", in: t) == .constant)
        #expect(kind(of: "</div", in: t) == .tag)
        #expect(t.filter { $0.1 == .comment }.map(\.0) == ["<!-- a", "b -->"])
    }

    @Test("CSS properties, numbers with units, hex colours")
    func css() {
        let t = lex(".box {\n  color: #0B7D69;\n  margin: 10px;\n}\n/* c */", .css)
        #expect(kind(of: "color", in: t) == .property)
        #expect(kind(of: "#0B7D69", in: t) == .number)
        #expect(kind(of: "10px", in: t) == .number)
        #expect(kind(of: "/* c */", in: t) == .comment)
        // Inside a comment that spans lines, "name: value;" is still comment text.
        let inComment = lex("/* notes\n  color: red;\n*/\na { color: blue; }", .css)
        #expect(kind(of: "  color: red;", in: inComment) == .comment)
        #expect(inComment.filter { $0.1 == .property }.count == 1, "only the rule after the comment has a property")
    }

    @Test("Markdown: headings, code fences, inline styles, links")
    func markdown() {
        let t = lex("# Title\nSome **bold** and *em* and `code` [link](http://x)\n```\nlet x = 1\n```\n- item", .markdown)
        #expect(kind(of: "# Title", in: t) == .heading)
        #expect(kind(of: "**bold**", in: t) == .strong)
        #expect(kind(of: "*em*", in: t) == .emphasis)
        #expect(kind(of: "`code`", in: t) == .code)
        #expect(kind(of: "[link](http://x)", in: t) == .link)
        #expect(kind(of: "let x = 1", in: t) == .code)
        #expect(kind(of: "-", in: t) == .punctuation)
    }

    @Test("Logs: levels, timestamps, IPs")
    func logs() {
        let t = lex("2026-12-12 09:14:05.126 ERROR timeout from 10.0.4.22\n2026-12-12 09:14:07 WARN cache", .log)
        #expect(kind(of: "ERROR", in: t) == .error)
        #expect(kind(of: "WARN", in: t) == .warning)
        #expect(kind(of: "2026-12-12 09:14:05.126", in: t) == .comment)
        #expect(kind(of: "10.0.4.22", in: t) == .number)
    }

    @Test("Diff lines")
    func diff() {
        let t = lex("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", .diff)
        #expect(t.map(\.1) == [.meta, .meta, .heading, .removed, .added])
    }

    @Test("Plain text has no tokens")
    func plain() {
        #expect(lex("def select from", .plain).isEmpty)
    }

    @Test("Language detection by name, extension, shebang and content", arguments: [
        ("query.sql", "", "sql"), ("app.py", "", "python"), ("main.tsx", "", "typescript"),
        ("Dockerfile", "", "dockerfile"), ("Makefile", "", "makefile"), (".zshrc", "", "shell"),
        ("README.md", "", "markdown"), ("server.log", "", "log"), ("notes.txt", "", "plain"),
        ("script", "#!/usr/bin/env python3\nprint(1)", "python"), ("run", "#!/bin/bash\necho", "shell"),
        ("data", "{\"a\": 1}", "json"), ("page", "<!DOCTYPE html><html>", "html"),
        ("untitled", "just some text", "plain"),
    ] as [(String, String, String)])
    func detection(name: String, content: String, expected: String) {
        #expect(Language.detect(fileName: name, content: content).id == expected)
    }

    @Test("State cache matches lexing from the top, and recovers after edits")
    func cache() {
        let text = "a /* one\ntwo\nthree */ b\nc" as NSString
        let lines = LineIndex(text)
        let lexer = Lexer(language: .javascript)
        var cache = SyntaxStateCache()
        #expect(cache.state(atLine: 1, lexer: lexer, text: text, lines: lines) == .blockComment(0))
        #expect(cache.state(atLine: 3, lexer: lexer, text: text, lines: lines) == .normal)

        let edited = "a // one\ntwo\nthree */ b\nc" as NSString
        cache.invalidate(afterLine: 0)
        #expect(cache.state(atLine: 1, lexer: lexer, text: edited, lines: LineIndex(edited)) == .normal)
    }

    @Test("Every language has a unique id and a name")
    func registry() {
        #expect(Set(Language.all.map(\.id)).count == Language.all.count)
        #expect(Language.all.allSatisfy { !$0.name.isEmpty })
        #expect(Language.all.count >= 30)
    }

    @Test("Lexing a 50,000-line file is fast")
    func performance() {
        let line = "    let value = compute(\"text\", 42) // comment\n"
        let text = String(repeating: line, count: 50_000) as NSString
        let lines = LineIndex(text)
        var cache = SyntaxStateCache()
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = cache.state(atLine: 49_999, lexer: Lexer(language: .javascript), text: text, lines: lines)
        }
        #expect(elapsed < budget(.seconds(2)), "took \(elapsed)")
    }

    @Test("HTML: CSS inside <style> and JavaScript inside <script> are coloured as such")
    func htmlEmbedsCSSAndJavaScript() throws {
        let html = try #require(Language.with(id: "html"))
        let page = """
        <html><head>
        <style type="text/css">
          body { color: #ff0000; }
          /* a comment
             over two lines */
        </style>
        <script>const answer = 42; // done
        let s = "</p>";</script>
        <p class="x">const</p>
        </head></html>
        """
        let t = lex(page, html)
        #expect(kind(of: "color", in: t) == .property, "CSS property")
        #expect(kind(of: "#ff0000", in: t) == .number, "CSS colour")
        #expect(t.contains { $0.0.hasPrefix("/* a comment") && $0.1 == .comment })
        #expect(t.contains { $0.0.hasSuffix("two lines */") && $0.1 == .comment }, "a comment over lines")
        #expect(kind(of: "const", in: t) == .keyword, "JavaScript keyword")
        #expect(kind(of: "42", in: t) == .number)
        #expect(kind(of: "// done", in: t) == .comment)
        #expect(kind(of: "\"</p>\"", in: t) == .string)
        // After </script>, back to HTML: the tag and attribute are coloured, plain text isn't.
        #expect(t.contains { $0.0 == "</script" && $0.1 == .tag })
        #expect(kind(of: "class", in: t) == .attribute)
        #expect(t.filter { $0.0 == "const" }.count == 1, "the word in <p> stays text")
    }

    @Test("HTML: CSS inside style=\"…\" attributes")
    func styleAttribute() throws {
        let html = try #require(Language.with(id: "html"))
        let t = lex("<div id=\"x\" style=\"width: 1200px; height: 576px\"></div>", html)
        #expect(kind(of: "width", in: t) == .property)
        #expect(kind(of: "height", in: t) == .property)
        #expect(kind(of: "1200px", in: t) == .number)
        #expect(kind(of: "\"x\"", in: t) == .string, "other attributes stay strings")
        #expect(t.contains { $0.0 == "></div" || $0.0 == "</div" })
    }

    @Test("XML has no <style> or <script> magic; <script/> and <STYLE> are handled")
    func embeddedEdges() throws {
        let xml = try #require(Language.with(id: "xml"))
        let x = lex("<script>const a = 1;</script>", xml)
        #expect(kind(of: "const", in: x) == nil)
        let html = try #require(Language.with(id: "html"))
        let selfClosing = lex("<script src=\"a.js\"/><p>let</p>", html)
        #expect(kind(of: "let", in: selfClosing) == nil, "nothing embedded after <script … />")
        let upper = lex("<STYLE>a { margin: 0 }</STYLE><b>x</b>", html)
        #expect(kind(of: "margin", in: upper) == .property)
        #expect(upper.contains { $0.0 == "<b" && $0.1 == .tag })
    }
}
