import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.3.1: ⌘K opens the command palette; Format / Minify XML.
@MainActor
final class Release031Tests: XCTestCase {
    func testCommandKOpensThePaletteAndShiftCommandPStillDoes() throws {
        let tools = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "Tools")?.submenu)
        let palette = tools.items.filter { $0.action == #selector(WorkspaceWindowController.showCommandPalette(_:)) }
        let shown = try XCTUnwrap(palette.first { !$0.isHidden })
        XCTAssertEqual(shown.keyEquivalent, "k")
        XCTAssertEqual(shown.keyEquivalentModifierMask, .command)
        let classic = try XCTUnwrap(palette.first { $0.isHidden })
        XCTAssertEqual(classic.keyEquivalent, "p")
        XCTAssertEqual(classic.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertTrue(classic.allowsKeyEquivalentWhenHidden)
        // Nothing else in the menus uses ⌘K.
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        let commandK = items(NSApp.mainMenu!).filter { $0.keyEquivalent == "k" && $0.keyEquivalentModifierMask == .command }
        XCTAssertEqual(commandK.count, 1)
    }

    func testXMLToolsAreInTheToolsMenuAndFormatATab() throws {
        let tools = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "Tools")?.submenu)
        let xml = try XCTUnwrap(tools.item(withTitle: "XML")?.submenu)
        XCTAssertEqual(xml.items.map(\.title), ["Format XML", "Minify XML"])

        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        defer { document.updateChangeCount(.changeCleared); document.close() }
        let editor = try XCTUnwrap(document.editor)
        editor.textView.insertText("<a><b>1</b></a>", replacementRange: NSRange(location: 0, length: 0))
        editor.apply(try XCTUnwrap(TextTool.with(id: "xml.format")))
        XCTAssertEqual(document.textStorage.string, "<a>\n  <b>1</b>\n</a>")
    }
}
