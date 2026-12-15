import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Code folding in the editor: arrows in the line-number column, ⋯ pills, the View menu.
@MainActor
final class CodeFoldingTests: XCTestCase {
    private var workspace: WorkspaceWindowController { .shared }
    private let swift = """
    struct Server {
        let port: Int

        func start() {
            print("one")
            print("two")
        }
    }
    let done = true
    """

    override func setUp() async throws { workspace.showWindow(nil) }

    override func tearDown() async throws {
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
    }

    private func open(_ text: String, language id: String = "swift") throws -> EditorViewController {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        let editor = try XCTUnwrap(document.editor)
        editor.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        document.setLanguage(try XCTUnwrap(Language.with(id: id)))
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
        editor.view.layoutSubtreeIfNeeded()
        return editor
    }

    private func y(ofLine line: Int, in editor: EditorViewController) -> CGFloat {
        let index = editor.textDocumentForTesting!.lineIndex
        let glyph = editor.layoutManager.glyphIndexForCharacter(at: index.startOffset(ofLine: line))
        return editor.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    func testFoldingHidesTheBlockButNotTheText() throws {
        let editor = try open(swift)
        let lineHeight = editor.layoutManager.lineHeight
        XCTAssertEqual(y(ofLine: 8, in: editor) - y(ofLine: 1, in: editor), 7 * lineHeight, accuracy: 0.5)
        editor.toggleFold(atLine: 1)   // struct Server { … }
        XCTAssertEqual(editor.foldMark(forLine: 1), .folded)
        XCTAssertEqual(editor.textView.string, swift, "the text is untouched")
        // The closing brace now sits right under the first line.
        XCTAssertEqual(y(ofLine: 8, in: editor) - y(ofLine: 1, in: editor), lineHeight, accuracy: 0.5)
        let hiddenWord = (swift as NSString).range(of: "port").location
        XCTAssertTrue(editor.layoutManager.isHidden(hiddenWord))
        // Unfolding brings it back.
        editor.toggleFold(atLine: 1)
        XCTAssertEqual(editor.foldMark(forLine: 1), .open)
        XCTAssertFalse(editor.layoutManager.isHidden(hiddenWord))
    }

    func testTheGutterShowsArrowsAndSkipsHiddenLineNumbers() throws {
        let editor = try open(swift)
        editor.toggleFold(atLine: 4)   // func start() { … }
        workspace.window?.contentView?.layoutSubtreeIfNeeded()
        editor.layoutManager.ensureLayout(for: editor.textView.textContainer!)
        editor.gutter.drawHashMarksAndLabels(in: editor.gutter.bounds)
        XCTAssertEqual(editor.gutter.lastDrawnFoldMarks[1], .open)
        XCTAssertEqual(editor.gutter.lastDrawnFoldMarks[4], .folded)
        XCTAssertNotNil(editor.gutter.lastDrawnLabels[4])
        XCTAssertNil(editor.gutter.lastDrawnLabels[5], "folded lines have no number")
        XCTAssertNil(editor.gutter.lastDrawnLabels[6])
        XCTAssertNotNil(editor.gutter.lastDrawnLabels[7], "the closing line is still there")
        // Clicking the arrow's line in the gutter opens it again.
        let y = try XCTUnwrap(editor.gutter.lastDrawnLabels[4])
        XCTAssertEqual(editor.gutter.line(at: NSPoint(x: editor.gutter.ruleThickness - 6, y: y)), 4)
    }

    func testTheCursorMovingIntoAFoldOpensIt() throws {
        let editor = try open(swift)
        editor.textView.setSelectedRange(NSRange(location: (swift as NSString).range(of: "print(\"one\")").location, length: 0))
        editor.foldAtCursor(nil)   // the innermost block around the cursor
        XCTAssertEqual(editor.foldMark(forLine: 4), .folded)
        XCTAssertEqual(editor.foldMark(forLine: 1), .open)
        let endOfLine4 = NSMaxRange((swift as NSString).lineRange(for: (swift as NSString).range(of: "func start"))) - 1
        XCTAssertEqual(editor.textView.selectedRange().location, endOfLine4, "the cursor moved out of the hidden lines")
        // Find (or Go to Line) landing inside opens it.
        editor.textView.setSelectedRange((swift as NSString).range(of: "two"))
        XCTAssertEqual(editor.foldMark(forLine: 4), .open)
    }

    func testEditsMoveFoldsAndAnEditInsideOpensIt() throws {
        let editor = try open(swift)
        editor.toggleFold(atLine: 4)
        // Typing above the fold keeps it folded (it moves down).
        editor.textView.insertText("// hi\n", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(editor.layoutManager.folds.count, 1)
        let moved = try XCTUnwrap(editor.layoutManager.folds.first)
        XCTAssertTrue(editor.textView.string.utf16.count > NSMaxRange(moved))
        XCTAssertTrue((editor.textView.string as NSString).substring(with: moved).contains("print(\"one\")"))
        // Replacing text inside it (e.g. Replace All) opens it.
        let inside = (editor.textView.string as NSString).range(of: "one")
        editor.textView.insertText("ONE", replacementRange: inside)
        let opened = expectation(description: "opened")
        DispatchQueue.main.async { opened.fulfill() }
        wait(for: [opened], timeout: 2)
        XCTAssertTrue(editor.layoutManager.folds.isEmpty)
    }

    func testFoldAllAndUnfoldAll() throws {
        let editor = try open(swift)
        editor.textView.setSelectedRange(NSRange(location: (swift as NSString).range(of: "two").location, length: 0))
        editor.foldAll(nil)
        XCTAssertEqual(editor.layoutManager.folds.count, 2, "both blocks (the inner stays folded when the outer opens)")
        XCTAssertFalse(editor.layoutManager.isHidden(editor.textView.selectedRange().location + 1) && editor.textView.selectedRange().location > 20,
                       "the cursor isn't left in hidden text")
        editor.toggleFold(atLine: 1)
        XCTAssertEqual(editor.foldMark(forLine: 4), .folded)
        editor.unfoldAll(nil)
        XCTAssertTrue(editor.layoutManager.folds.isEmpty)
    }

    func testTheEllipsisPillOpensTheFold() throws {
        let editor = try open(swift)
        editor.toggleFold(atLine: 1)
        let fold = try XCTUnwrap(editor.layoutManager.folds.first)
        let rect = try XCTUnwrap(editor.layoutManager.markerRect(for: fold))
        XCTAssertEqual(editor.layoutManager.fold(atMarker: NSPoint(x: rect.midX, y: rect.midY)), fold)
        let lineEnd = editor.layoutManager.boundingRect(forGlyphRange: NSRange(location: editor.layoutManager.glyphIndexForCharacter(at: fold.location - 1), length: 1),
                                                        in: editor.textView.textContainer!)
        XCTAssertGreaterThan(rect.minX, lineEnd.maxX, "drawn after the first line's text")
    }

    func testOtherLanguagesFoldToo() throws {
        let python = try open("def a():\n    return 1\n\nprint(a())\n", language: "python")
        python.toggleFold(atLine: 1)
        XCTAssertEqual(python.foldMark(forLine: 1), .folded)
        let markdown = try open("# One\ntext\n## Two\nmore\n# Three\n", language: "markdown")
        markdown.toggleFold(atLine: 1)
        XCTAssertEqual(markdown.foldMark(forLine: 1), .folded)
        XCTAssertEqual(markdown.foldMark(forLine: 5), .none, "a heading with nothing under it")
    }

    func testTheViewMenuHasCodeFolding() throws {
        let view = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        let folding = try XCTUnwrap(view.item(withTitle: "Code Folding")?.submenu)
        XCTAssertEqual(folding.items.filter { !$0.isSeparatorItem }.map(\.title), ["Fold", "Unfold", "Fold All", "Unfold All"])
        XCTAssertEqual(folding.items.first?.keyEquivalent, "[")
        XCTAssertEqual(folding.items.first?.keyEquivalentModifierMask, [.command, .option])
    }
}
