import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.3: never lose or silently replace text — files changed by other apps (while open, or
/// while Nimopad was closed), session writes that fail, files that aren't available, drops.
@MainActor
final class DataSafetyTests: XCTestCase {
    private var folder: URL!
    private var sessionFolder: URL!
    private var previousShared: SessionManager!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("safety-\(UUID().uuidString)")
        sessionFolder = folder.appendingPathComponent("session")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        previousShared = SessionManager.shared
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }
        WorkspaceWindowController.shared.showWindow(nil)
    }

    override func tearDown() async throws {
        DiskChanges.answerForTests = nil
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        SessionManager.shared = previousShared
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessionFolder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Another app writes the file (with a clearly newer date).
    private func changeOnDisk(_ url: URL, to text: String) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: url.path)
    }

    private func type(_ text: String, in document: TextDocument) {
        let textView = document.editor!.textView
        textView.insertText(text, replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        document.updateChangeCount(.changeDone)
    }

    // MARK: Changed by another app while open

    func testUneditedTabReloadsWhenTheFileChanges() throws {
        let url = try file("a.txt", "version 1\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        try changeOnDisk(url, to: "version 2 from git\n")
        XCTAssertNotNil(document.changedOnDiskDate)
        DiskChanges.check()
        XCTAssertEqual(document.textStorage.string, "version 2 from git\n", "reloaded quietly")
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertNil(document.changedOnDiskDate)
    }

    func testMacOSReportsTheChangeByItself() throws {
        let url = try file("watched.txt", "before\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        // Another process writes it (not through Nimopad, not through a coordinator).
        try changeOnDisk(url, to: "after\n")
        let deadline = Date().addingTimeInterval(5)
        while document.textStorage.string != "after\n" && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(document.textStorage.string, "after\n", "reloaded without switching apps")
    }

    func testEditedTabAsksAndCanKeepTheEdits() throws {
        let url = try file("b.txt", "base\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        type("my edit", in: document)
        try changeOnDisk(url, to: "theirs\n")
        var asked: [TextDocument] = []
        DiskChanges.answerForTests = { asked = $0; return false }      // Keep My Edits
        DiskChanges.check()
        XCTAssertTrue(asked.contains { $0 === document }, "it asks instead of deciding")
        XCTAssertEqual(document.textStorage.string, "base\nmy edit", "edits kept")
        XCTAssertNil(document.changedOnDiskDate, "decided: it won't ask again")
    }

    func testEditedTabCanLoadTheFileFromDisk() throws {
        let url = try file("c.txt", "base\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        type("my edit", in: document)
        try changeOnDisk(url, to: "theirs\n")
        DiskChanges.answerForTests = { _ in true }                     // Load from Disk
        DiskChanges.check()
        XCTAssertEqual(document.textStorage.string, "theirs\n")
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testOwnSaveIsNotMistakenForAnotherApp() throws {
        let url = try file("d.txt", "one\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        type("two", in: document)
        let saved = expectation(description: "saved")
        document.save(to: url, ofType: TextDocument.typeName, for: .saveOperation) { _ in saved.fulfill() }
        wait(for: [saved], timeout: 5)
        XCTAssertNil(document.changedOnDiskDate)
    }

    // MARK: Changed while Nimopad was closed

    func testRestoredEditsAskWhenTheFileChangedMeanwhile() async throws {
        let url = try file("notes.txt", "v1\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        let id = document.sessionID
        type("X", in: document)
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }

        try changeOnDisk(url, to: "v2 from git\n")                      // while "closed"

        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }
        _ = await SessionManager.shared.restoreSession()
        let restored = try XCTUnwrap(NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
            .first { $0.sessionID == id })
        XCTAssertEqual(restored.textStorage.string, "v1\nX", "the unsaved edits come back")
        XCTAssertNotNil(restored.changedOnDiskDate, "and the newer disk version is noticed")
        var asked = false
        DiskChanges.answerForTests = { documents in asked = documents.contains { $0 === restored }; return true }
        DiskChanges.check()
        XCTAssertTrue(asked, "⌘S can no longer silently replace the newer file: the user is asked")
        XCTAssertEqual(restored.textStorage.string, "v2 from git\n")
    }

    // MARK: Session writes that fail

    func testAFailedSessionWriteIsReportedAndQuittingAsks() throws {
        let manager = SessionManager.shared
        var reported: [String] = []
        manager.onWriteFailure = { reported.append($0) }
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        type("precious", in: document)
        XCTAssertNil(manager.writeNow(synchronously: true), "works normally")

        // The session folder becomes unwritable (disk full, permissions…).
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sessionFolder.path)
        type(" more", in: document)
        XCTAssertNotNil(manager.writeNow(synchronously: true))
        XCTAssertTrue(manager.lastWriteFailed)
        XCTAssertEqual(reported.count, 1, "the user is told")
        XCTAssertNotNil(manager.writeNow(synchronously: true))
        XCTAssertEqual(reported.count, 1, "…once, not on every retry")
        XCTAssertTrue(NSDocumentController.shared.hasEditedDocuments, "quitting asks about unsaved changes again")
        XCTAssertFalse(manager.prepareForTermination(), "and doesn't pretend the text was kept")

        // Fixed: writing works again and everything is written, not only the latest change.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessionFolder.path)
        XCTAssertNil(manager.writeNow(synchronously: true))
        XCTAssertFalse(manager.lastWriteFailed)
        XCTAssertFalse(NSDocumentController.shared.hasEditedDocuments)
        XCTAssertEqual(manager.store.readSnapshot(for: document.sessionID), "precious more")
    }

    // MARK: Files that aren't available

    func testTabsOfUnavailableFilesAreKeptForLater() async throws {
        let url = try file("usb.txt", "on a stick\n")
        let document = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        let id = document.sessionID
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }
        // "Unplugged": the file is gone. (Moving it wouldn't do: bookmarks follow a moved file.)
        let parked = folder.appendingPathComponent("parked.txt")
        try FileManager.default.copyItem(at: url, to: parked)
        try FileManager.default.removeItem(at: url)

        var manager = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared = manager
        let report = await manager.restoreSession()
        XCTAssertEqual(report.unavailable.map(\.id), [id], "reported, not silently dropped")
        XCTAssertNotNil(report.unavailable.first?.unavailableSince)
        manager.writeNow(synchronously: true)
        XCTAssertTrue(manager.store.loadState().state.tabs.contains { $0.id == id }, "still in the session")

        try FileManager.default.copyItem(at: parked, to: url)           // "plugged back in"
        manager = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared = manager
        let again = await manager.restoreSession()
        XCTAssertTrue(again.unavailable.isEmpty)
        XCTAssertTrue(NSDocumentController.shared.documents.contains { ($0 as? TextDocument)?.sessionID == id },
                      "the tab is back")
    }

    func testUnavailableTabsCanBeForgotten() async throws {
        let url = try file("gone.txt", "x\n")
        _ = try XCTUnwrap(WorkspaceWindowController.shared.openFile(url))
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }
        try FileManager.default.removeItem(at: url)
        let manager = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared = manager
        let report = await manager.restoreSession()
        XCTAssertEqual(report.unavailable.count, 1)
        manager.forgetUnavailableTabs()
        manager.writeNow(synchronously: true)
        XCTAssertTrue(manager.store.loadState().state.tabs.isEmpty)
    }

    // MARK: Dropping files

    func testFilesOnThePasteboardAreFound() throws {
        let url = try file("dropped.txt", "x")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("nimopad-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        XCTAssertEqual(EditorTextView.fileURLs(in: pasteboard).map(\.lastPathComponent), ["dropped.txt"])
        pasteboard.releaseGlobally()
    }
}
