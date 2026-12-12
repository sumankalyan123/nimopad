import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Forever tabs (test plan T-S01 … T-S07), using a temporary session folder.
@MainActor
final class SessionManagerTests: XCTestCase {
    private var folder: URL!
    private var manager: SessionManager!
    private var previousShared: SessionManager!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("session-test-\(UUID().uuidString)")
        manager = SessionManager(store: SessionStore(directory: folder))
        previousShared = SessionManager.shared
        SessionManager.shared = manager
    }

    override func tearDown() async throws {
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        SessionManager.shared = previousShared
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func openUntitled(_ text: String) -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        let textView = document.editor!.textView
        textView.insertText(text, replacementRange: textView.selectedRange())
        endOfEvent()
        XCTAssertTrue(document.isDocumentEdited, "typing marks the tab as unsaved")
        return document
    }

    /// What the end of a real keystroke does: AppKit closes the open undo group, and that
    /// is what marks a document as edited. Tests have no real events, so close it here.
    private func endOfEvent() {
        for document in NSDocumentController.shared.documents {
            while let undo = document.undoManager, undo.groupingLevel > 0 { undo.endUndoGrouping() }
        }
    }

    private func savedTabs() -> [SessionTab] {
        manager.flush()
        return manager.store.loadState().state.tabs
    }

    /// Simulates quitting: everything is written, windows close, nothing is deleted.
    private func quit() {
        manager.prepareForTermination()
        for case let document as TextDocument in NSDocumentController.shared.documents { document.close() }
        manager.flush()
    }

    // MARK: Tests

    // T-S01
    func testUnsavedUntitledTabsComeBackAfterQuit() async throws {
        let a = openUntitled("alpha text")
        let b = openUntitled("beta — ü 👋")
        let (idA, idB) = (a.sessionID, b.sessionID)
        let (titleA, titleB) = (a.displayName!, b.displayName!)
        quit()

        let fresh = SessionManager(store: SessionStore(directory: folder))
        SessionManager.shared = fresh
        let count = await fresh.restore()
        XCTAssertEqual(count, 2)

        let documents = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
        let restoredA = try XCTUnwrap(documents.first { $0.sessionID == idA })
        let restoredB = try XCTUnwrap(documents.first { $0.sessionID == idB })
        XCTAssertEqual(restoredA.textStorage.string, "alpha text")
        XCTAssertEqual(restoredB.textStorage.string, "beta — ü 👋")
        XCTAssertTrue(restoredA.isDocumentEdited, "still shows as unsaved")
        XCTAssertEqual(restoredA.displayName, titleA, "keeps its title")
        XCTAssertEqual(restoredB.displayName, titleB)
    }

    func testTabOrderIsKept() async throws {
        let docs = (1...4).map { openUntitled("tab \($0)") }
        let ids = docs.map(\.sessionID)
        manager.writeNow(synchronously: true)
        // Other tabs may exist in the shared workspace; our four must keep their order.
        XCTAssertEqual(savedTabs().map(\.id).filter(ids.contains), ids)
    }

    func testCursorPositionIsRemembered() async throws {
        let document = openUntitled("0123456789")
        document.editor!.textView.setSelectedRange(NSRange(location: 4, length: 3))
        let id = document.sessionID
        quit()

        SessionManager.shared = SessionManager(store: SessionStore(directory: folder))
        await SessionManager.shared.restore()
        let restored = try XCTUnwrap(NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }.first { $0.sessionID == id })
        XCTAssertEqual(restored.editorSelection, NSRange(location: 4, length: 3))
    }

    // T-S02: typing is kept within the debounce window, without quitting (crash safety).
    func testTypingIsWrittenWithoutQuitting() async throws {
        let document = openUntitled("written in the background")
        try await Task.sleep(for: .milliseconds(600))
        manager.flush()
        XCTAssertEqual(manager.store.readSnapshot(for: document.sessionID), "written in the background")
        XCTAssertTrue(savedTabs().contains { $0.id == document.sessionID && $0.hasSnapshot })
    }

    // Closing a tab yourself is a decision: its kept copy goes away.
    func testClosingATabDeletesItsKeptCopy() async throws {
        let document = openUntitled("temporary")
        manager.writeNow(synchronously: true)
        XCTAssertTrue(manager.store.snapshotExists(document.sessionID))
        document.close()
        manager.writeNow(synchronously: true)
        manager.flush()
        XCTAssertFalse(manager.store.snapshotExists(document.sessionID))
        XCTAssertFalse(savedTabs().contains { $0.id == document.sessionID })
    }

    // T-S03: a saved file comes back via its bookmark; unsaved edits on top are kept too.
    func testSavedFileReopensWithUnsavedEdits() async throws {
        let url = folder.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("on disk\n".utf8).write(to: url)

        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        let document = try XCTUnwrap(opened as? TextDocument)
        manager.writeNow(synchronously: true)
        var tab = try XCTUnwrap(savedTabs().first { $0.id == document.sessionID })
        XCTAssertNotNil(tab.fileBookmark)
        XCTAssertFalse(tab.hasSnapshot, "unchanged file needs no kept copy")

        let textView = document.editor!.textView
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        textView.insertText(" + edits", replacementRange: textView.selectedRange())
        endOfEvent()
        let id = document.sessionID
        quit()
        tab = try XCTUnwrap(savedTabs().first { $0.id == id })
        XCTAssertTrue(tab.hasSnapshot)

        SessionManager.shared = SessionManager(store: SessionStore(directory: folder))
        await SessionManager.shared.restore()
        let restored = try XCTUnwrap(NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }.first { $0.sessionID == id })
        XCTAssertEqual(restored.fileURL?.lastPathComponent, "notes.txt")
        XCTAssertEqual(restored.textStorage.string, "on disk + edits\n")
        XCTAssertTrue(restored.isDocumentEdited)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on disk\n", "the file itself was never touched")
    }

    // T-S04: file deleted while the app was closed → unsaved text still comes back.
    func testMissingFileWithUnsavedTextComesBackAsUntitled() async throws {
        let url = folder.appendingPathComponent("gone.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: url)
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        let document = try XCTUnwrap(opened as? TextDocument)
        let textView = document.editor!.textView
        textView.insertText("changed", replacementRange: NSRange(location: 0, length: 8))
        endOfEvent()
        let id = document.sessionID
        quit()
        try FileManager.default.removeItem(at: url)

        SessionManager.shared = SessionManager(store: SessionStore(directory: folder))
        await SessionManager.shared.restore()
        let restored = try XCTUnwrap(NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }.first { $0.sessionID == id })
        XCTAssertEqual(restored.textStorage.string, "changed")
        XCTAssertNil(restored.fileURL)
        XCTAssertTrue(restored.displayName.contains("file missing"))
    }

    func testQuittingTwiceKeepsTheTabs() {
        let document = openUntitled("keep me")
        manager.prepareForTermination()
        document.close()                       // AppKit closes documents while quitting
        manager.prepareForTermination()        // …and the app delegate asks again
        manager.flush()
        XCTAssertTrue(savedTabs().contains { $0.id == document.sessionID }, "the second call must not erase the session")
    }

    func testQuitDoesNotAskToSave() {
        _ = openUntitled("unsaved")
        XCTAssertFalse(NSDocumentController.shared.hasEditedDocuments, "quitting never shows a Save dialog")
    }

    // T-S07
    func testSavingRemovesTheKeptCopy() async throws {
        let document = openUntitled("will be saved")
        manager.writeNow(synchronously: true)
        XCTAssertTrue(manager.store.snapshotExists(document.sessionID))
        document.updateChangeCount(.changeCleared)   // what a successful save does
        manager.writeNow(synchronously: true)
        manager.flush()
        XCTAssertFalse(manager.store.snapshotExists(document.sessionID))
    }
}
