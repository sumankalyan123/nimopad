import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.5: Compare's limit can't be fooled and can be cancelled, Replace All writes safely,
/// deleted files and changed large files are noticed, old sessions are protected, very long
/// lines open fast, and smaller hardening.
@MainActor
final class HardeningTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private var compare: CompareWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        DiskChanges.missingFileGrace = .zero
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        DiskChanges.missingFileGrace = .seconds(1)
        DiskChanges.answerForTests = nil
        EditorSettings.largeFileThresholdOverride = nil
        compare.close()
        workspace.hideFindInFiles()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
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

    /// Lets queued main-actor work (DiskChanges, reopening tabs) run.
    private func settle() async throws {
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Compare

    func testReorderedLinesDontFreezeTheWindow() async throws {
        let lines = (0..<10_000).map { "line \($0) of the file" }
        let a = newTab(lines.joined(separator: "\n"))
        let b = newTab(lines.reversed().joined(separator: "\n"))      // what Sort Lines can do
        let start = Date()
        compare.compare(.tab(a.sessionID), with: .tab(b.sessionID))
        let limit = ProcessInfo.processInfo.environment["NIMO_CI"] == nil ? 1.5 : 6.0   // shared CI machine: ×4
        XCTAssertLessThan(Date().timeIntervalSince(start), limit, "the quick pass stops early; the rest runs in the background")
        XCTAssertTrue(compare.isComparing)
        await compare.waitForComparison()
        XCTAssertFalse(compare.result.hunks.isEmpty || compare.summaryLabel.stringValue.contains("too different"),
                       compare.summaryLabel.stringValue)
    }

    func testClosingCompareStopsTheWork() async throws {
        let lines = (0..<40_000).map { "row \($0)" }
        var generator = SystemRandomNumberGenerator()
        let a = newTab(lines.joined(separator: "\n"))
        let b = newTab(lines.shuffled(using: &generator).joined(separator: "\n"))
        compare.compare(.tab(a.sessionID), with: .tab(b.sessionID))
        XCTAssertTrue(compare.isComparing)
        try await Task.sleep(for: .milliseconds(200))
        let stopped = Date()
        compare.close()                                                 // windowWillClose cancels
        XCTAssertFalse(compare.isComparing)
        // The diff itself checks for cancellation: the work ends soon after.
        await compare.waitForComparison()
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 2)
    }

    // MARK: Replace All writes

    private func searchAndReplace(_ find: String, with replacement: String) async -> Int {
        let panel = workspace.content.findPanel
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        panel.findField.stringValue = find
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        panel.replaceField.stringValue = replacement
        return await panel.replaceAllAndWait()
    }

    func testReplaceAllOnDiskKeepsPermissionsAndNeverDamagesAFile() async throws {
        let count = FindInFilesPanel.maxFilesAsTabs + 5
        for n in 0..<count { try "alpha \(n)\n".write(to: url("f\(n).txt"), atomically: true, encoding: .utf8) }
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: url("f1.txt").path)
        let replaced = await searchAndReplace("alpha", with: "beta")
        XCTAssertEqual(replaced, count)
        XCTAssertEqual(try String(contentsOf: url("f1.txt"), encoding: .utf8), "beta 1\n")
        let permissions = try FileManager.default.attributesOfItem(atPath: url("f1.txt").path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o750, "permissions kept")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".nimopad-") }
        XCTAssertTrue(leftovers.isEmpty, "no temporary files left behind")

        // A write that can't happen (the folder became read-only) leaves the file as it was.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try FindInFilesPanel.safelyReplaceContents(of: url("f2.txt"), with: Data("x".utf8)))
        XCTAssertEqual(try String(contentsOf: url("f2.txt"), encoding: .utf8), "beta 2\n", "untouched, not emptied")
    }

    // MARK: Files deleted or changed elsewhere

    func testAFileDeletedByAnotherAppKeepsItsTextAndAsksWhereToSave() async throws {
        try "important\n".write(to: url("gone.txt"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("gone.txt")))
        try FileManager.default.removeItem(at: url("gone.txt"))
        DiskChanges.check()
        try await settle()
        XCTAssertNil(document.fileURL, "⌘S can't quietly recreate it")
        XCTAssertEqual(document.displayName, "gone.txt (deleted)")
        XCTAssertTrue(document.isDocumentEdited, "kept in the session; Save asks where")
        XCTAssertEqual(document.textStorage.string, "important\n")
    }

    func testAFileMovedByAnotherAppIsFollowed() async throws {
        // Like `mv` in Terminal or a git checkout: nothing tells the document; its bookmark finds it.
        try FileManager.default.createDirectory(at: url("moved"), withIntermediateDirectories: true)
        try "keep me\n".write(to: url("wander.txt"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("wander.txt")))
        document.editor!.textView.insertText("edited ", replacementRange: NSRange(location: 0, length: 0))
        document.updateChangeCount(.changeDone)   // (typing does this; inserting from code doesn't)
        try FileManager.default.moveItem(at: url("wander.txt"), to: url("moved/renamed.txt"))
        DiskChanges.check()
        try await settle()
        XCTAssertEqual(document.fileURL?.resolvingSymlinksInPath().path, url("moved/renamed.txt").resolvingSymlinksInPath().path)
        XCTAssertEqual(document.displayName, "renamed.txt", "the tab shows the new name")
        XCTAssertTrue(document.isDocumentEdited, "unsaved edits stay")
        XCTAssertEqual(document.textStorage.string, "edited keep me\n")
        // Saving writes to where the file is now.
        try await document.save(to: document.fileURL!, ofType: TextDocument.typeName, for: .saveOperation)
        XCTAssertEqual(try String(contentsOf: url("moved/renamed.txt"), encoding: .utf8), "edited keep me\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("wander.txt").path), "nothing recreated at the old place")
    }

    func testAFileMovedInFinderIsFollowedAndOneInTheTrashCountsAsDeleted() async throws {
        try "finder\n".write(to: url("finder.txt"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("finder.txt")))
        // Finder moves files with file coordination, which tells the document.
        let coordinator = NSFileCoordinator()
        var error: NSError?
        let from = url("finder.txt"), to = url("finder-renamed.txt")
        coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &error) { a, b in
            coordinator.item(at: a, willMoveTo: b)
            try? FileManager.default.moveItem(at: a, to: b)
            coordinator.item(at: a, didMoveTo: b)
        }
        XCTAssertNil(error)
        for _ in 0..<40 where document.fileURL?.lastPathComponent != "finder-renamed.txt" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(document.fileURL?.lastPathComponent, "finder-renamed.txt")
        XCTAssertFalse(document.isMissingOnDisk)

        // A file in the Trash: not followed there.
        let trash = url(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: to, to: trash.appendingPathComponent("finder-renamed.txt"))
        XCTAssertNil(document.movedLocation(), "the Trash isn't a new home")
        DiskChanges.check()
        try await settle()
        XCTAssertNil(document.fileURL)
        XCTAssertEqual(document.displayName, "finder-renamed.txt (deleted)")
        XCTAssertEqual(document.textStorage.string, "finder\n")
    }

    func testAChangedLargeFileIsReadAgain() async throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: url("big.log"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("big.log")))
        XCTAssertTrue(document.isLargeFile)
        try String(repeating: "a log line\n", count: 400).write(to: url("big.log"), atomically: true, encoding: .utf8)
        DiskChanges.check()
        try await settle()
        let now = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "big.log" })
        XCTAssertFalse(now === document, "reopened")
        XCTAssertEqual(now.largeFile?.byteCount, 4_400)
    }

    // MARK: Sessions

    func testOldSessionsWithoutDatesAreProtectedToo() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let store = SessionStore(directory: folder.appendingPathComponent("session"))
        try "v1\n".write(to: url("notes.txt"), atomically: true, encoding: .utf8)
        let bookmark = try url("notes.txt").bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        // Saved by 0.1.1: no diskModificationDate.
        let tab = SessionTab(title: "notes.txt", fileBookmark: bookmark, filePath: url("notes.txt").path, hasSnapshot: true)
        try store.writeSnapshot("v1\nmy edit", for: tab.id)
        try store.saveState(SessionState(tabs: [tab]))
        // The file changed after the unsaved text was written (while the old version was closed).
        try "v2 from git\n".write(to: url("notes.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url("notes.txt").path)

        SessionManager.shared = SessionManager(store: store)
        SessionManager.shared.onWriteFailure = { _ in }
        _ = await SessionManager.shared.restoreSession()
        let restored = try XCTUnwrap(workspace.tabs.first { $0.sessionID == tab.id })
        XCTAssertEqual(restored.textStorage.string, "v1\nmy edit")
        XCTAssertNotNil(restored.changedOnDiskDate, "the newer file is noticed: the user will be asked")
    }

    func testRestoredUntitledTabsKeepTheirEncoding() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session2")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        let document = newTab("text in UTF-16")
        XCTAssertTrue(document.convert(to: .utf16LE))
        document.updateChangeCount(.changeDone)
        let id = document.sessionID
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }

        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        _ = await SessionManager.shared.restoreSession()
        let restored = try XCTUnwrap(workspace.tabs.first { $0.sessionID == id })
        XCTAssertEqual(restored.encoding, .utf16LE)
    }

    // MARK: Very long lines

    func testAFileWithOneHugeLineOpensInTheFastViewer() throws {
        let line = String(repeating: #"{"k":1},"#, count: TextDocument.longLineLimit / 8 + 10)
        try ("[" + line + "{}]").write(to: url("minified.json"), atomically: true, encoding: .utf8)
        let start = Date()
        let document = try XCTUnwrap(workspace.openFile(url("minified.json")))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "the editor took seconds on lines like this")
        XCTAssertTrue(document.isLargeFile)
        XCTAssertNotNil(document.openedForLongLine)
        XCTAssertTrue(try XCTUnwrap(document.largeViewer).infoLabel.stringValue.contains("one line is"))
    }

    // MARK: Smaller hardening

    func testTheCodeEditorHasNoPredictionsOrWritingTools() throws {
        let textView = try XCTUnwrap(newTab("x").editor?.textView)
        XCTAssertEqual(textView.inlinePredictionType, .no)
        XCTAssertFalse(textView.isAutomaticTextCompletionEnabled)
        if #available(macOS 15.1, *) { XCTAssertEqual(textView.writingToolsBehavior, .none) }
    }

    func testMarkdownPreviewLinksOpenOnlyWebAndMail() {
        let text = MarkdownRenderer.render("[web](https://example.com) [mail](mailto:a@b.c) [file](file:///etc/hosts) [app](someapp://do-something)")
        var links: [String] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.scheme ?? "") }
        }
        XCTAssertEqual(links, ["https", "mailto"])
    }

    func testTheWindowSubtitleClearsWithTheLastTab() {
        let document = newTab("x")
        workspace.window?.subtitle = "something"
        document.close()
        XCTAssertEqual(workspace.window?.subtitle, "")
    }

    func testFoldersCanBeDroppedOnTheDockIcon() throws {
        let types = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertTrue(types.contains { ($0["LSItemContentTypes"] as? [String])?.contains("public.folder") == true })
    }
}
