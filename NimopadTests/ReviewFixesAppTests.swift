import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.5, second round (code review and readiness audit of 2026-12-14): format changes kept
/// across launches, safe Open as Text, read-only large-file tabs, one sheet at a time,
/// paste line endings, Replace All undo and links, and smaller fixes.
@MainActor
final class ReviewFixesAppTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        DiskChanges.missingFileGrace = .zero
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        DiskChanges.missingFileGrace = .seconds(1)
        EditorSettings.largeFileThresholdOverride = nil
        workspace.hideFindInFiles()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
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

    private func lineEndingItem(_ ending: LineEnding) -> NSMenuItem {
        let item = NSMenuItem()
        item.tag = LineEnding.allCases.firstIndex(of: ending) ?? 0
        return item
    }

    /// Saves the session, closes every tab and restores the session again (a relaunch).
    private func relaunch(in sessionFolder: URL) async throws {
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }
        _ = await SessionManager.shared.restoreSession()
    }

    // MARK: Sessions

    func testUnsavedFormatChangesToASavedFileSurviveARelaunch() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        try "one\ntwo\n".write(to: url("notes.txt"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("notes.txt")))
        XCTAssertTrue(document.convert(to: .utf16LE))
        document.editor?.setLineEnding(lineEndingItem(.crlf))
        let id = document.sessionID

        try await relaunch(in: sessionFolder)
        let restored = try XCTUnwrap(workspace.tabs.first { $0.sessionID == id })
        XCTAssertEqual(restored.encoding, .utf16LE, "not the file's UTF-8")
        XCTAssertTrue(restored.hasBOM)
        XCTAssertEqual(restored.lineEnding, .crlf)
        XCTAssertTrue(restored.isDocumentEdited)
    }

    func testAConvertedFileWithBadBytesCanStillBeSavedAfterARelaunch() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        // Mostly UTF-8 (so it opens as UTF-8), with one byte that isn't.
        try Data([0x6F, 0x6B, 0x20, 0xFF, 0x0A] + Array("café naïve résumé déjà vu — 😀 ünïcödé\n".utf8)).write(to: url("damaged.txt"))
        let document = try XCTUnwrap(workspace.openFile(url("damaged.txt")))
        XCTAssertTrue(document.hadInvalidBytes)
        XCTAssertTrue(document.convert(to: .utf8))   // "keep the text as shown"
        let id = document.sessionID

        try await relaunch(in: sessionFolder)
        let restored = try XCTUnwrap(workspace.tabs.first { $0.sessionID == id })
        XCTAssertFalse(restored.hadInvalidBytes, "Save isn't blocked again")
        XCTAssertNoThrow(try restored.data(ofType: TextDocument.typeName))
    }

    // MARK: Large files

    func testOpenAsTextKeepsTheTabWhenTheFileCantBeRead() async throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: url("big.log"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("big.log")))
        XCTAssertTrue(document.isLargeFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url("big.log").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url("big.log").path) }
        document.reopenTab(asText: true)
        try await settle()
        XCTAssertTrue(workspace.tabs.contains { $0 === document }, "the tab stays")
        XCTAssertTrue(TextDocument.openNormallyDespiteSize.isEmpty, "nothing left behind")
    }

    func testOpenAsTextKeepsThePlaceAndThePin() async throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: url("big.log"), atomically: true, encoding: .utf8)
        _ = newTab("before")
        let document = try XCTUnwrap(workspace.openFile(url("big.log")))
        _ = newTab("after")
        workspace.togglePin(document)
        let index = try XCTUnwrap(workspace.tabs.firstIndex { $0 === document })
        document.reopenTab(asText: true)
        try await settle()
        let reopened = workspace.tabs[index]
        XCTAssertFalse(reopened === document)
        XCTAssertEqual(reopened.fileURL?.lastPathComponent, "big.log")
        XCTAssertFalse(reopened.isLargeFile)
        XCTAssertTrue(reopened.isPinned)
        XCTAssertFalse(workspace.tabs.contains { $0 === document })
    }

    func testADeletedLargeFileClosesItsTab() async throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: url("big.log"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("big.log")))
        try FileManager.default.removeItem(at: url("big.log"))
        DiskChanges.check()
        try await settle()
        XCTAssertFalse(workspace.tabs.contains { $0 === document }, "no empty \"(deleted)\" tab")
    }

    func testTextToolsDontChangeALargeFileTab() throws {
        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: url("big.log"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("big.log")))
        let upper = try XCTUnwrap(TextTool.all.first { $0.id == "lines.number" })
        document.editor?.apply(upper)
        document.editor?.setLineEnding(lineEndingItem(.crlf))
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(document.textStorage.length, 0)
        let titles = CommandPalette.commands().map(\.title)
        XCTAssertFalse(titles.contains("Number Lines"))
        XCTAssertFalse(titles.contains { $0.hasPrefix("Line Endings:") })
        XCTAssertFalse(titles.contains("Compare…"))
        XCTAssertTrue(titles.contains("Find in Files…"), "the rest is still there")
    }

    func testUTF16FilesAreNotSentToTheFastViewer() throws {
        let text = "[" + String(repeating: "1,", count: 1_000) + "1]"
        try Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }).write(to: url("u16.json"))
        XCTAssertTrue(TextDocument.isMultiByteUnitText(at: url("u16.json")))
        try text.write(to: url("u8.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(TextDocument.isMultiByteUnitText(at: url("u8.json")))
    }

    func testAMatchFarAlongALongLineIsShown() throws {
        let line = String(repeating: "x", count: 9_000) + "NEEDLE" + String(repeating: "y", count: 3_000)
        try (line + "\n").write(to: url("long.txt"), atomically: true, encoding: .utf8)
        let file = try LargeTextFile(url: url("long.txt"), indexNow: true)
        let hit = try XCTUnwrap(file.find("NEEDLE", from: 0, caseSensitive: true))
        let shown = try XCTUnwrap(LargeFileTextView.lineText(for: (hit, file.characterRange(of: hit)), in: file, maxLength: 4_000))
        XCTAssertEqual((shown.text as NSString).substring(with: shown.range), "NEEDLE")
        XCTAssertTrue(shown.text.hasPrefix("… "))
        XCTAssertLessThanOrEqual(shown.text.count, 4_002)
    }

    // MARK: Tabs

    func testCloseOtherTabsClosesThemInTurn() async throws {
        let keep = newTab("keep")
        for n in 0..<4 { _ = newTab("tab \(n)") }
        for document in workspace.tabs { document.updateChangeCount(.changeCleared) }
        workspace.closeOthers(than: keep)
        try await settle()
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertTrue(workspace.tabs.first === keep)
    }

    func testSaveAllSavesEveryFileInTurn() async throws {
        var documents: [TextDocument] = []
        for n in 0..<3 {
            try "v\(n)\n".write(to: url("s\(n).txt"), atomically: true, encoding: .utf8)
            let document = try XCTUnwrap(workspace.openFile(url("s\(n).txt")))
            document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "edited ")
            document.updateChangeCount(.changeDone)
            documents.append(document)
        }
        workspace.saveAllDocuments(nil)
        for _ in 0..<50 where documents.contains(where: \.isDocumentEdited) { try await Task.sleep(for: .milliseconds(20)) }
        for n in 0..<3 {
            XCTAssertEqual(try String(contentsOf: url("s\(n).txt"), encoding: .utf8), "edited v\(n)\n")
        }
    }

    func testWorkspaceCommandsWorkWithAnotherWindowInFront() {
        // With Settings or Compare in front, these menu items land on the app delegate.
        for action in [#selector(WorkspaceWindowController.openFolderPanel(_:)),
                       #selector(WorkspaceWindowController.showFindInFiles(_:)),
                       #selector(WorkspaceWindowController.showCommandPalette(_:)),
                       #selector(WorkspaceWindowController.saveAllDocuments(_:))] {
            XCTAssertTrue((NSApp.delegate as? NSObject)?.responds(to: action) == true, "\(action)")
        }
    }

    // MARK: Editing

    func testPastedLineBreaksBecomeTheDocumentsOwn() throws {
        let document = newTab("")
        let textView = try XCTUnwrap(document.editor?.textView)
        document.lineEnding = .crlf
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("nimo-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("a\nb\rc", forType: .string)
        XCTAssertTrue(textView.readSelection(from: pasteboard, type: .string))
        XCTAssertEqual(textView.string, "a\r\nb\r\nc")

        // A file that came with mixed line endings keeps whatever is pasted.
        document.keepsMixedLineEndings = true
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        pasteboard.clearContents()
        pasteboard.setString("\nd", forType: .string)
        XCTAssertTrue(textView.readSelection(from: pasteboard, type: .string))
        XCTAssertEqual(textView.string, "a\r\nb\r\nc\nd")
        pasteboard.releaseGlobally()
    }

    func testSelectAllOccurrencesRefusesTensOfThousandsOfCursors() throws {
        let document = newTab(String(repeating: "a ", count: EditorTextView.maxCursors + 1))
        let textView = try XCTUnwrap(document.editor?.textView)
        textView.setSelectedRange(NSRange(location: 0, length: 1))
        textView.selectAllOccurrences(nil)
        XCTAssertFalse(textView.hasMultipleCursors)
    }

    // MARK: Replace All on disk

    func testUndoReplacePutsFilesBackAndLinksStayLinks() async throws {
        let count = FindInFilesPanel.maxFilesAsTabs + 2
        for n in 0..<count { try "alpha \(n)\n".write(to: url("f\(n).txt"), atomically: true, encoding: .utf8) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("review-target-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: outside) }
        try "alpha linked\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: url("link.txt"), withDestinationURL: outside)

        let panel = workspace.content.findPanel
        workspace.openFolder(folder)
        workspace.showFindInFiles(nil)
        panel.findField.stringValue = "alpha"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        panel.replaceField.stringValue = "beta"
        let replacedCount = await panel.replaceAllAndWait()
        XCTAssertEqual(replacedCount, count + 1)

        let link = try FileManager.default.attributesOfItem(atPath: url("link.txt").path)[.type] as? FileAttributeType
        XCTAssertEqual(link, .typeSymbolicLink, "still a link")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "beta linked\n", "the file it points to changed")

        panel.undoReplace(nil)
        XCTAssertEqual(try String(contentsOf: url("f3.txt"), encoding: .utf8), "alpha 3\n")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "alpha linked\n")
        XCTAssertTrue(panel.lastDirectWrites.isEmpty)
    }
}
