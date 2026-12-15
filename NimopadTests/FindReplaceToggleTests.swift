import AppKit
import XCTest
@testable import Nimopad

/// The find bar's › / ⌄ toggle for the Replace row, and ⌘F remembering it.
@MainActor
final class FindReplaceToggleTests: XCTestCase {
    private var saved = false

    override func setUp() async throws {
        saved = FindBar.prefersReplace
        WorkspaceWindowController.shared.showWindow(nil)
    }

    override func tearDown() async throws {
        FindBar.prefersReplace = saved
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
    }

    private func open(_ text: String) throws -> EditorViewController {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        let editor = try XCTUnwrap(document.editor)
        editor.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        return editor
    }

    func testTheToggleShowsAndHidesTheReplaceRow() throws {
        FindBar.prefersReplace = false
        let editor = try open("Flexi Cap Fund\nQuant Flexi\n")
        editor.performFind(.showFindInterface)   // ⌘F
        let bar = editor.findBar
        XCTAssertFalse(bar.showsReplace)
        XCTAssertEqual(bar.replaceToggle.toolTip, "Show Replace (⌥⌘F)")
        bar.replaceToggle.performClick(nil)
        XCTAssertTrue(bar.showsReplace)
        XCTAssertEqual(bar.replaceToggle.toolTip, "Hide Replace")
        XCTAssertTrue(editor.view.window?.firstResponder === bar.replaceField.currentEditor(), "ready to type the replacement")
        // The Replace field lines up under the Find field.
        bar.layoutSubtreeIfNeeded()
        let find = bar.findField.convert(bar.findField.bounds, to: bar)
        let replace = bar.replaceField.convert(bar.replaceField.bounds, to: bar)
        XCTAssertEqual(find.minX, replace.minX, accuracy: 1)
        XCTAssertEqual(find.width, replace.width, accuracy: 1)
        bar.replaceToggle.performClick(nil)
        XCTAssertFalse(bar.showsReplace)
    }

    func testCommandFOpensTheBarTheWayItWasLastUsed() throws {
        FindBar.prefersReplace = false
        let editor = try open("one two\n")
        editor.performFind(.showFindInterface)
        editor.findBar.replaceToggle.performClick(nil)   // show Replace
        editor.closeFindBar()
        editor.performFind(.showFindInterface)           // ⌘F again
        XCTAssertTrue(editor.findBar.showsReplace, "remembered")
        // In another tab too.
        let other = try open("three\n")
        other.performFind(.showFindInterface)
        XCTAssertTrue(other.findBar.showsReplace)
        other.findBar.replaceToggle.performClick(nil)    // hide it
        other.closeFindBar()
        other.performFind(.showFindInterface)
        XCTAssertFalse(other.findBar.showsReplace)
        // ⌥⌘F always shows it.
        other.closeFindBar()
        other.performFind(.showReplaceInterface)
        XCTAssertTrue(other.findBar.showsReplace)
    }
}
