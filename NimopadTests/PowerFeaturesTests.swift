import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Phase 2 features in the real app: sidebar filter, Find in Files (with Replace All and
/// Save All), Compare, multiple cursors and large-file mode.
@MainActor
final class PowerFeaturesTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pf-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["src/util", "docs", "node_modules/pkg"] {
            try fm.createDirectory(at: folder.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try "hello world\nHello again\n".write(to: url("a.txt"), atomically: true, encoding: .utf8)
        try "let hello = 1\nprint(hello)\n".write(to: url("src/main.swift"), atomically: true, encoding: .utf8)
        try "func helper() {}\n".write(to: url("src/util/helpers.swift"), atomically: true, encoding: .utf8)
        try "# Guide\nnothing here\n".write(to: url("docs/guide.md"), atomically: true, encoding: .utf8)
        try "# Readme\n".write(to: url("README.md"), atomically: true, encoding: .utf8)
        try "hello from a dependency".write(to: url("node_modules/pkg/index.js"), atomically: true, encoding: .utf8)
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        EditorSettings.largeFileThresholdOverride = nil
        TextDocument.openNormallyDespiteSize = []
        workspace.hideFindInFiles()
        workspace.sidebar.clearFilter()
        CompareWindowController.shared.close()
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
        if !text.isEmpty { document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text) }
        return document
    }

    // MARK: 1. Sidebar filter

    private var filterNames: [String] {
        workspace.sidebar.visibleFilterItems.compactMap { ($0 as? FilterMatch)?.url.lastPathComponent }
    }

    func testSidebarFilterFindsFilesInEveryFolder() {
        workspace.openFolder(folder)
        let sidebar = workspace.sidebar
        sidebar.applyFilter("main", waitForScan: true)
        XCTAssertEqual(filterNames, ["main.swift"])
        sidebar.applyFilter("md", waitForScan: true)
        XCTAssertEqual(Set(filterNames), ["README.md", "guide.md"])
        sidebar.applyFilter("util/h", waitForScan: true)
        XCTAssertEqual(filterNames, ["helpers.swift"], "a / matches against the path")
        sidebar.applyFilter("index", waitForScan: true)
        XCTAssertEqual(filterNames, [], "node_modules is skipped")
        sidebar.clearFilter()
        XCTAssertFalse(sidebar.isFiltering)
        XCTAssertTrue(sidebar.visibleFilterItems.allSatisfy { $0 is TextDocument }, "back to the normal tree")
    }

    func testSidebarFilterAlsoNarrowsOpenTabs() {
        let notes = newTab("x")
        _ = newTab("y")
        let name = notes.displayName ?? ""
        workspace.sidebar.applyFilter(name, waitForScan: true)
        let tabs = workspace.sidebar.visibleFilterItems.compactMap { $0 as? TextDocument }
        XCTAssertTrue(tabs.contains { $0 === notes })
        workspace.sidebar.applyFilter("zzzz-nothing", waitForScan: true)
        XCTAssertTrue(workspace.sidebar.visibleFilterItems.isEmpty)
    }

    func testClickingAFilterResultOpensTheFile() throws {
        workspace.openFolder(folder)
        workspace.sidebar.applyFilter("helpers", waitForScan: true)
        let match = try XCTUnwrap(workspace.sidebar.visibleFilterItems.first as? FilterMatch)
        workspace.openFile(match.url, preview: false)
        XCTAssertEqual(workspace.activeDocument?.fileURL?.lastPathComponent, "helpers.swift")
    }

    // MARK: 2. Find in Files

    private var panel: FindInFilesPanel { workspace.content.findPanel }

    private func search(_ query: String) async {
        panel.findField.stringValue = query
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            panel.startSearch { done.resume() }
        }
    }

    func testFindInFilesSearchesTheOpenFolder() async {
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        XCTAssertTrue(workspace.content.isShowingFindPanel)
        XCTAssertEqual(panel.scope, .allFolders)
        await search("hello")
        XCTAssertEqual(Set(panel.groups.map(\.title)), ["a.txt", "main.swift"], "node_modules is skipped")
        XCTAssertEqual(panel.matchCount, 4)
        XCTAssertTrue(panel.statusLabel.stringValue.contains("4 matches in 2 files"), panel.statusLabel.stringValue)

        panel.caseButton.state = .on
        await search("Hello")
        XCTAssertEqual(panel.matchCount, 1)
        panel.caseButton.state = .off

        panel.filesField.stringValue = "*.swift"
        await search("hello")
        XCTAssertEqual(panel.groups.map(\.title), ["main.swift"])
        panel.filesField.stringValue = ""

        panel.regexButton.state = .on
        await search("hel+o\\b")
        XCTAssertEqual(panel.matchCount, 4)
        await search("(unclosed")
        XCTAssertTrue(panel.statusLabel.stringValue.hasPrefix("Invalid regular expression"))
        panel.regexButton.state = .off
    }

    func testFindInFilesUsesUnsavedTextOfOpenTabs() async throws {
        workspace.openFolder(folder)
        let a = try XCTUnwrap(workspace.openFile(url("a.txt")))
        a.textStorage.replaceCharacters(in: NSRange(location: 0, length: a.textStorage.length), with: "nothing to see")
        workspace.showFindInFiles(nil)
        await search("hello")
        XCTAssertEqual(panel.groups.map(\.title), ["main.swift"], "the edited tab no longer matches")
    }

    func testOpeningAResultSelectsTheMatch() async throws {
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        await search("again")
        let line = try XCTUnwrap(panel.groups.first?.matches.first)
        panel.open(line)
        let document = try XCTUnwrap(workspace.activeDocument)
        XCTAssertEqual(document.fileURL?.lastPathComponent, "a.txt")
        let selected = (document.textStorage.string as NSString).substring(with: try XCTUnwrap(document.editor).textView.selectedRange())
        XCTAssertEqual(selected, "again")
    }

    func testReplaceAllOpensChangedFilesAndCanBeUndoneOrSaved() async throws {
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        await search("hello")
        // Tests don't run AppKit's per-event undo groups; use explicit ones (Replace All opens
        // its own group per file when none is open, as here).
        for path in ["a.txt", "src/main.swift"] {
            let undo = try XCTUnwrap(workspace.openFile(url(path))?.undoManager)
            XCTAssertEqual(undo.groupingLevel, 0)
            undo.groupsByEvent = false
        }
        panel.replaceField.stringValue = "bye"
        let replaced = await panel.replaceAllAndWait()
        XCTAssertEqual(replaced, 4)
        let a = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "a.txt" })
        let main = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "main.swift" })
        XCTAssertEqual(a.textStorage.string, "bye world\nbye again\n")
        XCTAssertTrue(a.isDocumentEdited && main.isDocumentEdited)
        XCTAssertEqual(try String(contentsOf: url("a.txt"), encoding: .utf8), "hello world\nHello again\n", "disk untouched until saved")

        // Undo works per file.
        a.undoManager?.undo()
        XCTAssertEqual(a.textStorage.string, "hello world\nHello again\n")

        // Save All writes the rest.
        XCTAssertTrue(workspace.hasUnsavedFiles)
        workspace.saveAllDocuments(nil)
        for _ in 0..<40 where (try? String(contentsOf: url("src/main.swift"), encoding: .utf8)) != "let bye = 1\nprint(bye)\n" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try String(contentsOf: url("src/main.swift"), encoding: .utf8), "let bye = 1\nprint(bye)\n")
    }

    func testFindInOpenTabsIncludesUntitledTabs() async throws {
        let untitled = newTab("an unsaved hello")
        workspace.showFindInFiles(nil)
        panel.select(scope: .openTabs)
        await search("hello")
        let group = try XCTUnwrap(panel.groups.first { $0.url.scheme == FindInFilesPanel.untitledScheme })
        XCTAssertEqual(group.title, untitled.displayName)
        panel.open(try XCTUnwrap(group.matches.first))
        XCTAssertTrue(workspace.activeDocument === untitled)
    }

    // MARK: 3. Compare

    func testCompareTwoTabs() throws {
        let left = newTab("one\ntwo\nthree\n")
        let right = newTab("one\n2\nthree\nfour\n")
        let compare = CompareWindowController.shared
        compare.compare(.tab(left.sessionID), with: .tab(right.sessionID))
        XCTAssertEqual(compare.result.rows.map(\.kind), [.same, .changed, .same, .added])
        XCTAssertEqual(compare.tableView.numberOfRows, 4)
        XCTAssertEqual(compare.currentHunk, 0, "the first change is selected")
        compare.nextChange(nil)
        XCTAssertEqual(compare.currentHunk, 1)
        XCTAssertTrue(compare.summaryLabel.stringValue.contains("2 changes"), compare.summaryLabel.stringValue)
        compare.swapSides(nil)
        XCTAssertEqual(compare.result.rows.map(\.kind), [.same, .changed, .same, .removed])

        // Live: editing a tab and comparing again shows the new text.
        right.textStorage.replaceCharacters(in: NSRange(location: 0, length: right.textStorage.length), with: "one\ntwo\nthree\n")
        compare.refresh(nil)
        XCTAssertTrue(compare.result.isIdentical)
        XCTAssertTrue(compare.summaryLabel.stringValue.contains("No differences"))
    }

    func testCompareWithSavedVersion() throws {
        let document = try XCTUnwrap(workspace.openFile(url("a.txt")))
        document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 5), with: "HELLO")
        workspace.compareWithSavedVersion(nil)
        let compare = CompareWindowController.shared
        XCTAssertEqual(compare.result.changedCount, 1)
        let row = try XCTUnwrap(compare.result.rows.first { $0.kind == .changed })
        XCTAssertEqual(row.leftChanges.count, 1, "only the changed word is marked")
    }

    // MARK: 4. Multiple cursors

    private func undoGroup(_ document: TextDocument, _ body: () -> Void) {
        let undo = document.undoManager!
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    func testTypingAndDeletingAtSeveralCursors() throws {
        let document = newTab("a\nb\nc")
        let text = try XCTUnwrap(document.editor).textView
        text.setCursors([NSRange(location: 0, length: 0), NSRange(location: 2, length: 0), NSRange(location: 4, length: 0)])
        XCTAssertEqual(text.allCursorRanges.count, 3)
        undoGroup(document) { text.insertText("- ", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        XCTAssertEqual(text.string, "- a\n- b\n- c")
        XCTAssertEqual(text.allCursorRanges.map(\.location), [2, 6, 10])
        undoGroup(document) { text.deleteBackward(nil) }
        XCTAssertEqual(text.string, "-a\n-b\n-c")
        undoGroup(document) { text.insertNewline(nil) }
        XCTAssertEqual(text.string, "-\na\n-\nb\n-\nc")
        document.undoManager?.undo()
        document.undoManager?.undo()
        XCTAssertEqual(text.string, "- a\n- b\n- c", "each multi-cursor edit is one undo step")
        text.cancelOperation(nil)
        XCTAssertFalse(text.hasMultipleCursors, "Esc goes back to one cursor")
    }

    func testCommandDSelectsNextOccurrences() throws {
        let document = newTab("foo bar foo baz foo")
        let text = try XCTUnwrap(document.editor).textView
        text.setSelectedRange(NSRange(location: 1, length: 0))
        text.selectNextOccurrence(nil)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 3), "first ⌘D selects the word")
        text.selectNextOccurrence(nil)
        text.selectNextOccurrence(nil)
        XCTAssertEqual(text.allCursorRanges.count, 3)
        undoGroup(document) { text.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        XCTAssertEqual(text.string, "x bar x baz x")

        text.setSelectedRange(NSRange(location: 0, length: 0))   // on "x"
        text.selectAllOccurrences(nil)
        XCTAssertEqual(text.allCursorRanges.count, 3)
    }

    func testAddCursorBelowAndMoveTogether() throws {
        let document = newTab("abc\nde\nfgh")
        let text = try XCTUnwrap(document.editor).textView
        text.setSelectedRange(NSRange(location: 2, length: 0))
        text.addCursorBelow(nil)
        XCTAssertEqual(text.allCursorRanges.map(\.location), [2, 6], "same column, clamped to the shorter line")
        text.addCursorBelow(nil)
        XCTAssertEqual(text.allCursorRanges.map(\.location), [2, 6, 9])
        text.moveToBeginningOfLine(nil)
        XCTAssertEqual(text.allCursorRanges.map(\.location), [0, 4, 7])
        text.moveRight(nil)
        undoGroup(document) { text.insertText("|", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        XCTAssertEqual(text.string, "a|bc\nd|e\nf|gh")
    }

    func testCopyAndPasteOneLinePerCursor() throws {
        let saved = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }
        let document = newTab("one two\nA B")
        let text = try XCTUnwrap(document.editor).textView
        text.setCursors([NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
        text.copy(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "one\ntwo")
        text.setCursors([NSRange(location: 8, length: 1), NSRange(location: 10, length: 1)])
        undoGroup(document) { text.paste(nil) }
        XCTAssertEqual(text.string, "one two\none two", "each cursor gets its own line")
    }

    func testAClickWithoutOptionEndsMultipleCursors() throws {
        let document = newTab("a b c")
        let text = try XCTUnwrap(document.editor).textView
        text.setCursors([NSRange(location: 0, length: 0), NSRange(location: 2, length: 0)])
        XCTAssertTrue(text.hasMultipleCursors)
        text.setSelectedRange(NSRange(location: 4, length: 0))   // what a click does
        XCTAssertFalse(text.hasMultipleCursors)
    }

    // MARK: 5. Large files

    private func writeLargeFile(lines: Int) throws -> URL {
        let file = url("big.log")
        let text = (0..<lines).map { "line \($0) INFO request handled in \($0 % 97) ms" }.joined(separator: "\n") + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func testLargeFilesOpenReadOnlyInTheFastViewer() async throws {
        EditorSettings.largeFileThresholdOverride = 10_000
        let file = try writeLargeFile(lines: 5_000)
        let document = try XCTUnwrap(workspace.openFile(file))
        XCTAssertTrue(document.isLargeFile)
        XCTAssertEqual(document.textStorage.length, 0, "never loaded into memory as text")
        let viewer = try XCTUnwrap(document.largeViewer)
        await viewer.waitUntilIndexed()
        XCTAssertEqual(viewer.file.lineCount, 5_000)
        XCTAssertTrue(viewer.infoLabel.stringValue.contains("read-only"), viewer.infoLabel.stringValue)
        XCTAssertEqual(workspace.content.statusBar.selectionLabel.stringValue, "Read-only")

        viewer.goTo(line: 4_000)
        XCTAssertEqual(viewer.textView.selection, 4_000...4_000)
        XCTAssertLessThanOrEqual(viewer.textView.topLine, 4_000)

        viewer.findField.stringValue = "line 4321 "
        let hit: LargeTextFile.Hit? = await withCheckedContinuation { done in
            viewer.find(forward: true) { done.resume(returning: $0) }
        }
        XCTAssertEqual(hit?.line, 4_321)

        // Saving is off (the text isn't loaded); Go to Line works.
        let save = NSMenuItem(title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        XCTAssertFalse(document.validateUserInterfaceItem(save))
        document.editor?.jump(toLine: 10, column: nil)
        XCTAssertEqual(viewer.textView.selection, 9...9)
    }

    func testOpenAsTextLoadsTheWholeFile() async throws {
        EditorSettings.largeFileThresholdOverride = 10_000
        let file = try writeLargeFile(lines: 2_000)
        let document = try XCTUnwrap(workspace.openFile(file))
        XCTAssertTrue(document.isLargeFile)
        document.editor?.openLargeFileAsText()
        let reopened = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "big.log" })
        XCTAssertFalse(reopened.isLargeFile)
        XCTAssertTrue(reopened.textStorage.string.hasPrefix("line 0 INFO"))
        XCTAssertEqual(reopened.lineIndex.lineCount, 2_001)
    }

    func testSmallFilesStillOpenNormally() throws {
        let document = try XCTUnwrap(workspace.openFile(url("a.txt")))
        XCTAssertFalse(document.isLargeFile)
        XCTAssertNil(document.largeViewer)
    }
}
