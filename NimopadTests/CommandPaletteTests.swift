import AppKit
import NimoCore
import XCTest
@testable import Nimopad

@MainActor
final class CommandPaletteTests: XCTestCase {
    private var document: TextDocument!

    override func setUp() async throws {
        document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
    }

    override func tearDown() async throws {
        CommandPalette.shared.close()
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    private var editor: EditorViewController { document.editor! }


    func testFormatJSONOnWholeDocumentIsOneUndoStep() throws {
        // Tests have no real key events, so group the undo steps explicitly.
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true }
        undo.beginUndoGrouping()
        editor.textView.insertText("{\"a\":1}", replacementRange: NSRange(location: 0, length: 0))
        undo.endUndoGrouping()
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
        undo.beginUndoGrouping()
        editor.apply(try XCTUnwrap(TextTool.with(id: "json.format")))
        undo.endUndoGrouping()
        XCTAssertTrue(editor.textView.string.contains("\"a\": 1"))
        XCTAssertEqual(undo.undoActionName, "Format JSON")
        undo.undo()
        XCTAssertEqual(editor.textView.string, "{\"a\":1}", "one undo restores the original")
    }

    // T-T06: a tool applied to a selection only changes the selection.
    func testToolOnlyChangesTheSelection() throws {
        editor.textView.insertText("keep\nb\na\nkeep", replacementRange: NSRange(location: 0, length: 0))
        editor.textView.setSelectedRange(NSRange(location: 5, length: 3))   // "b\na"
        editor.apply(try XCTUnwrap(TextTool.with(id: "lines.sort")))
        XCTAssertEqual(editor.textView.string, "keep\na\nb\nkeep")
    }

    func testInvalidJSONLeavesTextUnchanged() throws {
        editor.textView.insertText("{ not json", replacementRange: NSRange(location: 0, length: 0))
        editor.apply(try XCTUnwrap(TextTool.with(id: "json.format")))
        XCTAssertEqual(editor.textView.string, "{ not json")
        editor.view.window?.attachedSheet.map { editor.view.window?.endSheet($0) }
    }

    func testPaletteFindsAndRunsATool() throws {
        editor.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        let palette = CommandPalette.shared
        palette.show(over: WorkspaceWindowController.shared.window)
        palette.filter("upper")
        XCTAssertEqual(palette.results.first?.title, "UPPERCASE")
        palette.runSelected()
        XCTAssertEqual(editor.textView.string, "HELLO")
        XCTAssertFalse(palette.panel.isVisible)
    }

    func testPaletteListsLanguagesAndThemes() {
        let palette = CommandPalette.shared
        palette.show(over: nil)
        palette.filter("lang python")
        XCTAssertEqual(palette.results.first?.title, "Language: Python")
        palette.filter("theme ink")
        XCTAssertTrue(palette.results.first?.title.hasPrefix("Theme: Ink") == true)
    }
}
