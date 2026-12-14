import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Fixes from the 0.1.1 production audit: printing, tabs following files that are renamed,
/// moved or trashed (also through linked folders), line endings on save, and ⌘W.
@MainActor
final class AuditFixesTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private var sidebar: SidebarViewController { workspace.sidebar }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("real/src"), withIntermediateDirectories: true)
        for name in ["real/a.txt", "real/b.txt", "real/src/c.txt"] {
            try "text of \(name)\n".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // A link to the folder, like ~/work → /Volumes/Data/work.
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"),
                                                   withDestinationURL: folder.appendingPathComponent("real"))
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ path: String) -> URL { folder.appendingPathComponent(path) }

    private func newTab(_ text: String = "") -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        if !text.isEmpty { document.editor!.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0)) }
        return document
    }

    // MARK: Print

    func testPrintMakesAPrintoutOfTheText() throws {
        let document = newTab("hello\nworld")
        let operation = try document.printOperation(withSettings: [:])      // used to stop the app
        let view = try XCTUnwrap(operation.view as? NSTextView)
        XCTAssertEqual(view.string, "hello\nworld")
        XCTAssertEqual(view.textColor, .black, "black on white, whatever the theme")
        XCTAssertGreaterThan(view.frame.width, 100)
    }

    // MARK: Tabs follow their files

    func testRenameThroughALinkedFolderMovesTheTab() throws {
        let root = try XCTUnwrap(workspace.openFolder(url("link"))).root     // folder opened through the link
        let document = try XCTUnwrap(workspace.openFile(url("real/a.txt")))  // file opened by its real path
        let node = try XCTUnwrap(root.child(named: "a.txt"))
        _ = try sidebar.rename(node, to: "renamed.txt")
        XCTAssertEqual(document.fileURL?.lastPathComponent, "renamed.txt", "the tab follows the file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(document.fileURL).path))
    }

    func testRenamingALinkedFolderMovesTabsInside() throws {
        let root = try XCTUnwrap(workspace.openFolder(url("link"))).root
        let document = try XCTUnwrap(workspace.openFile(url("real/src/c.txt")))
        let src = try XCTUnwrap(root.child(named: "src"))
        _ = try sidebar.rename(src, to: "lib")
        let moved = try XCTUnwrap(document.fileURL)
        XCTAssertEqual(moved.deletingLastPathComponent().lastPathComponent, "lib")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    func testMovingAFileByDragMovesItsTab() throws {
        let root = try XCTUnwrap(workspace.openFolder(url("link"))).root
        let document = try XCTUnwrap(workspace.openFile(url("real/b.txt")))
        let src = try XCTUnwrap(root.child(named: "src"))
        try sidebar.move([url("link/b.txt")], into: src)
        XCTAssertEqual(document.fileURL?.deletingLastPathComponent().lastPathComponent, "src")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(document.fileURL).path))
    }

    func testTrashClosesSavedTabsAndKeepsUnsavedText() throws {
        let root = try XCTUnwrap(workspace.openFolder(url("link"))).root
        let saved = try XCTUnwrap(workspace.openFile(url("real/a.txt")))
        let edited = try XCTUnwrap(workspace.openFile(url("real/b.txt")))
        edited.editor?.textView.insertText("more ", replacementRange: NSRange(location: 0, length: 0))
        edited.updateChangeCount(.changeDone)      // (typing marks it at the end of the run loop)
        let nodes = try ["a.txt", "b.txt"].map { try XCTUnwrap(root.child(named: $0)) }
        try sidebar.moveToTrash(nodes)

        XCTAssertFalse(workspace.tabs.contains { $0 === saved }, "a saved tab of a trashed file closes")
        XCTAssertTrue(workspace.tabs.contains { $0 === edited }, "unsaved text is never thrown away")
        XCTAssertNil(edited.fileURL, "it no longer points at the trashed file (Save would bring it back)")
        XCTAssertEqual(edited.displayName, "b.txt (deleted)", "named like a file deleted by another app")
        XCTAssertTrue(edited.isDocumentEdited)
        XCTAssertTrue(edited.editor?.textView.string.hasPrefix("more ") == true)
    }

    // MARK: Line endings

    func testSaveUsesTheDocumentsLineEnding() throws {
        let document = newTab()
        try document.read(from: Data("one\r\ntwo\r\n".utf8), ofType: "public.plain-text")
        XCTAssertEqual(document.lineEnding, .crlf)
        // Pasted Mac text brings "\n".
        document.editor?.textView.setSelectedRange(NSRange(location: (document.textStorage.string as NSString).length, length: 0))
        document.editor?.textView.insertText("three\nfour", replacementRange: NSRange(location: (document.textStorage.string as NSString).length, length: 0))
        let saved = String(decoding: try document.data(ofType: "public.plain-text"), as: UTF8.self)
        XCTAssertEqual(saved, "one\r\ntwo\r\nthree\r\nfour", "every line break is CRLF")
    }

    func testMixedFilesAreSavedAsTheyCame() throws {
        let document = newTab()
        let mixed = "a\r\nb\nc"
        try document.read(from: Data(mixed.utf8), ofType: "public.plain-text")
        XCTAssertTrue(document.keepsMixedLineEndings)
        XCTAssertEqual(String(decoding: try document.data(ofType: "public.plain-text"), as: UTF8.self), mixed)
    }

    func testTextToolsUseTheDocumentsLineEnding() throws {
        let document = newTab()
        try document.read(from: Data("{\"a\":1,\"b\":[2]}\r\n".utf8), ofType: "public.plain-text")
        XCTAssertEqual(document.lineEnding, .crlf)
        document.editor?.apply(try XCTUnwrap(TextTool.with(id: "json.format")))
        let text = document.textStorage.string
        XCTAssertTrue(text.contains("\r\n"))
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "no bare LF left")
    }

    // MARK: ⌘W

    private var closeTabItem: NSMenuItem {
        NSMenuItem(title: "Close Tab", action: #selector(WorkspaceWindowController.closeTab(_:)), keyEquivalent: "w")
    }

    func testCommandWWithNoTabsDoesNothing() throws {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        XCTAssertFalse(workspace.validateMenuItem(closeTabItem), "⌘W is off with no tabs (it used to quit)")
        workspace.closeTab(nil)
        XCTAssertTrue(workspace.window?.isVisible == true)
        _ = newTab()
        XCTAssertTrue(workspace.validateMenuItem(closeTabItem))
    }

    func testCommandWClosesOtherWindows() throws {
        let delegate = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        // ⌘W reaches the app delegate when the workspace isn't the key window.
        XCTAssertTrue(delegate.responds(to: #selector(WorkspaceWindowController.closeTab(_:))))
        delegate.close(window, sender: nil)
        XCTAssertFalse(window.isVisible, "⌘W closes Settings, About, Compare…")
        let item = closeTabItem
        _ = delegate.validateMenuItem(item)
        XCTAssertEqual(item.title, "Close Window", "the menu says what ⌘W will do")
    }

    // MARK: Word Wrap shortcut

    func testWordWrapIsNotAPlainOptionShortcut() throws {
        let view = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu)
        let item = try XCTUnwrap(view.items.first { $0.title == "Word Wrap" })
        XCTAssertTrue(item.keyEquivalentModifierMask.contains(.command), "⌥Z alone types Ω")
    }
}
