import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.9: the editor's own find bar (regular expressions), Reopen Closed Tab, the red close
/// button, background work (Replace All, folder refresh, Compare reads, colouring), and the
/// smaller fixes and release basics from the 2026-12-14 reviews.
@MainActor
final class Release019Tests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("r019-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        workspace.hideFindInFiles()
        CompareWindowController.shared.close()
        workspace.performTabUpdates {
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private func newTab(_ text: String) -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        return document
    }

    private func settle() async throws {
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Find bar

    private func findBar(for document: TextDocument, _ query: String, regex: Bool = false, caseSensitive: Bool = false) throws -> FindBar {
        let editor = try XCTUnwrap(document.editor)
        editor.performFind(.showFindInterface)
        let bar = editor.findBar
        bar.findField.stringValue = query
        bar.regexButton.state = regex ? .on : .off
        bar.caseButton.state = caseSensitive ? .on : .off
        bar.wordButton.state = .off
        bar.searchNow(select: false)
        return bar
    }

    func testFindBarSearchesWithRegularExpressionsAndCountsMatches() throws {
        let document = newTab("id: 12\nid: 345\nname: x\nID: 6\n")
        let bar = try findBar(for: document, #"id: \d+"#, regex: true)
        XCTAssertEqual(bar.matches.count, 3, "case-insensitive by default")
        bar.findNext(nil)
        XCTAssertEqual(document.editor?.textView.selectedRange(), NSRange(location: 0, length: 6))
        XCTAssertEqual(bar.countLabel.stringValue, "1 of 3")
        bar.findNext(nil)
        bar.findNext(nil)
        bar.findNext(nil)
        XCTAssertEqual(bar.countLabel.stringValue, "1 of 3", "wraps around")
        bar.findPrevious(nil)
        XCTAssertEqual(bar.countLabel.stringValue, "3 of 3")

        bar.caseButton.state = .on
        bar.searchNow(select: false)
        XCTAssertEqual(bar.matches.count, 2)

        bar.findField.stringValue = "(unclosed"
        bar.searchNow(select: false)
        XCTAssertEqual(bar.countLabel.stringValue, "Not a valid pattern")
    }

    func testFindBarReplacesWithCapturedGroupsAndReplaceAllIsOneUndo() throws {
        let document = newTab("a=1, b=2, c=3")
        let textView = try XCTUnwrap(document.editor?.textView)
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false   // one group per "click", as in the app
        defer { undo.groupsByEvent = true }
        let bar = try findBar(for: document, #"(\w)=(\d)"#, regex: true)
        bar.replaceField.stringValue = "$2:$1"
        bar.findNext(nil)
        undo.beginUndoGrouping()
        bar.replaceCurrent(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(textView.string, "1:a, b=2, c=3")
        undo.beginUndoGrouping()
        bar.replaceAll(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(textView.string, "1:a, 2:b, 3:c")
        undo.undo()
        XCTAssertEqual(textView.string, "1:a, b=2, c=3", "Replace All undoes in one step, separately from Replace")
        undo.undo()
        XCTAssertEqual(textView.string, "a=1, b=2, c=3")
    }

    func testFindMenuCommandsReachTheBar() throws {
        let document = newTab("alpha beta alpha")
        let textView = try XCTUnwrap(document.editor?.textView)
        textView.setSelectedRange(NSRange(location: 0, length: 5))
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.setSearchString.rawValue
        textView.performTextFinderAction(item)        // ⌘E
        XCTAssertEqual(FindBar.sharedQuery, "alpha")
        item.tag = NSTextFinder.Action.nextMatch.rawValue
        textView.performTextFinderAction(item)        // ⌘G, bar still closed
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 11, length: 5))
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        textView.performTextFinderAction(item)        // ⌥⌘F
        XCTAssertTrue(document.editor?.isFindBarVisible == true)
        XCTAssertTrue(document.editor?.findBar.showsReplace == true)
        XCTAssertTrue(textView.validateUserInterfaceItem(item))
        document.editor?.closeFindBar()
        XCTAssertFalse(document.editor?.isFindBarVisible == true)
    }

    func testASlowPatternDoesNotFreezeTheFindBar() async throws {
        let document = newTab(String(repeating: "a", count: 40) + "b\nabc\n")
        let saved = FindBar.timeLimit
        FindBar.timeLimit = .milliseconds(500)
        defer { FindBar.timeLimit = saved }
        let start = Date()
        let bar = try findBar(for: document, "(a+)+$", regex: true)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "only a short quick try on the main thread")
        XCTAssertTrue(bar.isSearching, "the rest goes on in the background")
        await bar.searchAndWait()
        XCTAssertFalse(bar.isSearching)
        XCTAssertEqual(bar.countLabel.stringValue, "Too slow: try a simpler pattern")
        bar.replaceField.stringValue = "x"
        bar.replaceAll(nil)
        for _ in 0..<100 where bar.isSearching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(document.textStorage.string.hasSuffix("b\nabc\n"), "nothing replaced")
        bar.findField.stringValue = "abc"
        bar.regexButton.state = .off
        await bar.searchAndWait()
        XCTAssertEqual(bar.matches.count, 1, "a new search replaces the slow one")
    }

    func testFindLookbehindReplacementSeesTheTextBefore() throws {
        let search = try TextSearch(query: #"(?<=\$)\d+"#, options: SearchOptions(regex: true))
        let text = "cost $40 and 50"
        let range = try XCTUnwrap(search.ranges(in: text).first)
        XCTAssertEqual(search.replacement(for: range, in: text, template: "[$0]"), "[40]")
    }

    // MARK: Tabs and window

    func testClosingTheActiveTabKeepsTheSidebarInStep() throws {
        let documents = (0..<5).map { newTab("tab \($0)") }
        workspace.activate(documents[2])
        documents[2].close()     // crashed during 0.1.9 development: the sidebar asked for a row that was gone
        XCTAssertEqual(workspace.tabs.count, 4)
        XCTAssertTrue(workspace.activeDocument === documents[3])
        workspace.activate(documents[1])
        documents[4].close()
        XCTAssertEqual(workspace.content.tabBar.tabViews.count, 3)
    }

    func testReopenClosedTabBringsTheFileBackInPlace() throws {
        for name in ["a.txt", "b.txt", "c.txt"] { try name.write(to: url(name), atomically: true, encoding: .utf8) }
        let docs = try ["a.txt", "b.txt", "c.txt"].map { try XCTUnwrap(workspace.openFile(url($0))) }
        workspace.forgetClosedTabs()
        let before = workspace.recentlyClosed.count
        docs[1].close()
        XCTAssertEqual(workspace.tabs.map { $0.fileURL?.lastPathComponent }, ["a.txt", "c.txt"])
        workspace.reopenClosedTab(nil)
        XCTAssertEqual(workspace.tabs.map { $0.fileURL?.lastPathComponent }, ["a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(workspace.recentlyClosed.count, before)
        let untitled = newTab("never saved")
        untitled.close()
        XCTAssertEqual(workspace.recentlyClosed.count, before, "only files come back")
    }

    func testTheCloseButtonHidesTheWindowAndKeepsTheTabs() throws {
        let document = newTab("still here")
        let window = try XCTUnwrap(workspace.window)
        XCTAssertFalse(workspace.windowShouldClose(window))
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(workspace.tabs.contains { $0 === document }, "nothing closed, nothing quit")
        (NSApp.delegate as? AppDelegate)?.showWorkspace(nil)
        XCTAssertTrue(window.isVisible)
        XCTAssertNotNil(NSApp.mainMenu?.item(withTitle: "Window")?.submenu?.item(withTitle: "Nimopad"))
    }

    func testTheAboutWindowGoesAwayWhenClosed() async throws {
        let delegate = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        delegate.showAbout(nil)
        let about = try XCTUnwrap(delegate.aboutWindowIfOpen)
        about.close()
        try await settle()
        XCTAssertNil(delegate.aboutWindowIfOpen, "its blinking cursor no longer runs in the background")
    }

    func testTheToolbarShowsEverydayButtonsAndSaysItCanBeCustomized() throws {
        XCTAssertEqual(ToolStripConfig.defaultIDs.count, 20)   // 0.3 adds Split Editor
        for id in ["undo", "redo", "openFolder", "goToLine", "find", "findInFiles"] {
            XCTAssertTrue(ToolStripConfig.defaultIDs.contains(id), id)
        }
        XCTAssertFalse(ToolStripConfig.defaultIDs.contains("tool.case.upper"), "the cryptic ones are optional")
        // The Customize button is always there, at the right end.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let strip = ToolStripView(frame: NSRect(x: 0, y: 0, width: 1200, height: 38))
        window.contentView?.addSubview(strip)
        strip.layoutSubtreeIfNeeded()
        XCTAssertFalse(strip.customizeButton.isHidden)
        XCTAssertNotNil(strip.customizeButton.image)
        XCTAssertGreaterThan(strip.customizeButton.frame.minX, try XCTUnwrap(strip.buttons["palette"]).frame.maxX)
        XCTAssertLessThanOrEqual(strip.customizeButton.frame.maxX, strip.bounds.width)
        let menu = ToolStripMenu.shared.makeMenu()
        XCTAssertEqual(menu.items.first { $0.title == "Format JSON" }?.state, .off, "every button is listed, to switch on")
        let view = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        XCTAssertNotNil(view.item(withTitle: "Customize Toolbar…"))
    }

    // MARK: Background work

    func testReplaceAllOnDiskRunsInTheBackgroundAndCanBeStopped() async throws {
        let count = FindInFilesPanel.maxFilesAsTabs + 150
        for n in 0..<count { try "alpha \(n)\n".write(to: url("f\(n).txt"), atomically: true, encoding: .utf8) }
        let panel = workspace.content.findPanel
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        panel.findField.stringValue = "alpha"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        panel.replaceField.stringValue = "beta"
        let finished = expectation(description: "replace finished")
        var replaced = -1
        panel.performReplaceAll { replaced = $0; finished.fulfill() }
        XCTAssertTrue(panel.isReplacing, "returned at once; the files are written in the background")
        panel.stopReplacing(nil)
        await fulfillment(of: [finished], timeout: 20)
        XCTAssertFalse(panel.isReplacing)
        XCTAssertLessThan(replaced, count, "stopped part way")
        XCTAssertTrue(panel.statusLabel.stringValue.hasPrefix("Stopped."))
        // What was written can be undone.
        panel.undoReplace(nil)
        let changed = try (0..<count).filter { try String(contentsOf: url("f\($0).txt"), encoding: .utf8).hasPrefix("beta") }
        XCTAssertEqual(changed, [])
    }

    func testLeftoverUndoReplaceFoldersAreRemoved() throws {
        let leftover = FileManager.default.temporaryDirectory.appendingPathComponent(FindInFilesPanel.undoFolderPrefix + "test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        FindInFilesPanel.removeLeftoverUndoFolders()
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
    }

    func testFoldersRefreshInTheBackgroundWhenTheWindowComesBack() async throws {
        try FileManager.default.createDirectory(at: url("src"), withIntermediateDirectories: true)
        try "x".write(to: url("src/one.txt"), atomically: true, encoding: .utf8)
        let root = try XCTUnwrap(workspace.openFolder(folder)).root
        let src = try XCTUnwrap(root.child(named: "src"))
        _ = src.children
        try "y".write(to: url("src/two.txt"), atomically: true, encoding: .utf8)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            workspace.sidebar.refreshFoldersInBackground { done.resume() }
        }
        XCTAssertEqual(src.children.map(\.name), ["one.txt", "two.txt"])
        XCTAssertTrue(root.child(named: "src") === src, "expanded folders are kept, not rebuilt")
    }

    func testCompareReadsAFileAgainOnlyWhenItChanged() async throws {
        try "one\ntwo\n".write(to: url("left.txt"), atomically: true, encoding: .utf8)
        try "one\n2\n".write(to: url("right.txt"), atomically: true, encoding: .utf8)
        let compare = CompareWindowController.shared
        compare.compare(.file(url("left.txt")), with: .file(url("right.txt")))
        let reads = compare.fileReads
        compare.refresh(nil)
        compare.refresh(nil)
        XCTAssertEqual(compare.fileReads, reads, "unchanged files aren't read again")
        try "one\nthree\n".write(to: url("left.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url("left.txt").path)
        compare.refresh(nil)
        XCTAssertEqual(compare.fileReads, reads + 1)
    }

    func testCompareCountsClassicMacLineBreaks() {
        XCTAssertEqual(CompareWindowController.lineBreaks(in: "a\rb\rc"), 2)
        XCTAssertEqual(CompareWindowController.lineBreaks(in: "a\r\nb\nc"), 2)
    }

    func testColouringCatchesUpInSlicesFarDownABigFile() async throws {
        var text = "/* a comment that opens here\n"
        for n in 0..<40_000 { text += "let value\(n) = \(n)\n" }
        let document = newTab(text)
        document.setLanguage(Language.with(id: "swift"))
        let textView = try XCTUnwrap(document.editor?.textView)
        textView.scrollRangeToVisible(NSRange(location: (text as NSString).length - 1, length: 0))
        let start = Date()
        document.editor?.highlighterForTesting.highlightVisible()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "one slice at a time, not 40,000 lines at once")
        for _ in 0..<200 where document.editor?.highlighterForTesting.isCatchingUp == true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(document.editor?.highlighterForTesting.isCatchingUp, false)
    }

    // MARK: Release basics

    func testThePrivacyManifestAndNoticesShipInTheApp() throws {
        let manifest = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(NSDictionary(contentsOf: manifest))
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let notices = try XCTUnwrap(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"))
        XCTAssertTrue(try String(contentsOf: notices, encoding: .utf8).contains("Sparkle"))
    }

    func testInterfaceTextIsReadyForTranslation() throws {
        // The text goes through String(localized:) (collected in Localizable.xcstrings); with
        // no translation yet, English is shown.
        XCTAssertEqual(Bundle.main.developmentLocalization, "en")
        XCTAssertEqual(String(localized: "Reopen Closed Tab"), "Reopen Closed Tab")
        XCTAssertEqual(NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "Reopen Closed Tab")?.keyEquivalent, "T")
    }
}
