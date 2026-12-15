import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Split view (two tabs side by side under one tab bar) and picking several tabs.
@MainActor
final class SplitViewTests: XCTestCase {
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        workspace.closeSplit()
        workspace.clearTabSelection()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
    }

    private func newTab(_ text: String = "") -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        if !text.isEmpty { document.editor!.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0)) }
        return document
    }

    private var content: WorkspaceContentViewController { workspace.content }

    // MARK: Split view

    func testSplitEditorShowsThePreviousTabBesideTheActiveOne() {
        let a = newTab("a"), b = newTab("b"), c = newTab("c")
        workspace.activate(a)
        workspace.activate(c)   // a was the tab before c
        XCTAssertFalse(workspace.isSplit)
        workspace.toggleSplitEditor(nil)
        XCTAssertTrue(workspace.isSplit)
        XCTAssertTrue(content.editor(inPane: 0) === c.editor, "the tab you were in stays on the left")
        XCTAssertTrue(content.editor(inPane: 1) === a.editor, "the tab you had before opens on the right")
        XCTAssertTrue(workspace.activeDocument === a, "the new side gets the focus")
        XCTAssertTrue(workspace.otherSideDocument === c)
        XCTAssertNotNil(a.editor?.view.window)
        XCTAssertNotNil(c.editor?.view.window)
        XCTAssertNil(b.editor?.view.window)
        XCTAssertTrue(content.isPaneDimmed(0), "the side without focus is dimmed")
        XCTAssertFalse(content.isPaneDimmed(1))
        XCTAssertTrue(workspace.window?.firstResponder === a.editor?.textView)

        workspace.toggleSplitEditor(nil)
        XCTAssertFalse(workspace.isSplit)
        XCTAssertTrue(workspace.activeDocument === a, "the focused tab stays")
        XCTAssertNil(workspace.otherSideDocument)
        XCTAssertNil(c.editor?.view.window)
        XCTAssertFalse(content.isPaneDimmed(0))
    }

    func testSplitWithOneTabOpensAnEmptyTabBeside() {
        let a = newTab("only")
        workspace.toggleSplitEditor(nil)
        XCTAssertTrue(workspace.isSplit)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertTrue(content.editor(inPane: 0) === a.editor)
        XCTAssertTrue(workspace.activeDocument !== a)
        XCTAssertTrue(content.editor(inPane: 1) === workspace.activeDocument?.editor)
        XCTAssertEqual(workspace.activeDocument?.textStorage.length, 0)
    }

    func testClickingTheOtherSidesTabMovesTheFocusThere() {
        let a = newTab(), b = newTab()
        workspace.showSideBySide(a, b)
        XCTAssertTrue(workspace.activeDocument === a)
        workspace.activate(b)
        XCTAssertTrue(workspace.activeDocument === b)
        XCTAssertTrue(workspace.otherSideDocument === a)
        XCTAssertTrue(content.editor(inPane: 0) === a.editor, "nothing moves")
        XCTAssertTrue(content.editor(inPane: 1) === b.editor)
        XCTAssertTrue(content.isPaneDimmed(0))
        XCTAssertFalse(content.isPaneDimmed(1))
    }

    func testTypingInTheOtherSideMakesItsTabActive() {
        let a = newTab("left"), b = newTab("right")
        workspace.showSideBySide(a, b)
        XCTAssertTrue(workspace.activeDocument === a)
        // A click in the right side's text gives it the keyboard.
        workspace.window?.makeFirstResponder(b.editor?.textView)
        XCTAssertTrue(workspace.activeDocument === b)
        XCTAssertTrue(workspace.otherSideDocument === a)
        XCTAssertTrue(workspace.content.statusBar === b.editor?.statusBar)
        XCTAssertNil(a.editor?.statusBar)
        XCTAssertTrue(workspace.window?.firstResponder === b.editor?.textView, "the click's focus is kept")
    }

    func testAnotherTabReplacesOnlyTheFocusedSide() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.showSideBySide(a, b)
        workspace.activate(c)
        XCTAssertTrue(content.editor(inPane: 0) === c.editor)
        XCTAssertTrue(content.editor(inPane: 1) === b.editor)
        XCTAssertNil(a.editor?.view.window)
    }

    func testClosingTheOtherSidesTabEndsTheSplit() {
        let a = newTab(), b = newTab()
        workspace.showSideBySide(a, b)
        b.close()
        XCTAssertFalse(workspace.isSplit)
        XCTAssertTrue(workspace.activeDocument === a)
        XCTAssertNotNil(a.editor?.view.window)
    }

    func testClosingTheFocusedTabShowsAnotherTabOnThatSide() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.showSideBySide(a, b)   // a left (focused), b right; c not shown
        a.close()
        XCTAssertTrue(workspace.isSplit)
        XCTAssertTrue(workspace.activeDocument === c, "not the tab already on the other side")
        XCTAssertTrue(content.editor(inPane: 0) === c.editor)
        XCTAssertTrue(content.editor(inPane: 1) === b.editor)
    }

    func testClosingTheFocusedTabWhenOnlyTheOtherIsLeft() {
        let a = newTab(), b = newTab()
        workspace.showSideBySide(a, b)
        a.close()
        XCTAssertFalse(workspace.isSplit)
        XCTAssertTrue(workspace.activeDocument === b)
        XCTAssertTrue(content.editor(inPane: 0) === b.editor)
        XCTAssertNotNil(b.editor?.view.window)
    }

    func testAPreviewTabOnTheOtherSideIsReplacedCleanly() throws {
        let previous = EditorSettings.sidebarClick
        EditorSettings.sidebarClick = .preview
        defer { EditorSettings.sidebarClick = previous }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["one.txt", "two.txt"] { try name.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let a = newTab("a")
        let one = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("one.txt"), preview: true))
        workspace.showSideBySide(a, one)   // the preview tab on the right, focus on the left
        let two = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("two.txt"), preview: true))
        XCTAssertFalse(workspace.tabs.contains { $0 === one })
        XCTAssertNil(one.editor?.view.window, "the replaced tab's editor is gone")
        XCTAssertFalse(workspace.isSplit)
        XCTAssertTrue(workspace.activeDocument === two)
    }

    func testSwapSidesKeepsTheFocusWithTheSameTab() {
        let a = newTab(), b = newTab()
        workspace.showSideBySide(a, b)
        workspace.swapSides()
        XCTAssertTrue(content.editor(inPane: 0) === b.editor)
        XCTAssertTrue(content.editor(inPane: 1) === a.editor)
        XCTAssertTrue(workspace.activeDocument === a)
        XCTAssertTrue(workspace.isActiveOnRight)
    }

    func testDroppingATabOnTheRightHalfOpensItBeside() {
        let a = newTab(), b = newTab()
        workspace.activate(a)
        let area = content.editorArea
        area.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.side(at: NSPoint(x: area.bounds.maxX - 20, y: 50)), 1)
        XCTAssertEqual(area.side(at: NSPoint(x: 20, y: 50)), 0)
        area.onDropTab?(b.sessionID.uuidString, 1)
        XCTAssertTrue(workspace.isSplit)
        XCTAssertTrue(content.editor(inPane: 0) === a.editor)
        XCTAssertTrue(content.editor(inPane: 1) === b.editor)
        XCTAssertTrue(workspace.activeDocument === b)
        // Dropping the right side's tab on the left: the two trade places.
        area.layoutSubtreeIfNeeded()
        area.onDropTab?(b.sessionID.uuidString, 0)
        XCTAssertTrue(content.editor(inPane: 0) === b.editor)
        XCTAssertTrue(content.editor(inPane: 1) === a.editor)
    }

    func testTabMenuOffersTheSplitAndTabsShowTheirSide() {
        let a = newTab(), b = newTab()
        workspace.activate(a)
        let titles = { (document: TextDocument) in
            TabMenu.menu(for: document, workspace: self.workspace).items.map(\.title)
        }
        XCTAssertTrue(titles(b).contains("Open to the Side"))
        workspace.showOnOtherSide(b)
        XCTAssertTrue(workspace.isSplit)
        XCTAssertTrue(titles(b).contains("Swap Sides"))
        XCTAssertTrue(titles(a).contains("Close Split View"))
        let bar = content.tabBar
        XCTAssertTrue(bar.tabViews.first { $0.document === a }?.isOtherSideTab == true, "a shows it's on the other side")
        XCTAssertEqual(bar.tabViews.filter(\.isOtherSideTab).count, 1)
        XCTAssertEqual(bar.tabViews.filter(\.isActiveTab).count, 1)
    }

    func testMenuTitlesFollowTheSplit() {
        _ = newTab(); _ = newTab()
        let item = NSMenuItem(title: "", action: #selector(WorkspaceWindowController.toggleSplitEditor(_:)), keyEquivalent: "")
        XCTAssertTrue(workspace.validateMenuItem(item))
        XCTAssertEqual(item.title, "Split Editor")
        workspace.toggleSplitEditor(nil)
        _ = workspace.validateMenuItem(item)
        XCTAssertEqual(item.title, "Close Split View")
        let focus = NSMenuItem(title: "", action: #selector(WorkspaceWindowController.focusOtherSide(_:)), keyEquivalent: "")
        XCTAssertTrue(workspace.validateMenuItem(focus))
        let other = workspace.otherSideDocument
        workspace.focusOtherSide(nil)
        XCTAssertTrue(workspace.activeDocument === other)
    }

    func testTheSplitIsSavedWithTheSession() {
        let a = newTab(), b = newTab()
        workspace.showSideBySide(a, b)
        workspace.activate(b)
        XCTAssertTrue(workspace.otherSideDocument === a)
        XCTAssertTrue(workspace.isActiveOnRight)
        workspace.closeSplit()
        workspace.activate(a)
        // Bringing it back: a on the left, b (selected) on the right.
        workspace.activate(b)
        workspace.restoreSplit(other: a, activeOnRight: true)
        XCTAssertTrue(content.editor(inPane: 0) === a.editor)
        XCTAssertTrue(content.editor(inPane: 1) === b.editor)
        XCTAssertTrue(workspace.activeDocument === b)
    }

    // MARK: Picking several tabs

    func testCommandClickPicksTabsAndTheMenuActsOnAll() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.activate(a)
        workspace.toggleTabSelection(c)
        XCTAssertEqual(workspace.selectedTabs.map(ObjectIdentifier.init), [a, c].map(ObjectIdentifier.init))
        XCTAssertTrue(content.tabBar.tabViews.first { $0.document === c }?.isSelectedTab == true)
        XCTAssertFalse(content.tabBar.tabViews.first { $0.document === b }?.isSelectedTab == true)
        let titles = TabMenu.menu(forSelection: workspace.selectedTabs, workspace: workspace).items.map(\.title)
        XCTAssertTrue(titles.contains("Close 2 Tabs"))
        XCTAssertTrue(titles.contains("Show Side by Side"))
        XCTAssertTrue(titles.contains("Compare These Tabs"))
        XCTAssertTrue(titles.contains("Pin 2 Tabs"))
        // ⌘-click again takes it out.
        workspace.toggleTabSelection(c)
        XCTAssertTrue(workspace.selectedTabs.isEmpty)
    }

    func testShiftClickPicksARunAndCommandWClosesThem() {
        let a = newTab(), b = newTab(), c = newTab(), d = newTab()
        workspace.activate(b)
        workspace.selectTabs(through: d)
        XCTAssertEqual(workspace.selectedTabs.count, 3)
        let close = NSMenuItem(title: "", action: #selector(WorkspaceWindowController.closeTab(_:)), keyEquivalent: "")
        _ = workspace.validateMenuItem(close)
        XCTAssertEqual(close.title, "Close 3 Tabs")
        workspace.closeTab(nil)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertTrue(workspace.tabs.first === a)
        XCTAssertFalse([b, c, d].contains { doc in workspace.tabs.contains { $0 === doc } })
    }

    func testShowingAnotherTabDropsThePicks() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.activate(a)
        workspace.toggleTabSelection(b)
        workspace.activate(c)
        XCTAssertTrue(workspace.selectedTabs.isEmpty)
    }

    func testPinSeveralAndCloseTheOthers() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.activate(a)
        workspace.toggleTabSelection(b)
        workspace.setPinned(true, workspace.selectedTabs)
        XCTAssertTrue(a.isPinned && b.isPinned)
        XCTAssertTrue(workspace.tabs.prefix(2).allSatisfy(\.isPinned))
        workspace.setPinned(false, [a, b])
        workspace.closeAll(except: [a, b])
        XCTAssertFalse(workspace.tabs.contains { $0 === c })
        XCTAssertEqual(workspace.tabs.count, 2)
    }

    func testOldSessionsWithoutASplitStillLoad() throws {
        let json = #"{"version":1,"tabs":[],"sidebarWidth":240}"#
        let state = try JSONDecoder().decode(SessionState.self, from: Data(json.utf8))
        XCTAssertNil(state.splitTabID)
        XCTAssertNil(state.selectedTabOnRight)
    }
}
