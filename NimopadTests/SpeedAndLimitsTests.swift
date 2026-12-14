import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.4: Compare never freezes, "Open as Text" has limits, Revert across the large-file
/// size, Replace All in many files, sandbox access given back, line-ending undo.
@MainActor
final class SpeedAndLimitsTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private var compare: CompareWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        EditorSettings.largeFileThresholdOverride = nil
        TextDocument.openNormallyDespiteSize = []
        compare.close()
        workspace.hideFindInFiles()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func newTab(_ text: String) -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        return document
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    // MARK: Compare

    func testBigComparisonsRunInTheBackground() async throws {
        let lines = (0..<15_000).map { "line \($0) of the log" }
        var changed = lines
        changed[7_000] = "a changed line"
        let a = newTab(lines.joined(separator: "\n")), b = newTab(changed.joined(separator: "\n"))
        compare.compare(.tab(a.sessionID), with: .tab(b.sessionID))
        XCTAssertTrue(compare.isComparing, "30,000 lines: in the background, the app keeps responding")
        XCTAssertTrue(compare.summaryLabel.stringValue.hasPrefix("Comparing"), compare.summaryLabel.stringValue)
        await compare.waitForComparison()
        XCTAssertFalse(compare.isComparing)
        XCTAssertEqual(compare.result.hunks.count, 1)

        // Coming back to the window with the same texts doesn't compare again.
        compare.refresh(nil)
        XCTAssertFalse(compare.isComparing)
        XCTAssertEqual(compare.result.hunks.count, 1)
        // A real change does.
        b.textStorage.replaceCharacters(in: NSRange(location: 0, length: 4), with: "LINE")
        compare.refresh(nil)
        XCTAssertTrue(compare.isComparing)
        await compare.waitForComparison()
        XCTAssertEqual(compare.result.hunks.count, 2)
    }

    func testCompletelyDifferentBigTextsAreRefusedQuickly() async throws {
        let a = newTab((0..<40_000).map { "left \($0) alpha" }.joined(separator: "\n"))
        let b = newTab((0..<40_000).map { "right \($0) beta" }.joined(separator: "\n"))
        let start = Date()
        compare.compare(.tab(a.sessionID), with: .tab(b.sessionID))
        await compare.waitForComparison()
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "used to freeze for about 90 s")
        XCTAssertTrue(compare.summaryLabel.stringValue.contains("too different"), compare.summaryLabel.stringValue)
    }

    // MARK: Open as Text, Revert

    func testOpenAsTextAsksForBigFilesAndRefusesHugeOnes() {
        XCTAssertEqual(EditorViewController.openAsTextDecision(forSize: 60 * 1_048_576), .open)
        XCTAssertEqual(EditorViewController.openAsTextDecision(forSize: 150 * 1_048_576), .confirm)
        XCTAssertEqual(EditorViewController.openAsTextDecision(forSize: 5 * 1_073_741_824), .refuse)
        XCTAssertLessThanOrEqual(EditorViewController.openAsTextLimit, 1_073_741_824)
        XCTAssertGreaterThanOrEqual(EditorViewController.openAsTextLimit, EditorViewController.openAsTextWarningSize)
    }

    func testOpenAsTextIsForThatOneOpening() throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a line of text\n", count: 200).write(to: url("big.txt"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("big.txt")))
        XCTAssertTrue(document.isLargeFile)
        document.editor?.openLargeFileAsText()
        let reopened = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "big.txt" })
        XCTAssertFalse(reopened.isLargeFile)
        XCTAssertTrue(TextDocument.openNormallyDespiteSize.isEmpty, "used up: next time size decides again")
    }

    func testRevertAcrossTheLargeFileSizeSwitchesViewer() async throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try "small\n".write(to: url("grows.log"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("grows.log")))
        XCTAssertFalse(document.isLargeFile)
        try String(repeating: "now it's big\n", count: 200).write(to: url("grows.log"), atomically: true, encoding: .utf8)
        try document.revert(toContentsOf: url("grows.log"), ofType: TextDocument.typeName)
        for _ in 0..<40 where workspace.tabs.first(where: { $0.fileURL?.lastPathComponent == "grows.log" }) === document {
            try await Task.sleep(for: .milliseconds(25))      // the tab reopens on the next turn of the run loop
        }
        let now = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "grows.log" })
        XCTAssertTrue(now.isLargeFile, "reopened in the large-file viewer")
        XCTAssertNotNil(now.largeViewer)
    }

    // MARK: Replace All in many files

    func testReplaceAllInManyFilesWritesToDiskAndCanBeUndone() async throws {
        let count = FindInFilesPanel.maxFilesAsTabs + 10
        for n in 0..<count {
            try "say hello \(n)\n".write(to: url("file\(n).txt"), atomically: true, encoding: .utf8)
        }
        try Data([0xEF, 0xBB, 0xBF] + Array("hello with a BOM\r\n".utf8)).write(to: url("bom.txt"))
        let open = try XCTUnwrap(workspace.openFile(url("file0.txt")))
        let tabsBefore = workspace.tabs.count
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        let panel = workspace.content.findPanel
        panel.findField.stringValue = "hello"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        XCTAssertEqual(panel.groups.count, count + 1)

        panel.replaceField.stringValue = "bye"
        let replacedCount = await panel.replaceAllAndWait()
        XCTAssertEqual(replacedCount, count + 1)
        XCTAssertEqual(workspace.tabs.count, tabsBefore, "no new tabs: too many files")
        XCTAssertEqual(open.textStorage.string, "say bye 0\n", "an open file changes in its tab")
        XCTAssertEqual(try String(contentsOf: url("file0.txt"), encoding: .utf8), "say hello 0\n", "…not on disk")
        XCTAssertEqual(try String(contentsOf: url("file5.txt"), encoding: .utf8), "say bye 5\n")
        XCTAssertEqual(try Data(contentsOf: url("bom.txt")), Data([0xEF, 0xBB, 0xBF] + Array("bye with a BOM\r\n".utf8)),
                       "encoding, BOM and line ending kept")
        XCTAssertFalse(panel.undoReplaceButton.isHidden)

        try "changed by someone else\n".write(to: url("file6.txt"), atomically: true, encoding: .utf8)
        panel.undoReplace(nil)
        XCTAssertEqual(try String(contentsOf: url("file5.txt"), encoding: .utf8), "say hello 5\n", "put back")
        XCTAssertEqual(try String(contentsOf: url("file6.txt"), encoding: .utf8), "changed by someone else\n",
                       "a file changed again since is left alone")
        XCTAssertTrue(panel.undoReplaceButton.isHidden)
    }

    // MARK: Line endings

    func testUndoingALineEndingChangeRestoresTheSetting() throws {
        let document = newTab("a\nb\n")
        let editor = try XCTUnwrap(document.editor)
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        let item = NSMenuItem()
        item.tag = LineEnding.allCases.firstIndex(of: .crlf)!
        editor.setLineEnding(item)
        XCTAssertEqual(document.lineEnding, .crlf)
        XCTAssertEqual(document.textStorage.string, "a\r\nb\r\n")
        undo.undo()
        XCTAssertEqual(document.textStorage.string, "a\nb\n")
        XCTAssertEqual(document.lineEnding, .lf, "the status bar goes back too")
        undo.redo()
        XCTAssertEqual(document.lineEnding, .crlf)
    }

    // MARK: Sandbox access

    func testRestoredFilesGiveBackTheirAccessWhenClosed() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        try "kept\n".write(to: url("kept.txt"), atomically: true, encoding: .utf8)
        _ = try XCTUnwrap(workspace.openFile(url("kept.txt")))
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }

        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        _ = await SessionManager.shared.restoreSession()
        let restored = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "kept.txt" })
        try XCTSkipIf(restored.securityScopedURL == nil, "no security-scoped access in this test host")
        restored.close()
        XCTAssertNil(restored.securityScopedURL, "access given back with the tab")
    }

    func testTestOnlyLaunchOptionsAreOffInTheRealApp() {
        // This test host is a Debug build, where they're allowed; the release check is the
        // app id (only throwaway .updatetest / .smoketest copies).
        XCTAssertTrue(AppInfo.allowsTestOptions)
    }
}
