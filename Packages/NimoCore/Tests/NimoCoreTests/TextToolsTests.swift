import Foundation
import Testing
@testable import NimoCore

@Suite("Text tools")
struct TextToolsTests {
    private func run(_ id: String, _ input: String) throws -> String {
        try #require(TextTool.with(id: id)).transform(input)
    }

    @Test("Format and minify JSON")
    func json() throws {
        let formatted = try run("json.format", "{\"b\":1,\"a\":[true,null]}")
        #expect(formatted.contains("\"b\": 1"))
        #expect(formatted.contains("\n"))
        #expect(try run("json.minify", formatted) == "{\"b\":1,\"a\":[true,null]}")
        let sorted = try run("json.sortKeys", "{\"b\":1,\"a\":2}")
        #expect(sorted.range(of: "\"a\"")!.lowerBound < sorted.range(of: "\"b\"")!.lowerBound)
        #expect(try run("json.minify", "{\"url\":\"https://x.com/a\"}") == "{\"url\":\"https://x.com/a\"}", "slashes are not escaped")
    }

    @Test("Formatting leaves string values alone, even ones containing \" : ")
    func jsonStringsUntouched() throws {
        let formatted = try run("json.format", #"{"a": "x\" : y", "list": ["p\" : q"], "b": {"c": 1}}"#)
        #expect(formatted.contains(#""a": "x\" : y""#), "the key gets \": \" but the value keeps its spaces")
        #expect(formatted.contains(#""p\" : q""#), "array strings are left alone")
        #expect(formatted.contains(#""c": 1"#), "nested keys are tidied too")
        // Round trip: the data is exactly the same.
        let original = try JSONSerialization.jsonObject(with: Data(#"{"a": "x\" : y", "list": ["p\" : q"], "b": {"c": 1}}"#.utf8)) as! NSDictionary
        let again = try JSONSerialization.jsonObject(with: Data(formatted.utf8)) as! NSDictionary
        #expect(original == again)
    }

    // T-T03: invalid JSON → error with a line number, text unchanged.
    @Test("Invalid JSON reports where")
    func invalidJSON() {
        #expect(throws: TextToolError.self) { try run("json.format", "{\n  \"a\": 1,\n  oops\n}") }
        do { _ = try run("json.format", "{\n  \"a\": 1,\n  oops\n}") } catch let error as TextToolError {
            #expect(error.message.contains("line"))
        } catch {}
    }

    // T-T01
    @Test("Natural sort, reverse, unique, empty lines — keeping CRLF and trailing newline")
    func lines() throws {
        #expect(try run("lines.sort", "file10\nfile2\nfile1\n") == "file1\nfile2\nfile10\n")
        #expect(try run("lines.sortDesc", "a\nc\nb") == "c\nb\na")
        #expect(try run("lines.reverse", "1\r\n2\r\n3\r\n") == "3\r\n2\r\n1\r\n")
        // T-T02: first occurrence kept, order preserved.
        #expect(try run("lines.unique", "b\na\nb\nc\na") == "b\na\nc")
        #expect(try run("lines.removeEmpty", "a\n\n  \nb\n") == "a\nb\n")
        #expect(try run("lines.trimTrailing", "a  \nb\t\n") == "a\nb\n")
        #expect(try run("lines.join", "one\n  two\n\nthree") == "one two three")
        #expect(try run("lines.number", "x\ny") == "1. x\n2. y")
    }

    // T-T05
    @Test("Identifier case conversions round-trip")
    func cases() throws {
        #expect(try run("case.snake", "userAccountID") == "user_account_id")
        #expect(try run("case.camel", "user_account_id") == "userAccountId")
        #expect(try run("case.kebab", "UserAccount") == "user-account")
        #expect(try run("case.camel", "  max-retry-count") == "  maxRetryCount", "indentation kept")
        #expect(try run("case.upper", "abc") == "ABC")
        #expect(try run("case.title", "hello world") == "Hello World")
    }

    // T-T04
    @Test("Base64 round trip, including Unicode and base64url")
    func base64() throws {
        for text in ["", "hello", "Grüße 👋", String(repeating: "x", count: 1000)] {
            #expect(try run("decode.base64", try run("encode.base64", text)) == text)
        }
        #expect(try run("decode.base64", "aGk") == "hi", "missing padding is fine")
        #expect(throws: TextToolError.self) { try run("decode.base64", "!!!") }
    }

    @Test("URL and HTML encoding")
    func encodings() throws {
        #expect(try run("encode.url", "a b&c=d") == "a%20b%26c%3Dd")
        #expect(try run("decode.url", "a%20b%26c") == "a b&c")
        #expect(try run("encode.html", "<a href=\"x\">&</a>") == "&lt;a href=&quot;x&quot;&gt;&amp;&lt;/a&gt;")
        #expect(try run("decode.html", "&lt;b&gt; &amp;amp;") == "<b> &amp;")
    }

    @Test("Hashes")
    func hashes() throws {
        #expect(try run("hash.md5", "abc") == "900150983cd24fb0d6963f7d28e17f72")
        #expect(try run("hash.sha1", "abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(try run("hash.sha256", "abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // T-T06-ish: timestamps both ways.
    @Test("Unix timestamps ↔ dates")
    func time() throws {
        #expect(try run("time.fromUnix", "0") == "1970-01-01T00:00:00Z")
        #expect(try run("time.fromUnix", "1765536000000") == "2025-12-12T10:40:00Z", "milliseconds detected")
        #expect(try run("time.toUnix", "1970-01-01T00:01:00Z") == "60")
        #expect(throws: TextToolError.self) { try run("time.toUnix", "yesterday") }
    }

    @Test("Every tool has a unique id")
    func registry() {
        #expect(Set(TextTool.all.map(\.id)).count == TextTool.all.count)
        #expect(TextTool.all.count >= 25)
    }

    @Test("Any valid JSON formats (huge numbers too); invalid JSON is refused")
    func jsonValidity() throws {
        #expect(try run("json.minify", #"{"e" : 1e400, "big": [-0.5E-999]}"#) == #"{"e":1e400,"big":[-0.5E-999]}"#)
        #expect(try run("json.minify", #"["\u00e9\n\/", true, null, false, 0, -0]"#) == #"["\u00e9\n\/",true,null,false,0,-0]"#)
        for bad in [#"[01]"#, #"[1.]"#, #"[.5]"#, #"[1e]"#, #"[+1]"#, #"["\x"]"#, #"["\u12"]"#, "[1,]", #"{"a":1,}"#,
                    "[NaN]", "[tru]", #"{"a" 1}"#, "[1] 2", "[\"tab\tinside\"]"] {
            #expect(throws: TextToolError.self, "should refuse \(bad)") { try run("json.format", bad) }
        }
    }

    @Test("Format JSON only re-indents: key order, numbers and duplicate keys are kept")
    func jsonKeepsContent() throws {
        let input = #"{"zeta":1,"alpha":2,"mid":{"y":1,"x":2},"price":19.90,"id":12345678901234567890,"dup":1,"dup":2,"e":1.5E+3,"s":"a\/b \u00e9","empty":{},"list":[]}"#
        let formatted = try run("json.format", input)
        #expect(formatted == """
        {
          "zeta": 1,
          "alpha": 2,
          "mid": {
            "y": 1,
            "x": 2
          },
          "price": 19.90,
          "id": 12345678901234567890,
          "dup": 1,
          "dup": 2,
          "e": 1.5E+3,
          "s": "a\\/b \\u00e9",
          "empty": {},
          "list": []
        }
        """)
        #expect(try run("json.minify", formatted) == input, "minify gives back exactly the original")
        let sorted = try run("json.sortKeys", input)
        #expect(sorted.contains("\"price\": 19.90"), "sorting keys doesn't rewrite numbers")
        #expect(sorted.range(of: "\"alpha\"")!.lowerBound < sorted.range(of: "\"zeta\"")!.lowerBound)
        #expect(sorted.components(separatedBy: "\"dup\"").count == 3, "both duplicate keys stay")
    }

}

@Suite("XML formatting")
struct XMLFormattingTests {
    private func run(_ id: String, _ text: String) throws -> String {
        try TextTool.with(id: id)!.transform(text)
    }

    @Test("Format XML indents tags and keeps everything else as written")
    func formats() throws {
        let input = #"<?xml version="1.0"?><!-- people --><people><person id='1' name="Ada &amp; co"><name>Ada</name><tags/></person><note><![CDATA[a < b]]></note></people>"#
        let expected = """
        <?xml version="1.0"?>
        <!-- people -->
        <people>
          <person id='1' name="Ada &amp; co">
            <name>Ada</name>
            <tags/>
          </person>
          <note><![CDATA[a < b]]></note>
        </people>
        """
        #expect(try run("xml.format", input) == expected)
        // Formatting again changes nothing; minifying takes the indentation back out.
        #expect(try run("xml.format", expected) == expected)
        #expect(try run("xml.minify", expected) == #"<?xml version="1.0"?><!-- people --><people><person id='1' name="Ada &amp; co"><name>Ada</name><tags/></person><note><![CDATA[a < b]]></note></people>"#)
    }

    @Test("Text mixed in with tags, and xml:space=preserve, are left alone")
    func keepsMixedContent() throws {
        let input = "<doc><p>Hello <b>you</b>,  there</p><pre xml:space=\"preserve\">  <x/>\n  kept</pre></doc>"
        #expect(try run("xml.format", input) == "<doc>\n  <p>Hello <b>you</b>,  there</p>\n  <pre xml:space=\"preserve\">  <x/>\n  kept</pre>\n</doc>")
    }

    @Test("A '>' inside an attribute value, a DOCTYPE with a subset, and a fragment")
    func trickyBits() throws {
        let input = "<!DOCTYPE a [<!ENTITY e \"x\">]><a b=\"1 > 0\"><c/></a><a2/>"
        #expect(try run("xml.format", input) == "<!DOCTYPE a [<!ENTITY e \"x\">]>\n<a b=\"1 > 0\">\n  <c/>\n</a>\n<a2/>")
    }

    @Test("Broken XML is refused with the line it's on")
    func refusesBrokenXML() {
        #expect(throws: TextToolError("This isn't valid XML (line 3): </b> doesn't match <c>.")) {
            try run("xml.format", "<a>\n<b>\n<c></b>\n</a>")
        }
        #expect(throws: TextToolError("This isn't valid XML (line 2): <b> is never closed.")) {
            try run("xml.format", "<a>\n<b>")
        }
        #expect(throws: TextToolError("This isn't valid XML (line 1): </x> has no opening tag.")) {
            try run("xml.format", "</x>")
        }
        #expect(throws: TextToolError("There is no XML to format.")) { try run("xml.minify", "  \n") }
    }

    @Test("A trailing line break stays")
    func trailingBreak() throws {
        #expect(try run("xml.format", "<a><b/></a>\n") == "<a>\n  <b/>\n</a>\n")
    }
}
