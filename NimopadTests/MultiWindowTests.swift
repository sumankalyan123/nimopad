import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// More than one window: New Window, Move to New Window, Open in New Window, moving tabs
/// between windows, closing a window, and windows coming back with the session.
@MainActor
final class MultiWindowTests: XCTestCase {
    private var first: WorkspaceWindowController { .firstWindow }
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("windows-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        first.showWindow(nil)
    }

    override func tearDown() async throws {
        let main = first
        main.mergeAllWindows(nil)
        main.closeSplit()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        XCTAssertEqual(WorkspaceWindowController.all.count, 1, "the other windows are gone")
        try? FileManager.default.removeItem(at: folder)
    }

    private func newTab(_ text: String = "", in workspace: WorkspaceWindowController? = nil) -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        WorkspaceWindowController.opening(into: workspace ?? first) {
            document.makeWindowControllers()
            document.showWindows()
        }
        if !text.isEmpty {
            document.editor!.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            document.updateChangeCount(.changeDone)
        }
        return document
    }

    private func file(_ name: String, _ text: String = "text\n") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: Moving tabs

    func testMoveToNewWindowTakesTheTabWithItsText() throws {
        let a = newTab("a"), b = newTab("unsaved b"), c = newTab("c")
        first.activate(b)
        let closedBefore = first.recentlyClosed.count
        let window = try XCTUnwrap(first.moveToNewWindow([b]))
        XCTAssertEqual(WorkspaceWindowController.all.count, 2)
        XCTAssertTrue(window.tabs.elementsEqual([b], by: ===))
        XCTAssertTrue(first.tabs.elementsEqual([a, c], by: ===))
        XCTAssertTrue(b.workspace === window)
        XCTAssertTrue(window.activeDocument === b)
        XCTAssertTrue(b.editor?.view.window === window.window, "the editor is in the new window")
        XCTAssertTrue(first.activeDocument === a || first.activeDocument === c, "the first window shows another tab")
        XCTAssertNotNil(first.activeDocument?.editor?.view.window)
        XCTAssertEqual(b.textStorage.string, "unsaved b")
        XCTAssertTrue(b.isDocumentEdited, "unsaved changes go along")
        XCTAssertEqual(first.recentlyClosed.count, closedBefore, "a moved tab isn't a closed tab")
        XCTAssertTrue(b.windowForSheet === window.window, "its sheets show on its own window")
        XCTAssertEqual(WorkspaceWindowController.allTabs.count, 3)
    }

    func testTheOnlyTabCantMoveToANewWindow() {
        let only = newTab()
        XCTAssertNil(first.moveToNewWindow([only]))
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)
        let titles = TabMenu.menu(for: only, workspace: first).items.map(\.title)
        XCTAssertFalse(titles.contains("Move to New Window"))
        XCTAssertFalse(titles.contains("Move to Window"))
    }

    func testTabMenuOffersTheOtherWindows() throws {
        let a = newTab(), b = newTab()
        XCTAssertTrue(TabMenu.menu(for: a, workspace: first).items.map(\.title).contains("Move to New Window"))
        let window = try XCTUnwrap(first.moveToNewWindow([b]))
        let menu = TabMenu.menu(for: a, workspace: first)
        let moveTo = try XCTUnwrap(menu.items.first { $0.title == "Move to Window" })
        XCTAssertEqual(moveTo.submenu?.items.count, 1)
        XCTAssertEqual(moveTo.submenu?.items.first?.title, b.displayName)
        _ = window
    }

    func testMovingTheLastTabOfAWindowClosesIt() throws {
        let a = newTab(), b = newTab()
        let window = try XCTUnwrap(first.moveToNewWindow([b]))
        window.move([b], to: first)
        XCTAssertEqual(WorkspaceWindowController.all.count, 1, "the empty window closed")
        XCTAssertTrue(first.tabs.elementsEqual([a, b], by: ===))
        XCTAssertTrue(first.activeDocument === b)
        XCTAssertTrue(b.editor?.view.window === first.window)
    }

    func testMovingSeveralPickedTabs() throws {
        let a = newTab(), b = newTab(), c = newTab()
        first.activate(b)
        first.toggleTabSelection(c)
        first.moveTabToNewWindow(nil)
        XCTAssertEqual(WorkspaceWindowController.all.count, 2)
        let window = try XCTUnwrap(b.workspace)
        XCTAssertTrue(window !== first)
        XCTAssertTrue(window.tabs.elementsEqual([b, c], by: ===))
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===))
    }

    func testMergeAllWindows() throws {
        let a = newTab(), b = newTab(), c = newTab()
        try XCTUnwrap(first.moveToNewWindow([b]))
        try XCTUnwrap(first.moveToNewWindow([c]))
        XCTAssertEqual(WorkspaceWindowController.all.count, 3)
        first.mergeAllWindows(nil)
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)
        XCTAssertEqual(Set(first.tabs.map(ObjectIdentifier.init)), Set([a, b, c].map(ObjectIdentifier.init)))
    }

    func testDroppingATabFromAnotherWindowOnTheEditorOpensItBeside() throws {
        let a = newTab(), b = newTab()
        let window = try XCTUnwrap(first.moveToNewWindow([b]))
        let c = newTab("c", in: window)
        first.activate(a)
        first.content.editorArea.onDropTab?(c.sessionID.uuidString, 1)
        XCTAssertTrue(c.workspace === first)
        XCTAssertTrue(first.isSplit)
        XCTAssertTrue(first.activeDocument === c)
        XCTAssertTrue(first.otherSideDocument === a)
        XCTAssertTrue(window.tabs.elementsEqual([b], by: ===))
    }

    // MARK: New Window, Open in New Window

    func testNewWindowOpensWithAnEmptyTab() throws {
        let a = newTab()
        first.newWindow(nil)
        XCTAssertEqual(WorkspaceWindowController.all.count, 2)
        let window = try XCTUnwrap(WorkspaceWindowController.all.first { $0 !== first })
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(window.activeDocument?.textStorage.length, 0)
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===))
        XCTAssertFalse(window.isSidebarVisible, "a new window starts with just its tabs")
        // New tabs go to the window that opens them.
        let next = newTab(in: window)
        XCTAssertTrue(next.workspace === window)
    }

    func testOpenInNewWindow() throws {
        let url = try file("notes.txt")
        let a = newTab()
        let document = try XCTUnwrap(first.openInNewWindow(url))
        let window = try XCTUnwrap(document.workspace)
        XCTAssertTrue(window !== first)
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===))

        // Opening it again from the first window shows it where it is (no second copy).
        XCTAssertTrue(first.openFile(url) === document)
        XCTAssertTrue(document.workspace === window)
        XCTAssertEqual(WorkspaceWindowController.allTabs.filter { $0 === document }.count, 1)
        // Already alone in its window: Open in New Window just shows it.
        XCTAssertTrue(first.openInNewWindow(url) === document)
        XCTAssertEqual(WorkspaceWindowController.all.count, 2)
    }

    func testOpenInNewWindowMovesAnOpenTab() throws {
        let url = try file("open.txt")
        let a = newTab()
        let document = try XCTUnwrap(first.openFile(url))
        XCTAssertTrue(first.openInNewWindow(url) === document)
        XCTAssertTrue(document.workspace !== first)
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===))
    }

    // MARK: Closing a window

    func testClosingAWindowClosesItsTabs() throws {
        let a = newTab(), b = newTab()
        let window = try XCTUnwrap(first.moveToNewWindow([b]))
        XCTAssertFalse(window.windowShouldClose(window.window!), "Nimopad closes it itself")
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)
        XCTAssertNil(b.workspace)
        XCTAssertFalse(NSDocumentController.shared.documents.contains { $0 === b })
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===))
    }

    func testTheLastWindowOnlyHides() {
        let a = newTab()
        XCTAssertFalse(first.windowShouldClose(first.window!))
        XCTAssertTrue(first.tabs.elementsEqual([a], by: ===), "its tabs stay")
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)
        first.showWindow(nil)
    }

    func testCloseTabInAnEmptyExtraWindowClosesTheWindow() throws {
        _ = newTab()
        first.newWindow(nil)
        let window = try XCTUnwrap(WorkspaceWindowController.all.first { $0 !== first })
        window.activeDocument?.close()
        XCTAssertTrue(window.tabs.isEmpty)
        XCTAssertTrue(window.validateMenuItem(NSMenuItem(title: "", action: #selector(WorkspaceWindowController.closeTab(_:)), keyEquivalent: "")))
        window.closeTab(nil)
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)
    }

    // MARK: Session

    func testWindowsComeBackWithTheSession() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }

        let one = try XCTUnwrap(first.openFile(try file("one.txt")))
        let two = try XCTUnwrap(first.openFile(try file("two.txt")))
        let three = try XCTUnwrap(first.openFile(try file("three.txt")))
        let untitled = newTab("kept text")
        let window = try XCTUnwrap(first.moveToNewWindow([two, untitled]))
        window.activate(untitled)
        first.activate(one)
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        let state = SessionManager.shared.store.loadState().state
        XCTAssertEqual(state.tabs.count, 4, "every tab is listed (older versions open them in one window)")
        XCTAssertEqual(state.windows?.count, 1)
        XCTAssertEqual(state.windows?.first?.tabIDs, [two.sessionID, untitled.sessionID])
        XCTAssertEqual(state.windows?.first?.selectedTabID, untitled.sessionID)
        XCTAssertEqual(state.selectedTabID, one.sessionID)
        let ids = (one: one.sessionID, two: two.sessionID, three: three.sessionID, untitled: untitled.sessionID)

        // Quit: everything closes (the windows stay, as when Nimopad quits).
        first.mergeAllWindows(nil)
        first.performTabUpdates {
            for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }
        }
        XCTAssertEqual(WorkspaceWindowController.all.count, 1)

        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }
        let report = await SessionManager.shared.restoreSession()
        XCTAssertEqual(report.restoredCount, 4)
        XCTAssertEqual(WorkspaceWindowController.all.count, 2)
        XCTAssertEqual(first.tabs.map(\.sessionID), [ids.one, ids.three])
        XCTAssertEqual(first.activeDocument?.sessionID, ids.one)
        let restored = try XCTUnwrap(WorkspaceWindowController.all.first { $0 !== first })
        XCTAssertEqual(restored.tabs.map(\.sessionID), [ids.two, ids.untitled])
        XCTAssertEqual(restored.activeDocument?.sessionID, ids.untitled)
        XCTAssertEqual(restored.activeDocument?.textStorage.string, "kept text")
        XCTAssertTrue(restored.activeDocument?.editor?.view.window === restored.window)
    }

    func testSessionFromBeforeWindowsStillLoads() throws {
        let json = #"{"version":1,"tabs":[],"selectedTabID":null}"#
        let state = try JSONDecoder().decode(SessionState.self, from: Data(json.utf8))
        XCTAssertNil(state.windows)
    }
}
