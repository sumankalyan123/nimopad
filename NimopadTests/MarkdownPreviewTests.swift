import AppKit
import XCTest
@testable import Nimopad

@MainActor
final class MarkdownPreviewTests: XCTestCase {
    private func render(_ markdown: String) -> NSAttributedString { MarkdownRenderer.render(markdown) }

    private func font(of substring: String, in text: NSAttributedString) -> NSFont? {
        let range = (text.string as NSString).range(of: substring)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
    }

    func testHeadingsAreBiggerAndBold() throws {
        let text = render("# Title\n\nBody text")
        let title = try XCTUnwrap(font(of: "Title", in: text))
        let body = try XCTUnwrap(font(of: "Body", in: text))
        XCTAssertGreaterThan(title.pointSize, body.pointSize * 1.5)
        XCTAssertTrue(title.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(text.string.contains("Title\nBody text"), "blocks are on separate lines: \(text.string.debugDescription)")
    }

    func testInlineStyles() throws {
        let text = render("Some **bold**, *italic*, `code` and [a link](https://example.com).")
        XCTAssertTrue(try XCTUnwrap(font(of: "bold", in: text)).fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(try XCTUnwrap(font(of: "italic", in: text)).fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(try XCTUnwrap(font(of: "code", in: text)).isFixedPitch)
        let linkRange = (text.string as NSString).range(of: "a link")
        XCTAssertEqual(text.attribute(.link, at: linkRange.location, effectiveRange: nil) as? URL, URL(string: "https://example.com"))
        XCTAssertFalse(text.string.contains("**"), "markup characters are not shown")
    }

    func testListsGetBulletsAndNumbers() {
        let text = render("- apples\n- pears\n\n1. first\n2. second").string
        XCTAssertTrue(text.contains("•\tapples"))
        XCTAssertTrue(text.contains("•\tpears"))
        XCTAssertTrue(text.contains("1.\tfirst"))
        XCTAssertTrue(text.contains("2.\tsecond"))
    }

    func testCodeBlocksAreMonospaced() throws {
        let text = render("```swift\nlet x = 1\nprint(x)\n```")
        XCTAssertTrue(text.string.contains("let x = 1\nprint(x)"))
        XCTAssertTrue(try XCTUnwrap(font(of: "print", in: text)).isFixedPitch)
    }

    func testCodeBlockTintDoesNotBleedOntoThePreviousLine() {
        let text = render("| A | B |\n|---|---|\n| x | y |\n\n```\ncode\n```")
        let ns = text.string as NSString
        let newline = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: ns.range(of: "code").location)).location
        XCTAssertNil(text.attribute(.backgroundColor, at: newline, effectiveRange: nil))
        XCTAssertNil(text.attribute(.backgroundColor, at: ns.range(of: "y").location, effectiveRange: nil))
        // The code block is one full-width panel (a text block), not a highlight behind the letters.
        func panel(at index: Int) -> NSTextBlock? {
            (text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first
        }
        XCTAssertNotNil(panel(at: ns.range(of: "code").location)?.backgroundColor)
        XCTAssertNil(panel(at: newline), "the line before isn't in the panel")
        XCTAssertNil(panel(at: ns.range(of: "y").location))
    }

    func testTablesKeepCellsInColumns() {
        let text = render("| Name | Port |\n|------|------|\n| api | 8080 |\n| web | 3000 |").string
        XCTAssertTrue(text.contains("Name\tPort"))
        XCTAssertTrue(text.contains("api\t8080"))
        XCTAssertTrue(text.contains("web\t3000"))
    }

    func testPreviewTogglesBesideTheEditorAndFollowsTyping() async throws {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        defer { document.updateChangeCount(.changeCleared); document.close() }
        let editor = try XCTUnwrap(document.editor)
        editor.textView.insertText("# Hello", replacementRange: NSRange(location: 0, length: 0))
        editor.toggleMarkdownPreview(nil)
        XCTAssertTrue(editor.isShowingPreview)
        XCTAssertFalse(editor.preview.isHidden)
        XCTAssertEqual(editor.preview.textView.string, "Hello")
        editor.textView.insertText("\n\nWorld", replacementRange: NSRange(location: 7, length: 0))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(editor.preview.textView.string, "Hello\nWorld")
        editor.toggleMarkdownPreview(nil)
        XCTAssertTrue(editor.preview.isHidden)
    }
}
