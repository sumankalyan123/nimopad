import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// The single workspace window: tabs (bar + sidebar), pinning, preview tabs, folders,
/// syntax colouring and themes.
@MainActor
final class WorkspaceTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try! "SELECT * FROM users;\n".write(to: folder.appendingPathComponent("query.sql"), atomically: true, encoding: .utf8)
        try! "def main():\n    return 1\n".write(to: folder.appendingPathComponent("src/app.py"), atomically: true, encoding: .utf8)
        try! "# Notes\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try! "let x: number = 1\n".write(to: folder.appendingPathComponent("main.ts"), atomically: true, encoding: .utf8)
        try! "secret".write(to: folder.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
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

    private func newTab(_ text: String = "") -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        if !text.isEmpty { document.editor!.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0)) }
        return document
    }

    private func url(_ path: String) -> URL { folder.appendingPathComponent(path) }

    // MARK: Tabs

    func testNewTabsShowInTabBarAndSidebar() {
        let a = newTab(), b = newTab()
        XCTAssertTrue(workspace.tabs.contains { $0 === a })
        XCTAssertTrue(workspace.tabs.contains { $0 === b })
        XCTAssertTrue(workspace.activeDocument === b, "the newest tab is shown")
        XCTAssertEqual(workspace.content.tabBar.tabViews.count, workspace.tabs.count)
        let outline = workspace.sidebar.outlineView
        XCTAssertGreaterThanOrEqual(outline.row(forItem: a), 0, "tab is listed in the sidebar")
        XCTAssertGreaterThanOrEqual(outline.row(forItem: b), 0)
        XCTAssertTrue(outline.selectedRowIndexes.contains(outline.row(forItem: b)), "sidebar highlights the active tab")
    }

    func testOnlyTheActiveEditorIsOnScreen() {
        let a = newTab(), b = newTab()
        XCTAssertNotNil(b.editor?.view.window)
        XCTAssertNil(a.editor?.view.window)
        workspace.activate(a)
        XCTAssertNotNil(a.editor?.view.window)
        XCTAssertNil(b.editor?.view.window)
    }

    func testClosingActiveTabShowsItsNeighbour() {
        let a = newTab(), b = newTab(), c = newTab()
        workspace.activate(b)
        b.close()
        XCTAssertFalse(workspace.tabs.contains { $0 === b })
        XCTAssertTrue(workspace.activeDocument === c || workspace.activeDocument === a)
    }

    // MARK: Pinning

    func testPinningMovesTabFirstAndShowsPin() throws {
        _ = newTab()
        let b = newTab()
        workspace.togglePin(b)
        XCTAssertTrue(workspace.tabs.first === b)
        let view = try XCTUnwrap(workspace.content.tabBar.tabViews.first)
        XCTAssertTrue(view.showsPin)
        workspace.togglePin(b)
        XCTAssertFalse(b.isPinned)
    }

    func testPinnedTabSurvivesCloseOthersAndCommandW() {
        let pinned = newTab(), other = newTab(), keep = newTab()
        workspace.togglePin(pinned)
        workspace.closeOthers(than: keep)
        XCTAssertTrue(workspace.tabs.contains { $0 === pinned })
        XCTAssertFalse(workspace.tabs.contains { $0 === other })
        workspace.activate(pinned)
        workspace.closeTab(nil)   // ⌘W
        XCTAssertTrue(workspace.tabs.contains { $0 === pinned }, "⌘W doesn't close a pinned tab")
    }

    func testDragReorderKeepsPinnedFirst() {
        let pinned = newTab(), a = newTab(), b = newTab()
        workspace.togglePin(pinned)
        workspace.move(b, to: 0)
        XCTAssertTrue(workspace.tabs.first === pinned, "unpinned tabs can't jump ahead of pinned ones")
        XCTAssertLessThan(workspace.tabs.firstIndex { $0 === b }!, workspace.tabs.firstIndex { $0 === a }!)
    }

    // MARK: Folders and preview tabs

    func testFolderTreeListsFoldersFirstAndHidesDotFiles() throws {
        let opened = try XCTUnwrap(workspace.openFolder(folder))
        XCTAssertEqual(opened.root.children.map(\.name), ["docs", "src", "main.ts", "query.sql", "README.md"])
        XCTAssertGreaterThanOrEqual(workspace.sidebar.outlineView.row(forItem: opened.root), 0)
    }

    func testSingleClickOpensPreviewThatTheNextClickReplaces() throws {
        let first = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: true))
        XCTAssertTrue(workspace.isPreview(first))
        XCTAssertTrue(workspace.content.tabBar.tabViews.first { $0.title == "query.sql" }?.isItalic == true)
        let count = workspace.tabs.count
        let second = try XCTUnwrap(workspace.openFile(url("README.md"), preview: true))
        XCTAssertEqual(workspace.tabs.count, count, "the preview tab was replaced, not added")
        XCTAssertFalse(workspace.tabs.contains { $0 === first })
        XCTAssertTrue(workspace.isPreview(second))
    }

    func testDoubleClickOrEditingKeepsThePreview() throws {
        let preview = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: true))
        preview.editor!.textView.insertText("-- edit\n", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertFalse(workspace.isPreview(preview), "typing keeps the tab")
        let next = try XCTUnwrap(workspace.openFile(url("README.md"), preview: true))
        XCTAssertTrue(workspace.tabs.contains { $0 === preview })
        workspace.openFile(url("README.md"), preview: false)   // double-click
        XCTAssertFalse(workspace.isPreview(next))
    }

    func testOpeningAnOpenFileReusesItsTab() throws {
        let a = try XCTUnwrap(workspace.openFile(url("query.sql")))
        let count = workspace.tabs.count
        let b = try XCTUnwrap(workspace.openFile(url("query.sql")))
        XCTAssertTrue(a === b)
        XCTAssertEqual(workspace.tabs.count, count)
    }

    func testTypeScriptFileOpensAsText() throws {
        // macOS thinks ".ts" is a video file; Nimopad must still open it as text.
        let document = try XCTUnwrap(workspace.openFile(url("main.ts")))
        XCTAssertEqual(document.textStorage.string, "let x: number = 1\n")
        XCTAssertEqual(document.language.id, "typescript")
    }

    func testRevealInSidebarExpandsToTheFile() throws {
        let opened = try XCTUnwrap(workspace.openFolder(folder))
        workspace.sidebar.reveal(url: url("src/app.py"))
        let outline = workspace.sidebar.outlineView
        let src = try XCTUnwrap(opened.root.child(named: "src"))
        XCTAssertTrue(outline.isItemExpanded(src))
        let selected = outline.item(atRow: outline.selectedRow) as? FileNode
        XCTAssertEqual(selected?.name, "app.py")
    }

    // MARK: Syntax colouring and themes

    func testLanguageIsDetectedAndKeywordsAreColoured() throws {
        let document = try XCTUnwrap(workspace.openFile(url("query.sql")))
        XCTAssertEqual(document.language.id, "sql")
        let editor = try XCTUnwrap(document.editor)
        editor.highlighter.highlightVisible()
        let keywordColor = editor.theme.color(for: .keyword)
        XCTAssertEqual(editor.highlighter.colorAt(0), keywordColor, "SELECT is coloured as a keyword")
        XCTAssertNil(editor.highlighter.colorAt(7), "'*' is plain")
    }

    func testChoosingALanguageRecolours() throws {
        let document = newTab("def f(): pass")
        XCTAssertEqual(document.language.id, "plain")
        document.setLanguage(.python)
        let editor = try XCTUnwrap(document.editor)
        XCTAssertEqual(editor.highlighter.language.id, "python")
        editor.highlighter.highlightVisible()
        XCTAssertEqual(editor.highlighter.colorAt(0), editor.theme.color(for: .keyword))
        document.setLanguage(nil)
        XCTAssertFalse(document.languageIsManual)
    }

    func testThemeChoiceChangesEditorColours() throws {
        let document = newTab("x")
        let editor = try XCTUnwrap(document.editor)
        let original = EditorSettings.themeChoice
        defer { EditorSettings.themeChoice = original }
        EditorSettings.themeChoice = .ink
        editor.applyTheme()
        XCTAssertEqual(editor.textView.backgroundColor, Theme.ink.background)
        EditorSettings.themeChoice = .paper
        editor.applyTheme()
        XCTAssertEqual(editor.textView.backgroundColor, Theme.paper.background)
    }

    // MARK: Session

    func testSessionRemembersPinnedTabsFoldersAndLanguage() async throws {
        let store = SessionStore(directory: folder.appendingPathComponent("session"))
        let manager = SessionManager(store: store)
        let previous = SessionManager.shared
        SessionManager.shared = manager
        defer { SessionManager.shared = previous }

        workspace.openFolder(folder)
        let pinned = newTab("pinned text")
        workspace.togglePin(pinned)
        let sql = newTab("select 1")
        sql.setLanguage(.sql)
        manager.writeNow(synchronously: true)

        let state = store.loadState().state
        XCTAssertEqual(state.folderBookmarks?.count, 1)
        XCTAssertEqual(state.tabs.first { $0.id == pinned.sessionID }?.isPinned, true)
        XCTAssertEqual(state.tabs.first { $0.id == sql.sessionID }?.languageID, "sql")
    }
}

@MainActor
final class WelcomeAndToolbarTests: XCTestCase {
    private var workspace: WorkspaceWindowController { .shared }

    override func tearDown() async throws {
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
    }

    private func newTab() -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return document
    }

    func testClosingTheLastTabShowsTheWelcomeScreen() {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        let only = newTab()
        XCTAssertFalse(workspace.content.isShowingWelcome)
        only.close()
        XCTAssertTrue(workspace.tabs.isEmpty)
        XCTAssertTrue(workspace.content.isShowingWelcome, "welcome screen instead of an empty window")
        _ = newTab()
        XCTAssertFalse(workspace.content.isShowingWelcome)
    }

    private var strip: ToolStripView { workspace.content.toolStrip }

    func testPreviewButtonFollowsTheActiveTab() throws {
        let plain = newTab()
        let button = try XCTUnwrap(strip.buttons["preview"], "preview button is in the default toolbar")
        XCTAssertFalse(button.isEnabled, "no preview for plain text")
        plain.setLanguage(.markdown)
        workspace.activate(plain)
        XCTAssertTrue(button.isEnabled)
        plain.editor?.setPreviewVisible(true)
        XCTAssertTrue(button.isOn)
        button.performClick(nil)
        XCTAssertEqual(plain.editor?.isShowingPreview, false, "the toolbar button turns the preview off again")
        XCTAssertFalse(button.isOn)
    }

    func testDefaultToolbarHasTheAgreedButtons() {
        XCTAssertEqual(ToolStripConfig.itemIDs,
                       ["sidebar", "newTab", "open", "openFolder", "save", "print",
                        "undo", "redo", "cut", "copy", "paste", "find", "findInFiles", "goToLine",
                        "wordWrap", "invisibles", "lineNumbers", "preview", "shiftLeft", "shiftRight", "language",
                        "smaller", "bigger", "compare", "pinTab", "tool.json.format", "tool.lines.sort", "tool.case.upper", "tool.case.lower",
                        "palette"])
        XCTAssertEqual(Set(strip.buttons.keys), Set(ToolStripConfig.itemIDs))
        for (id, button) in strip.buttons {
            XCTAssertNotNil(button.image, "\(id) has no icon (bad SF Symbol name?)")
        }
    }

    func testEveryButtonCanBeShownAndHidden() {
        defer { ToolStripConfig.reset() }
        for tool in StripTool.all where !ToolStripConfig.itemIDs.contains(tool.id) {
            ToolStripConfig.toggle(tool.id)
            XCTAssertNotNil(strip.buttons[tool.id]?.image, "\(tool.id) didn't appear with an icon")
        }
        XCTAssertEqual(strip.buttons.count, StripTool.all.count)
        ToolStripConfig.toggle("save")
        XCTAssertNil(strip.buttons["save"])
        ToolStripConfig.reset()
        XCTAssertNotNil(strip.buttons["save"])
        XCTAssertEqual(strip.buttons.count, ToolStripConfig.defaultIDs.count)
    }

    func testOldSavedListStillGetsNewDefaultButtons() {
        defer { ToolStripConfig.reset() }
        // An earlier version saved the whole list after the user added Copy and Go to Line.
        ToolStripConfig.setLegacyListForTesting(ToolStripConfig.legacyDefaultIDs + ["copy", "goToLine"])
        XCTAssertEqual(ToolStripConfig.itemIDs, ToolStripConfig.defaultIDs, "new default buttons appear")
        // A button removed back then stays removed.
        ToolStripConfig.setLegacyListForTesting(ToolStripConfig.legacyDefaultIDs.filter { $0 != "find" } + ["saveAs"])
        XCTAssertFalse(ToolStripConfig.itemIDs.contains("find"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("saveAs"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("undo"))
    }

    func testChangesAreRememberedRelativeToTheDefaults() {
        defer { ToolStripConfig.reset() }
        ToolStripConfig.toggle("undo")        // remove a default
        ToolStripConfig.toggle("saveAs")      // add an extra
        XCTAssertFalse(ToolStripConfig.itemIDs.contains("undo"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("saveAs"))
        ToolStripConfig.toggle("undo")
        ToolStripConfig.toggle("saveAs")
        XCTAssertEqual(ToolStripConfig.itemIDs, ToolStripConfig.defaultIDs, "toggling back = the defaults again")
    }

    func testButtonsMenuListsEveryButtonWithCheckmarks() {
        let menu = ToolStripMenu.shared.makeMenu()
        let save = menu.items.first { $0.title == "Save" }
        XCTAssertEqual(save?.state, .on)
        XCTAssertEqual(menu.items.first { $0.title == "Save As" }?.state, .off)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.count, StripTool.all.count + 2)
    }

    func testNarrowWindowWrapsWholeGroupsOntoMoreRows() {
        XCTAssertEqual(strip.rows(forWidth: 2000).count, 1, "everything fits on one row in a wide window")
        let rows = strip.rows(forWidth: 420)
        XCTAssertGreaterThan(rows.count, 1)
        XCTAssertEqual(rows.flatMap { $0 }, ToolStripConfig.itemIDs.filter { $0 != "palette" },
                       "every button is still there, in order — nothing hidden")
        for (index, row) in rows.enumerated() {
            let width = CGFloat(row.count) * (ToolStripView.buttonSize + ToolStripView.spacing)
            XCTAssertLessThanOrEqual(width, 420, "row \(index) is too wide")
        }
        // Groups (e.g. undo…paste) are never split between rows when they fit on one.
        let groupOf = Dictionary(uniqueKeysWithValues: StripTool.all.map { ($0.id, $0.group) })
        let rowOf = Dictionary(uniqueKeysWithValues: rows.enumerated().flatMap { index, row in row.map { ($0, index) } })
        for group in Set(groupOf.values) where group != "end" {
            let rowsUsed = Set(ToolStripConfig.itemIDs.filter { groupOf[$0] == group }.compactMap { rowOf[$0] })
            XCTAssertLessThanOrEqual(rowsUsed.count, 1, "group \(group) split across rows")
        }
        XCTAssertGreaterThan(ToolStripView.height(rows: 2), ToolStripView.height(rows: 1))
        XCTAssertEqual(ToolStripView.height(rows: 1), ToolStripView.height)
    }

    func testStripGetsTallerWhenItWraps() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let strip = ToolStripView()
        strip.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(strip)
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            strip.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
        ])
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(strip.rows.count, 1)
        let expectation = expectation(description: "height updates")
        DispatchQueue.main.async {
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(strip.frame.height, ToolStripView.height)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)
    }

    func testWordWrapButtonFollowsTheSetting() throws {
        let button = try XCTUnwrap(strip.buttons["wordWrap"])
        let original = EditorSettings.wrapLines
        defer { EditorSettings.wrapLines = original }
        EditorSettings.wrapLines = true
        XCTAssertTrue(button.isOn)
        button.performClick(nil)
        XCTAssertFalse(EditorSettings.wrapLines)
        XCTAssertFalse(button.isOn)
    }

    func testTextSizeButtonsChangeTheFontSize() throws {
        let original = EditorSettings.fontSize
        defer { EditorSettings.fontSize = original }
        EditorSettings.fontSize = 14
        try XCTUnwrap(strip.buttons["bigger"]).performClick(nil)
        XCTAssertEqual(EditorSettings.fontSize, 15)
        try XCTUnwrap(strip.buttons["smaller"]).performClick(nil)
        try XCTUnwrap(strip.buttons["smaller"]).performClick(nil)
        XCTAssertEqual(EditorSettings.fontSize, 13)
    }

    func testHidingTheToolbarMovesTabsIntoTheTitleBar() {
        defer { ToolStripConfig.isVisible = true }
        XCTAssertFalse(workspace.content.tabsInTitleBar, "tabs sit under the toolbar")
        ToolStripConfig.isVisible = false
        XCTAssertTrue(workspace.content.tabsInTitleBar)
        ToolStripConfig.isVisible = true
        XCTAssertFalse(workspace.content.tabsInTitleBar)
    }

    func testToolbarTextToolRunsOnTheActiveTab() throws {
        defer { ToolStripConfig.reset() }
        let document = newTab()
        document.editor?.textView.string = "hello"
        if !ToolStripConfig.itemIDs.contains("tool.case.upper") { ToolStripConfig.toggle("tool.case.upper") }
        try XCTUnwrap(strip.buttons["tool.case.upper"]).performClick(nil)
        XCTAssertEqual(document.editor?.textView.string, "HELLO")
    }

    func testTabViewsFollowDocumentsThroughReorderAndClose() {
        let a = newTab(), b = newTab(), c = newTab()
        let bar = workspace.content.tabBar
        let viewForB = bar.tabViews.first { $0.document === b }
        workspace.move(c, to: 0)
        XCTAssertTrue(bar.tabViews.first { $0.document === b } === viewForB, "a tab keeps its view when others move")
        b.close()
        XCTAssertEqual(bar.tabViews.count, workspace.tabs.count)
        XCTAssertFalse(bar.tabViews.contains { $0.document === b })
        _ = a
    }
}
