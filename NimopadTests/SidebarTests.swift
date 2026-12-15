import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// The redesigned sidebar: grid and indent guides, the tree following the active tab,
/// Open Tabs folding, file actions (new, rename, duplicate, move, trash), refresh,
/// filter highlights, and lining up with the tab bar.
@MainActor
final class SidebarTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private var sidebar: SidebarViewController { workspace.sidebar }
    private var outline: SidebarOutlineView { sidebar.outlineView }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sb-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["src/util", "docs", "build/out"] {
            try fm.createDirectory(at: folder.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try "print(1)\n".write(to: url("src/app.py"), atomically: true, encoding: .utf8)
        try "export {}\n".write(to: url("src/util/helpers.js"), atomically: true, encoding: .utf8)
        try "# Guide\n".write(to: url("docs/guide.md"), atomically: true, encoding: .utf8)
        try "# Readme\n".write(to: url("README.md"), atomically: true, encoding: .utf8)
        workspace.showWindow(nil)
        SidebarViewController.openTabsCollapsed = false
    }

    override func tearDown() async throws {
        sidebar.clearFilter()
        SidebarViewController.openTabsCollapsed = false
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ path: String) -> URL { folder.appendingPathComponent(path) }

    private func open() throws -> WorkspaceFolder { try XCTUnwrap(workspace.openFolder(folder)) }

    private func node(_ path: String, in root: FileNode) -> FileNode? {
        var node: FileNode? = root
        for part in path.split(separator: "/") { node = node?.child(named: String(part)) }
        return node
    }

    private var selectedItem: Any? { outline.item(atRow: outline.selectedRow) }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

    // MARK: Empty state

    func testEmptySidebarShowsOnlyTheOpenFolderMessage() throws {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        XCTAssertTrue(workspace.tabs.isEmpty && workspace.folders.isEmpty)
        let items = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) }
        XCTAssertEqual(items.count, 1, "just the No folder open message (no Open Tabs 0)")
        XCTAssertTrue(items.first is SidebarPlaceholder)
        XCTAssertFalse(sidebar.isShowingFilterBox, "nothing to filter yet")
        XCTAssertFalse(sidebar.isShowingBottomBar, "the message already has Open Folder…")

        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        XCTAssertTrue(sidebar.isShowingFilterBox, "tabs can be filtered")
        XCTAssertGreaterThanOrEqual(outline.row(forItem: document), 0, "Open Tabs appears with the tab")
        XCTAssertFalse(sidebar.isShowingBottomBar)

        _ = try open()
        XCTAssertTrue(sidebar.isShowingBottomBar, "add another folder from the bottom bar")
        document.close()
        XCTAssertTrue(sidebar.isShowingFilterBox, "a folder can be filtered")
        XCTAssertFalse((0..<outline.numberOfRows).contains { outline.item(atRow: $0) is SidebarSection },
                       "Open Tabs goes away with the last tab")
    }

    func testHiddenFilterBoxNeverKeepsTheFocus() {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        sidebar.focusFilter()
        XCTAssertFalse(workspace.window?.firstResponder === sidebar.filterField.currentEditor())
    }

    // MARK: Look

    func testRowsSitOnTheGridWithGuidesPerLevel() throws {
        let root = try open().root
        let src = try XCTUnwrap(node("src", in: root))
        outline.expandItem(src)
        let util = try XCTUnwrap(node("src/util", in: root))
        outline.expandItem(util)
        let helpers = try XCTUnwrap(node("src/util/helpers.js", in: root))

        func x(_ item: Any) -> CGFloat { outline.frameOfCell(atColumn: 0, row: outline.row(forItem: item)).minX }
        XCTAssertEqual(x(root), SidebarMetrics.inset, "headers start at the grid's first column")
        XCTAssertEqual(x(src), SidebarMetrics.inset, "top-level files line up under the header")
        XCTAssertEqual(x(util), SidebarMetrics.inset + SidebarMetrics.indent)
        XCTAssertEqual(x(helpers), SidebarMetrics.inset + 2 * SidebarMetrics.indent)
        XCTAssertEqual(outline.frameOfOutlineCell(atRow: outline.row(forItem: src)), .zero, "no AppKit triangles")
        let rowView = try XCTUnwrap(outline.rowView(atRow: outline.row(forItem: helpers), makeIfNecessary: true) as? SidebarRowView)
        XCTAssertEqual(rowView.guideCount, 2, "one guide for src, one for util")
    }

    func testSidebarTextIsNotBlendedWithTheBlur() throws {
        // A vibrant appearance blends labels with the window blur (names came out dim).
        // (On macOS 26 the split view wraps sidebars in a vibrant glass view; ours opts out.)
        XCTAssertFalse(sidebar.view.effectiveAppearance.allowsVibrancy)
        XCTAssertFalse(outline.effectiveAppearance.allowsVibrancy)
        XCTAssertFalse(sidebar.filterField.effectiveAppearance.allowsVibrancy)
        XCTAssertEqual(sidebar.view.effectiveAppearance.isDark, NSApp.effectiveAppearance.isDark, "still follows light/dark")
    }

    func testBuildFoldersAreQuiet() throws {
        let root = try open().root
        XCTAssertTrue(try XCTUnwrap(node("build", in: root)).isQuiet)
        XCTAssertTrue(try XCTUnwrap(node("build/out", in: root)).isQuiet, "everything inside too")
        XCTAssertFalse(try XCTUnwrap(node("src", in: root)).isQuiet)
    }

    func testFileIconsUseBadgesForLanguagesAndCalmFolders() {
        XCTAssertEqual(FileIcon.style(for: URL(fileURLWithPath: "/a.py"), isDirectory: false).0, .badge("PY"))
        XCTAssertEqual(FileIcon.style(for: URL(fileURLWithPath: "/a.swift"), isDirectory: false).0, .symbol("swift"))
        XCTAssertEqual(FileIcon.style(for: URL(fileURLWithPath: "/README.md"), isDirectory: false).0, .symbol("book.closed"))
        XCTAssertEqual(FileIcon.style(for: URL(fileURLWithPath: "/notes.md"), isDirectory: false).0, .badge("MD"))
        XCTAssertNotNil(FileIcon.image(for: URL(fileURLWithPath: "/a.ts")))
        XCTAssertEqual(FileIcon.style(for: URL(fileURLWithPath: "/src"), isDirectory: true).0, .symbol("folder.fill"))
    }

    // MARK: Following the active tab

    func testTreeOpensToTheActiveFileAndSelectsIt() throws {
        let root = try open().root
        workspace.openFile(url("src/util/helpers.js"))
        let src = try XCTUnwrap(node("src", in: root))
        XCTAssertTrue(outline.isItemExpanded(src))
        XCTAssertTrue(outline.isItemExpanded(try XCTUnwrap(node("src/util", in: root))))
        XCTAssertEqual((selectedItem as? FileNode)?.name, "helpers.js", "the file is highlighted in the tree")

        workspace.openFile(url("README.md"))
        XCTAssertEqual((selectedItem as? FileNode)?.name, "README.md", "switching tabs moves the highlight")
    }

    func testFoldersYouCloseStayClosedWhileEditing() throws {
        let root = try open().root
        let document = try XCTUnwrap(workspace.openFile(url("src/app.py")))
        let src = try XCTUnwrap(node("src", in: root))
        outline.collapseItem(src)
        document.updateChangeCount(.changeDone)     // tab state changes → sidebar reloads
        workspace.documentStateDidChange(document)
        XCTAssertFalse(outline.isItemExpanded(src), "an edit doesn't re-open the folder")
        XCTAssertTrue(selectedItem as AnyObject === document, "the Open Tabs row is highlighted instead")
    }

    func testOpenTabsFoldsAway() {
        let a = TextDocument()
        NSDocumentController.shared.addDocument(a)
        a.makeWindowControllers()
        a.showWindows()
        XCTAssertGreaterThanOrEqual(outline.row(forItem: a), 0)
        SidebarViewController.openTabsCollapsed = true
        sidebar.reloadFolders(expanding: nil)
        XCTAssertEqual(outline.row(forItem: a), -1, "folded: its rows are hidden")
        SidebarViewController.openTabsCollapsed = false
        sidebar.reloadFolders(expanding: nil)
        XCTAssertGreaterThanOrEqual(outline.row(forItem: a), 0)
    }

    // MARK: File actions

    func testNewFileAndFolderGetFreeNames() throws {
        let root = try open().root
        let first = try sidebar.createFile(in: root)
        let second = try sidebar.createFile(in: root)
        XCTAssertEqual(first.name, "untitled.txt")
        XCTAssertEqual(second.name, "untitled 2.txt")
        XCTAssertTrue(exists("untitled 2.txt"))
        XCTAssertGreaterThanOrEqual(outline.row(forItem: second), 0, "shown in the tree")

        let docs = try XCTUnwrap(node("docs", in: root))
        let newFolder = try sidebar.createFolder(in: docs)
        XCTAssertEqual(newFolder.name, "New Folder")
        XCTAssertTrue(outline.isItemExpanded(docs), "the folder opens to show it")
        XCTAssertGreaterThanOrEqual(outline.row(forItem: newFolder), 0)
    }

    func testRenameMovesTheFileAndItsTab() throws {
        let root = try open().root
        let document = try XCTUnwrap(workspace.openFile(url("src/app.py")))
        let file = try XCTUnwrap(node("src/app.py", in: root))
        try sidebar.rename(file, to: "main.py")
        XCTAssertFalse(exists("src/app.py"))
        XCTAssertTrue(exists("src/main.py"))
        XCTAssertEqual(file.name, "main.py", "the same row, renamed")
        XCTAssertEqual(document.fileURL?.lastPathComponent, "main.py", "the open tab follows the file")
        XCTAssertTrue(workspace.content.tabBar.tabViews.contains { $0.title == "main.py" })

        try sidebar.rename(file, to: "Main.py")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url("src").path).filter { $0.hasSuffix(".py") }, ["Main.py"],
                       "a change of case alone works too")
    }

    func testRenamingAFolderMovesTabsInside() throws {
        let root = try open().root
        let document = try XCTUnwrap(workspace.openFile(url("src/util/helpers.js")))
        try sidebar.rename(try XCTUnwrap(node("src/util", in: root)), to: "lib")
        XCTAssertEqual(document.fileURL?.standardizedFileURL.path, url("src/lib/helpers.js").standardizedFileURL.path)
        XCTAssertNotNil(node("src/lib/helpers.js", in: root))
    }

    func testRenameRefusesBadOrTakenNames() throws {
        let root = try open().root
        let readme = try XCTUnwrap(node("README.md", in: root))
        XCTAssertThrowsError(try sidebar.rename(readme, to: "a/b.md"))
        XCTAssertThrowsError(try sidebar.rename(readme, to: "  "))
        XCTAssertThrowsError(try sidebar.rename(readme, to: "docs"), "a folder already has that name")
        XCTAssertTrue(exists("README.md"), "nothing changed")
    }

    func testDuplicateAndTrash() throws {
        let root = try open().root
        let readme = try XCTUnwrap(node("README.md", in: root))
        let copy = try sidebar.duplicateItem(readme)
        XCTAssertEqual(copy.name, "README copy.md")
        XCTAssertEqual(try String(contentsOf: copy.url, encoding: .utf8), "# Readme\n")

        try sidebar.moveToTrash([copy])
        XCTAssertFalse(exists("README copy.md"))
        XCTAssertNil(root.child(named: "README copy.md"), "gone from the tree")
        XCTAssertEqual(outline.row(forItem: copy), -1)
    }

    func testDraggingAFileIntoAFolderMovesIt() throws {
        let root = try open().root
        let document = try XCTUnwrap(workspace.openFile(url("README.md")))
        let docs = try XCTUnwrap(node("docs", in: root))
        try sidebar.move([url("README.md")], into: docs)
        XCTAssertTrue(exists("docs/README.md"))
        XCTAssertFalse(exists("README.md"))
        XCTAssertEqual(document.fileURL?.standardizedFileURL.path, url("docs/README.md").standardizedFileURL.path)
        // Moving it back where a file of that name now exists fails:
        try "x".write(to: url("README.md"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try sidebar.move([url("docs/README.md")], into: root), "names never overwrite")
    }

    func testFilesDroppedFromFinderAreCopiedWithFreeNames() throws {
        let root = try open().root
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString).md")
        try "dropped".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        let docs = try XCTUnwrap(node("docs", in: root))
        try sidebar.copy([outside], into: docs)
        try sidebar.copy([outside], into: docs)
        let names = try FileManager.default.contentsOfDirectory(atPath: url("docs").path)
        XCTAssertTrue(names.contains(outside.lastPathComponent))
        XCTAssertEqual(names.count, 3, "guide.md + the drop + a numbered second copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "the original stays where it was")
    }

    func testRefreshPicksUpOutsideChangesAndKeepsFoldersOpen() throws {
        let root = try open().root
        let src = try XCTUnwrap(node("src", in: root))
        outline.expandItem(src)
        try "x".write(to: url("src/new.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: url("src/app.py"))
        sidebar.refreshFolders()
        XCTAssertTrue(outline.isItemExpanded(src), "still open")
        XCTAssertTrue(src === node("src", in: root), "same node kept")
        XCTAssertEqual(src.children.map(\.name), ["util", "new.txt"])
        XCTAssertGreaterThanOrEqual(outline.row(forItem: try XCTUnwrap(src.child(named: "new.txt"))), 0)
    }

    // MARK: Filter

    func testFilterResultsKnowWhichLettersMatched() throws {
        _ = try open()
        sidebar.applyFilter("hlp", waitForScan: true)
        let match = try XCTUnwrap(sidebar.visibleFilterItems.first as? FilterMatch)
        XCTAssertEqual(match.url.lastPathComponent, "helpers.js")
        XCTAssertEqual(match.highlights, [0, 2, 3])
        sidebar.applyFilter("zzzz", waitForScan: true)
        let placeholders = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarPlaceholder }
        XCTAssertEqual(placeholders.map(\.kind), [.noMatches], "says nothing matched")
    }

    func testFilterUnderstandsWordsWildcardsRegexAndExclusions() throws {
        _ = try open()
        func names(_ query: String) -> Set<String> {
            sidebar.applyFilter(query, waitForScan: true)
            return Set(sidebar.visibleFilterItems.compactMap { ($0 as? FilterMatch)?.url.lastPathComponent })
        }
        XCTAssertEqual(names("*.md"), ["README.md", "guide.md"])
        XCTAssertEqual(names(".md !docs/"), ["README.md"])
        XCTAssertEqual(names("util help"), ["helpers.js"], "words in any order; a folder counts")
        XCTAssertEqual(names("/^(app|helpers)\\./"), ["app.py", "helpers.js"])
        XCTAssertEqual(names("^read"), ["README.md"])
        // A regular expression that isn't finished says so instead of just "no files".
        sidebar.applyFilter("/[a-", waitForScan: true)
        let placeholders = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarPlaceholder }
        XCTAssertEqual(placeholders.map(\.kind), [.noMatches])
        let row = outline.row(forItem: try XCTUnwrap(placeholders.first))
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
        let text = cell.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined()
        XCTAssertTrue(text.contains("isn't a valid regular expression"), text)
    }

    func testEmptySidebarOffersToOpenAFolder() throws {
        for folder in workspace.folders { workspace.closeFolder(folder) }
        let placeholders = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarPlaceholder }
        XCTAssertEqual(placeholders.map(\.kind), [.noFolder])
        let row = outline.row(forItem: try XCTUnwrap(placeholders.first))
        let empty = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarEmptyState)
        XCTAssertEqual(empty.openButtonForTesting.title, "Open Folder…")
    }

    func testEmptySidebarListsRecentFoldersAndOpensThem() throws {
        for folder in workspace.folders { workspace.closeFolder(folder) }
        NSDocumentController.shared.noteNewRecentDocumentURL(folder)
        let empty = SidebarEmptyState(recent: SidebarEmptyState.recentFolders)
        let rows = empty.recentRowsForTesting
        XCTAssertEqual(rows.first?.url.standardizedFileURL.path, folder.standardizedFileURL.path, "the newest first")
        XCTAssertLessThanOrEqual(rows.count, SidebarEmptyState.maxRecent)
        var opened: [URL] = []
        empty.onOpen = { opened += $0 }
        XCTAssertTrue(rows[0].accessibilityPerformPress())
        XCTAssertEqual(opened.map(\.lastPathComponent), [folder.lastPathComponent])
        XCTAssertEqual(empty.tipRowsForTesting.count, SidebarEmptyState.tips.count, "tips fill the space below")
        XCTAssertTrue(rows[0].toolTip?.hasSuffix("/" + folder.lastPathComponent) == true, "the whole path on hover")
        XCTAssertEqual(RecentFolderRow.placeName(of: URL(fileURLWithPath: "/Volumes/Work/projects/api")), "projects", "just the folder it's in")
        XCTAssertEqual(RecentFolderRow.placeName(of: URL(fileURLWithPath: "/api")), "/")
        XCTAssertGreaterThan(SidebarEmptyState.height(recentCount: 0), 244, "room for the tips")
        XCTAssertGreaterThan(SidebarEmptyState.height(recentCount: 3), SidebarEmptyState.height(recentCount: 1))
    }

    func testStartScreenLeavesFoldersToTheSidebar() throws {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        for open in workspace.folders { workspace.closeFolder(open) }
        workspace.showWelcome()
        workspace.showSidebar()
        XCTAssertTrue(workspace.isSidebarVisible)
        XCTAssertFalse(workspace.content.welcomeShowsFolders, "the sidebar's card has Open Folder and recent folders")
        _ = try open()
        XCTAssertTrue(workspace.content.welcomeShowsFolders, "a folder is open: the card is gone")
    }

    func testFileMenuOffersToOpenWithPreview() throws {
        let root = try open().root
        sidebar.outlineView.expandItem(root)
        let readme = try XCTUnwrap(root.child(named: "README.md"))
        let menu = NSMenu()
        sidebar.menuItemsForTesting(menu, item: readme)
        let item = try XCTUnwrap(menu.items.first { $0.title == "Open with Markdown Preview" })
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        let editor = try XCTUnwrap(workspace.activeDocument?.editor)
        XCTAssertEqual(workspace.activeDocument?.fileURL?.lastPathComponent, "README.md")
        XCTAssertTrue(editor.isShowingPreview)
        let app = try XCTUnwrap(node("src/app.py", in: root))
        let other = NSMenu()
        sidebar.menuItemsForTesting(other, item: app)
        XCTAssertFalse(other.items.contains { $0.title.hasPrefix("Open with") }, "no preview for Python")
    }

    // MARK: Layout

    func testFilterBoxLinesUpWithTheTabs() throws {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        let window = try XCTUnwrap(workspace.window)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))   // alignment is applied on the next pass
        window.contentView?.layoutSubtreeIfNeeded()
        let tabBar = workspace.content.tabBar
        let tabs = tabBar.convert(tabBar.bounds, to: nil)
        let field = sidebar.filterField
        let box = try XCTUnwrap(field.superview)
        let filter = box.convert(box.bounds, to: nil)
        if workspace.content.tabsInTitleBar {
            XCTAssertLessThan(filter.maxY, tabs.minY + 1, "below the title bar row")
        } else {
            XCTAssertEqual(filter.midY, tabs.midY, accuracy: 1, "filter box is level with the tabs")
        }
    }

    func testEmptyWindowSidebarTopEndsWithTheToolbar() throws {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        let window = try XCTUnwrap(workspace.window)
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        let strip = workspace.content.toolStrip
        let toolbar = strip.convert(strip.bounds, to: nil)
        let top = try XCTUnwrap(sidebar.filterField.superview?.superview)     // the sidebar's top bar
        let topBar = top.convert(top.bounds, to: nil)
        XCTAssertEqual(topBar.minY, toolbar.minY, accuracy: 1, "the sidebar's top line meets the toolbar's")
    }

    func testWithoutTabsTheFilterBoxSitsBelowTheToolbar() throws {
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        _ = try open()
        let window = try XCTUnwrap(workspace.window)
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertFalse(workspace.content.showsTabRow)
        XCTAssertTrue(sidebar.isShowingFilterBox)
        let strip = workspace.content.toolStrip
        let toolbar = strip.convert(strip.bounds, to: nil)
        let box = try XCTUnwrap(sidebar.filterField.superview)
        let filter = box.convert(box.bounds, to: nil)
        XCTAssertLessThanOrEqual(filter.maxY, toolbar.minY + 1, "the filter box has its own row under the toolbar")
        XCTAssertGreaterThan(filter.minY, toolbar.minY - 40, "…right under it")
    }

    func testHiddenFindPanelLeavesTheEditorDownToTheStatusBar() throws {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        workspace.hideFindInFiles()
        let content = workspace.content
        content.view.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(document.editor?.view)
        let editorFrame = editor.convert(editor.bounds, to: nil)
        let status = content.statusBar.convert(content.statusBar.bounds, to: nil)
        XCTAssertEqual(editorFrame.minY, status.maxY, accuracy: 0.5)
        XCTAssertGreaterThan(content.findPanel.frame.height, 100, "the hidden panel keeps a real height (no squeezed constraints)")
        workspace.showFindInFiles(nil)
        content.view.layoutSubtreeIfNeeded()
        let shown = editor.convert(editor.bounds, to: nil)
        XCTAssertGreaterThan(shown.minY, status.maxY + 100, "showing the panel makes room for it")
        workspace.hideFindInFiles()
    }
}
