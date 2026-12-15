import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Right-click menus: the editor, the log viewer and Find in Files results.
@MainActor
final class ContextMenuTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("menus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "line one\nline two\nline three\n".write(to: url("src/app.py"), atomically: true, encoding: .utf8)
        workspace.showWindow(nil)
        EditorSettings.opensLogsInViewerOverride = true
    }

    override func tearDown() async throws {
        workspace.content.setFindPanelVisible(false)
        workspace.content.findPanel.filesField.stringValue = ""      // the panel is shared with other tests
        workspace.performTabUpdates {
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        for open in workspace.folders { workspace.closeFolder(open) }
        EditorSettings.opensLogsInViewerOverride = false
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private func open(_ name: String, _ text: String) throws -> EditorViewController {
        try text.write(to: url(name), atomically: true, encoding: .utf8)
        return try XCTUnwrap(workspace.openFile(url(name))?.editor)
    }

    private func offset(of text: String, in editor: EditorViewController) -> Int {
        (editor.textView.string as NSString).range(of: text).location
    }

    private func titles(_ items: [NSMenuItem]) -> [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }

    private func run(_ item: NSMenuItem?) {
        guard let item, let action = item.action else { return XCTFail("no such item") }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    // MARK: Editor

    func testEditorMenuDropsWhatDoesntSuitCodeAndAddsNimopadCommands() throws {
        let editor = try open("notes.py", "print('hi')\n")
        // A menu like the one AppKit makes for text views.
        let base = NSMenu()
        base.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "")
        base.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        base.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        base.addItem(.separator())
        for (title, action) in [("Font", "orderFrontFontPanel:"), ("Spelling and Grammar", "showGuessPanel:"),
                                ("Speech", "startSpeaking:"), ("Layout Orientation", "changeLayoutOrientation:")] {
            let submenu = NSMenu()
            submenu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: "")
            base.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        }
        base.addItem(withTitle: "Services", action: nil, keyEquivalent: "")
        let menu = editor.textView.arrangeContextMenu(base, at: 0)
        let shown = titles(menu.items)
        XCTAssertEqual(Array(shown.prefix(4)), ["Cut", "Copy", "Paste", "Select All"])
        for gone in ["Font", "Speech", "Layout Orientation", "Spelling and Grammar"] { XCTAssertFalse(shown.contains(gone), gone) }
        for added in ["Find…", "Find in Files…", "Text Tools", "Indent", "Outdent", "Go to Line…", "Copy File Path", "Show in Finder"] {
            XCTAssertTrue(shown.contains(added), added)
        }
        XCTAssertEqual(shown.last, "Services", "AppKit's own items stay")
        XCTAssertFalse(menu.items.first?.isSeparatorItem ?? true)
        XCTAssertFalse(zip(menu.items, menu.items.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem }, "no double separators")
    }

    func testSpellingStaysForProse() throws {
        let editor = try open("notes.md", "# Notes\n")
        let base = NSMenu()
        let submenu = NSMenu()
        submenu.addItem(withTitle: "Show Spelling and Grammar", action: NSSelectorFromString("showGuessPanel:"), keyEquivalent: "")
        base.addItem(withTitle: "Spelling and Grammar", action: nil, keyEquivalent: "").submenu = submenu
        XCTAssertTrue(titles(editor.textView.arrangeContextMenu(base, at: 0).items).contains("Spelling and Grammar"))
    }

    func testARealRightClickBuildsTheMenu() throws {
        let editor = try open("notes.py", "hello world\n")
        let textView = editor.textView
        let window = try XCTUnwrap(textView.window)
        let screenRect = textView.firstRect(forCharacterRange: NSRange(location: 2, length: 1), actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: screenRect.midX, y: screenRect.midY))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(textView.menu(for: event))
        XCTAssertTrue(titles(menu.items).contains("Text Tools"))
        XCTAssertFalse(menu.items.contains { $0.submenu?.items.contains { $0.action == NSSelectorFromString("orderFrontFontPanel:") } == true })
    }

    func testSelectionOffersToFindIt() throws {
        let editor = try open("notes.py", "hello world\nhello again\n")
        editor.textView.setSelectedRange(NSRange(location: 0, length: 5))
        let shown = titles(editor.contextMenuItems(at: 0).bottom)
        XCTAssertTrue(shown.contains("Find “hello”"))
        XCTAssertTrue(shown.contains("Find “hello” in Files"))
        let selectAll = editor.contextMenuItems(at: 0).bottom.first { $0.title == "Select All “hello”" }
        run(selectAll)
        XCTAssertEqual(editor.textView.allCursorRanges.count, 2, "both hellos selected")
    }

    func testTextToolsSubmenuRunsOnTheSelection() throws {
        let editor = try open("notes.py", "hello world\n")
        editor.textView.setSelectedRange(NSRange(location: 0, length: 5))
        let tools = try XCTUnwrap(editor.contextMenuItems(at: 0).bottom.first { $0.title == "Text Tools" }?.submenu)
        XCTAssertEqual(tools.items.first?.title, "Changes the selected text")
        let upper = tools.items.first { $0.title == "Case" }?.submenu?.items.first { $0.title == "UPPERCASE" }
        run(upper)
        XCTAssertEqual(editor.textView.string, "HELLO world\n")
    }

    func testRightClickOnAFilePathOpensItAtTheLine() throws {
        workspace.openFolder(folder)
        let editor = try open("notes.txt", "Error in src/app.py:2 — see https://example.com/help\n")
        let top = editor.contextMenuItems(at: offset(of: "app", in: editor)).top
        XCTAssertEqual(titles(top), ["Open “app.py” at Line 2"])
        run(top.first)
        let opened = try XCTUnwrap(workspace.activeDocument)
        XCTAssertEqual(opened.fileURL?.lastPathComponent, "app.py")
        XCTAssertEqual(opened.lineIndex.lineNumber(at: opened.editorSelection.location), 2)

        XCTAssertTrue(editor.contextMenuItems(at: offset(of: "Error", in: editor)).top.isEmpty, "plain words offer nothing")
        let link = editor.contextMenuItems(at: offset(of: "example", in: editor)).top
        XCTAssertEqual(titles(link), ["Open Link", "Copy Link"])
        run(link.last)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "https://example.com/help")
    }

    func testAPathThatIsntThereOffersNothing() throws {
        let editor = try open("notes.txt", "see docs/nothing-here.md\n")
        XCTAssertTrue(editor.contextMenuItems(at: offset(of: "nothing", in: editor)).top.isEmpty)
    }

    func testPreviewItemFollowsTheFileType() throws {
        let editor = try open("table.csv", "a,b\n1,2\n")
        XCTAssertTrue(titles(editor.contextMenuItems(at: 0).bottom).contains("Show Table Preview"))
        editor.setPreviewVisible(true)
        XCTAssertTrue(titles(editor.contextMenuItems(at: 0).bottom).contains("Hide Table Preview"))
    }

    // MARK: Log viewer

    func testLogMenuShowsOrHidesLinesLikeTheOneClicked() async throws {
        let lines = (0..<60).map { i in
            i % 3 == 0 ? "2026-12-15 07:\(10 + i % 50):00 ERROR Timeout after \(100 + i)ms (request \(String(format: "%08x", i * 7919)))"
                       : "2026-12-15 07:\(10 + i % 50):00 INFO served /page/\(i)"
        }
        try lines.joined(separator: "\n").appending("\n").write(to: url("app.log"), atomically: true, encoding: .utf8)
        let viewer = try XCTUnwrap(workspace.openFile(url("app.log"))?.largeViewer)
        await viewer.waitUntilIndexed()
        let menu = viewer.contextMenu(forLine: 3)
        XCTAssertEqual(titles(menu.items), ["Copy Line", "Show Only Lines Like This", "Hide Lines Like This"])
        run(menu.items.first { $0.title == "Show Only Lines Like This" })
        await viewer.waitForFilter()
        XCTAssertEqual(viewer.textView.rowCount, 20, "every timeout, whatever its numbers")
        XCTAssertEqual(viewer.filterRegexButton.state, .on)

        run(viewer.contextMenu(forLine: 0).items.first { $0.title == "Hide Lines Like This" })
        await viewer.waitForFilter()
        XCTAssertEqual(viewer.textView.rowCount, 40)
        let clear = viewer.contextMenu(forLine: 1).items.first { $0.title == "Show All Lines" }
        run(clear)
        XCTAssertEqual(viewer.textView.rowCount, 60)
    }

    // MARK: Find in Files

    func testFindResultsMenuCanLeaveAFileOut() async throws {
        try "needle here\n".write(to: url("src/a.txt"), atomically: true, encoding: .utf8)
        try "needle there\n".write(to: url("src/b.md"), atomically: true, encoding: .utf8)
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        let panel = workspace.content.findPanel
        panel.filesField.stringValue = ""
        panel.findField.stringValue = "needle"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        XCTAssertEqual(panel.groups.count, 2)
        let group = try XCTUnwrap(panel.groups.first { $0.url.lastPathComponent == "a.txt" })
        let menu = try XCTUnwrap(panel.contextMenu(for: group.matches[0]))
        XCTAssertEqual(titles(menu.items), ["Open", "Copy Line", "Copy Path", "Show in Finder", "Leave Out “a.txt”", "Leave Out All .txt Files"])
        run(menu.items.first { $0.title == "Copy Line" })
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "needle here")
        panel.leaveOut("a.txt")
        XCTAssertEqual(panel.filesField.stringValue, "!a.txt")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        XCTAssertEqual(panel.groups.map(\.url.lastPathComponent), ["b.md"])
        panel.leaveOut("a.txt")
        XCTAssertEqual(panel.filesField.stringValue, "!a.txt", "not added twice")
    }
}
