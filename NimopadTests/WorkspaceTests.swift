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

    /// What a click in the sidebar does is a setting (Settings ▸ Files ▸ Tabs).
    private func withSidebarClick(_ click: EditorSettings.SidebarClick, _ body: () throws -> Void) rethrows {
        let previous = EditorSettings.sidebarClick
        EditorSettings.sidebarClick = click
        defer { EditorSettings.sidebarClick = previous }
        try body()
    }

    private func withPreviewTabs(_ body: () throws -> Void) rethrows { try withSidebarClick(.preview, body) }

    func testPreviewTabsAreTheDefault() {
        let stored = UserDefaults.standard.object(forKey: "sidebarClick")
        UserDefaults.standard.removeObject(forKey: "sidebarClick")
        defer { UserDefaults.standard.set(stored, forKey: "sidebarClick") }
        XCTAssertEqual(EditorSettings.sidebarClick, .preview)
        XCTAssertTrue(EditorSettings.previewTabs)
    }

    func testClickOpensATabSettingGivesEveryClickedFileItsOwnTab() throws { try withSidebarClick(.openTab) {
        let count = workspace.tabs.count
        workspace.sidebar.openOnSingleClick(url("query.sql"))
        workspace.sidebar.openOnSingleClick(url("README.md"))
        XCTAssertEqual(workspace.tabs.count, count + 2, "the second click opened another tab")
        let first = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "query.sql" })
        XCTAssertFalse(workspace.isPreview(first))
        XCTAssertFalse(workspace.content.tabBar.tabViews.first { $0.title == "README.md" }?.isItalic == true, "no italics")
    } }

    func testDoubleClickSettingOnlySelectsOnASingleClick() throws { try withSidebarClick(.doubleClick) {
        let count = workspace.tabs.count
        workspace.sidebar.openOnSingleClick(url("query.sql"))
        XCTAssertEqual(workspace.tabs.count, count, "a single click doesn't open it")
        let opened = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: false))   // the double-click
        XCTAssertFalse(workspace.isPreview(opened))
    } }

    func testLeavingPreviewTabsKeepsTheOpenPreview() throws {
        let previous = EditorSettings.sidebarClick
        defer { EditorSettings.sidebarClick = previous }
        EditorSettings.sidebarClick = .preview
        let preview = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: true))
        XCTAssertTrue(workspace.isPreview(preview))
        EditorSettings.sidebarClick = .openTab
        XCTAssertFalse(workspace.isPreview(preview), "it stays as a normal tab")
        _ = try XCTUnwrap(workspace.openFile(url("README.md"), preview: true))
        XCTAssertTrue(workspace.tabs.contains { $0 === preview }, "it wasn't replaced")
    }

    func testSingleClickOpensPreviewThatTheNextClickReplaces() throws { try withPreviewTabs {
        let first = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: true))
        XCTAssertTrue(workspace.isPreview(first))
        XCTAssertTrue(workspace.content.tabBar.tabViews.first { $0.title == "query.sql" }?.isItalic == true)
        let count = workspace.tabs.count
        let second = try XCTUnwrap(workspace.openFile(url("README.md"), preview: true))
        XCTAssertEqual(workspace.tabs.count, count, "the preview tab was replaced, not added")
        XCTAssertFalse(workspace.tabs.contains { $0 === first })
        XCTAssertTrue(workspace.isPreview(second))
    } }

    func testDoubleClickOrEditingKeepsThePreview() throws { try withPreviewTabs {
        let preview = try XCTUnwrap(workspace.openFile(url("query.sql"), preview: true))
        preview.editor!.textView.insertText("-- edit\n", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertFalse(workspace.isPreview(preview), "typing keeps the tab")
        let next = try XCTUnwrap(workspace.openFile(url("README.md"), preview: true))
        XCTAssertTrue(workspace.tabs.contains { $0 === preview })
        workspace.openFile(url("README.md"), preview: false)   // double-click
        XCTAssertFalse(workspace.isPreview(next))
    } }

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
        // 0.1.9: the everyday buttons; 0.2 adds Version History, 0.3 Split Editor. The rest are in Customize Toolbar.
        XCTAssertEqual(ToolStripConfig.itemIDs,
                       ["sidebar", "newTab", "open", "openFolder", "save", "undo", "redo",
                        "find", "findInFiles", "goToLine", "wordWrap", "invisibles", "preview", "split", "language",
                        "smaller", "bigger", "compare", "history", "palette"])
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
        ToolStripConfig.setLegacyListForTesting(ToolStripConfig.legacyDefaultIDs + ["compare", "findInFiles"])
        XCTAssertEqual(ToolStripConfig.itemIDs, ToolStripConfig.defaultIDs, "new default buttons appear")
        // A button removed back then stays removed.
        ToolStripConfig.setLegacyListForTesting(ToolStripConfig.legacyDefaultIDs.filter { $0 != "find" } + ["saveAs"])
        XCTAssertFalse(ToolStripConfig.itemIDs.contains("find"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("saveAs"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("findInFiles"))
    }

    func testChangesAreRememberedRelativeToTheDefaults() {
        defer { ToolStripConfig.reset() }
        ToolStripConfig.toggle("find")        // remove a default
        ToolStripConfig.toggle("saveAs")      // add an extra
        XCTAssertFalse(ToolStripConfig.itemIDs.contains("find"))
        XCTAssertTrue(ToolStripConfig.itemIDs.contains("saveAs"))
        ToolStripConfig.toggle("find")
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

    /// 0.1.9 shows a dozen buttons by default: the overflow tests turn every button on.
    private func showAllButtons() {
        for tool in StripTool.all where !ToolStripConfig.itemIDs.contains(tool.id) { ToolStripConfig.toggle(tool.id) }
    }

    func testNarrowWindowMovesWholeGroupsIntoTheOverflowMenu() {
        showAllButtons()
        defer { ToolStripConfig.reset() }
        let wide = strip.split(forWidth: 2000)
        XCTAssertTrue(wide.overflow.isEmpty, "everything fits in a wide window")
        XCTAssertEqual(Set(wide.shown), Set(ToolStripConfig.itemIDs))

        let narrow = strip.split(forWidth: 420)
        XCTAssertFalse(narrow.overflow.isEmpty)
        XCTAssertTrue(narrow.shown.contains("palette"), "the command palette stays at the right end")
        let left = narrow.shown.filter { $0 != "palette" }
        XCTAssertEqual(left + narrow.overflow, ToolStripConfig.itemIDs.filter { $0 != "palette" },
                       "nothing is lost and the order is kept: the strip, then the » menu")
        // Groups (e.g. find…go to line) are never split between the strip and the menu.
        let groupOf = Dictionary(uniqueKeysWithValues: StripTool.all.map { ($0.id, $0.group) })
        for id in narrow.overflow where id != narrow.overflow.first {
            XCTAssertFalse(left.contains { groupOf[$0] == groupOf[id] }, "group \(groupOf[id] ?? "") split")
        }
        if let first = narrow.overflow.first {
            XCTAssertFalse(left.contains { groupOf[$0] == groupOf[first] }, "group split at the edge")
        }
    }

    func testStripStaysOneRowAndOffersTheRestInAMenu() throws {
        showAllButtons()
        defer { ToolStripConfig.reset() }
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
        XCTAssertFalse(strip.overflowIDs.isEmpty)
        XCTAssertFalse(strip.overflowButton.isHidden, "» shows when buttons don't fit")
        XCTAssertLessThanOrEqual(strip.frame.height, ToolStripView.height, "never a second row")
        for id in strip.overflowIDs { XCTAssertTrue(try XCTUnwrap(strip.buttons[id]).isHidden) }
        let visible = strip.buttons.values.filter { !$0.isHidden } + [strip.overflowButton]
        for button in visible {
            XCTAssertLessThanOrEqual(button.frame.maxX, strip.bounds.width, "\(button.tool.id) is cut off")
            XCTAssertEqual(button.frame.midY, visible[0].frame.midY, accuracy: 0.5, "all on one row")
        }
        let menu = strip.makeOverflowMenu()
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       strip.overflowIDs.compactMap { StripTool.with(id: $0)?.title })
        XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil })
    }

    func testOverflowMenuItemsWork() throws {
        showAllButtons()
        defer { ToolStripConfig.reset() }
        let strip = ToolStripView(frame: NSRect(x: 0, y: 0, width: 300, height: 38))
        strip.layoutSubtreeIfNeeded()
        XCTAssertTrue(strip.overflowIDs.contains("bigger"))
        let original = EditorSettings.fontSize
        defer { EditorSettings.fontSize = original }
        EditorSettings.fontSize = 14
        let item = try XCTUnwrap(strip.makeOverflowMenu().items.first { $0.title == "Bigger Text" })
        _ = item.target?.perform(item.action, with: item)
        XCTAssertEqual(EditorSettings.fontSize, 15)
        let wrap = try XCTUnwrap(strip.makeOverflowMenu().items.first { $0.title == "Word Wrap" })
        XCTAssertEqual(wrap.state, EditorSettings.wrapLines ? .on : .off, "on/off buttons show a checkmark")
    }

    func testWindowCanBeMadeNarrowAndTheToolbarAdapts() throws {
        showAllButtons()
        defer { ToolStripConfig.reset() }
        let window = try XCTUnwrap(workspace.window)
        let original = window.frame
        defer { window.setFrame(original, display: false) }
        _ = newTab(); _ = newTab()
        var frame = window.frame
        frame.size.width = 640
        window.setFrame(frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame.width, 640, accuracy: 1, "nothing holds the window wide")
        XCTAssertFalse(strip.overflowIDs.isEmpty, "a narrow window moves buttons into »")
        XCTAssertFalse(strip.overflowButton.isHidden)
        XCTAssertLessThanOrEqual(strip.overflowButton.frame.maxX, strip.bounds.width)
        let content = workspace.content.view
        XCTAssertLessThanOrEqual(content.convert(content.bounds, to: nil).maxX, 641, "the tabs and editor fit inside the window")
    }

    func testEmptyWindowHasNoTabRow() {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        XCTAssertTrue(workspace.content.isShowingWelcome)
        XCTAssertFalse(workspace.content.showsTabRow, "no empty tab row above the start screen")
        XCTAssertTrue(strip.drawsBottomLine)
        let document = newTab()
        XCTAssertTrue(workspace.content.showsTabRow)
        XCTAssertFalse(strip.drawsBottomLine)
        document.close()
        XCTAssertFalse(workspace.content.showsTabRow)
        // With the toolbar hidden the tab row is the title bar, so it stays.
        ToolStripConfig.isVisible = false
        defer { ToolStripConfig.isVisible = true }
        XCTAssertTrue(workspace.content.showsTabRow)
    }

    func testPlusButtonFollowsTheLastTab() {
        let bar = workspace.content.tabBar
        _ = newTab()
        workspace.window?.contentView?.layoutSubtreeIfNeeded()
        let one = bar.addButtonFrame
        _ = newTab()
        workspace.window?.contentView?.layoutSubtreeIfNeeded()
        let two = bar.addButtonFrame
        XCTAssertGreaterThan(two.minX, one.minX, "+ moves right as tabs are added")
        XCTAssertLessThan(one.maxX, bar.bounds.width - 40, "+ sits next to the tabs, not at the far edge")
        for _ in 0..<30 { _ = newTab() }
        workspace.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(bar.addButtonFrame.maxX, bar.bounds.width - 9, "+ stays inside when the tabs scroll")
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
        showAllButtons()
        defer { ToolStripConfig.reset() }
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
