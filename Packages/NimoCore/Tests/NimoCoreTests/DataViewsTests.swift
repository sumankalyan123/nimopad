import Foundation
import Testing
@testable import NimoCore

@Suite("CSV and JSON views")
struct DataViewsTests {
    @Test("CSV: quotes, doubled quotes, line breaks in fields, CRLF, delimiters")
    func csv() {
        let table = CSVTable.parse("name,note\r\n\"Smith, J\",\"said \"\"hi\"\"\"\nLee,\"two\nlines\"\n")
        #expect(table.delimiter == ",")
        #expect(table.rows == [["name", "note"], ["Smith, J", "said \"hi\""], ["Lee", "two\nlines"]])
        #expect(CSVTable.parse("a\tb\n1\t2").rows == [["a", "b"], ["1", "2"]])
        #expect(CSVTable.parse("a;b;c\n1;2,5;3\n").delimiter == ";", "decimal commas don't fool it")
        #expect(CSVTable.parse("a|b\n1|2\n").delimiter == "|")
        #expect(CSVTable.parse("a,,c\n").rows == [["a", "", "c"]])
        let big = CSVTable.parse((0..<50).map { "\($0),x" }.joined(separator: "\n"), maxRows: 10)
        #expect(big.rows.count == 10 && big.isTruncated)
        #expect(CSVTable.parse("").rows.isEmpty)
    }

    @Test("CSV columns get colours in turn")
    func csvColours() {
        let lexer = Lexer(language: .csv)
        let text = "id,\"a,b\",3" as NSString
        let tokens = lexer.tokenize(text, line: NSRange(location: 0, length: text.length), state: .normal).tokens
        let fields = tokens.filter { $0.kind != .punctuation }
        #expect(fields.map { text.substring(with: NSRange(location: $0.location, length: $0.length)) } == ["id", "\"a,b\"", "3"])
        #expect(fields.map(\.kind) == Array(Lexer.columnKinds.prefix(3)))
        #expect(Language.detect(fileName: "data.tsv", content: "") == .csv)
    }

    @Test("JSON tree: order kept, paths, values")
    func json() throws {
        let root = try JSONNode.parse(#"{"zeta": 1, "items": [{"name": "a\nb"}, 2.50], "odd key": null, "ok": true}"#)
        #expect(root.kind == .object)
        #expect(root.children.map { $0.key } == ["zeta", "items", "odd key", "ok"], "written order")
        let items = root.children[1]
        #expect(items.displayValue == "[2 items]")
        #expect(items.children[0].children[0].path == ".items[0].name")
        #expect(items.children[0].children[0].displayValue == "a\nb")
        #expect(items.children[1].text == "2.50", "numbers as written")
        #expect(root.children[2].path == #".["odd key"]"#)
        #expect(root.children[3].kind == .bool)
        #expect(items.children[0].json.contains("\"name\""))
        #expect(try JSONNode.parse("[1]").children[0].path == "[0]")
        #expect(throws: (any Error).self) { try JSONNode.parse("{bad") }
    }
}
