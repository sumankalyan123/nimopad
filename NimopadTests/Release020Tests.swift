import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.2: version history, private tabs, and taking single changes back in Compare.
@MainActor
final class Release020Tests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private var savedHistory: HistoryManager!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("r020-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        workspace.showWindow(nil)
        savedHistory = HistoryManager.shared
        HistoryManager.shared = HistoryManager(store: HistoryStore(directory: folder.appendingPathComponent("History")))
    }

    override func tearDown() async throws {
        CompareWindowController.shared.close()
        HistoryWindowController.shared.close()
        workspace.performTabUpdates {
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.updateChangeCount(.changeCleared)
                document.isPrivate = false
                document.close()
            }
        }
        HistoryManager.shared = savedHistory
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

    private func type(_ text: String, in document: TextDocument) throws {
        let textView = try XCTUnwrap(document.editor?.textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    private func save(_ document: TextDocument, to url: URL) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            document.save(to: url, ofType: TextDocument.typeName, for: .saveOperation) { _ in done.resume() }
        }
    }

    // MARK: Version history

    func testOpeningSavingAndEditingKeepVersions() async throws {
        let file = url("notes.txt")
        try "first\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(file))
        let history = HistoryManager.shared
        history.flush()
        let key = try XCTUnwrap(history.key(for: document))
        XCTAssertEqual(history.versions(key: key).map(\.kind), [.opened])

        try type("second\n", in: document)
        history.recordEditedNow()               // the timer does this every few minutes
        history.flush()
        XCTAssertEqual(history.versions(key: key).map(\.kind), [.opened, .snapshot])

        await save(document, to: file)
        history.flush()
        let versions = history.versions(key: key)
        XCTAssertEqual(versions.map(\.kind), [.opened, .snapshot], "the saved text equals the snapshot: kept once")
        XCTAssertEqual(history.text(of: versions[0], key: key), "first\n")

        try type("third\n", in: document)
        await save(document, to: file)
        history.flush()
        XCTAssertEqual(history.versions(key: key).last?.kind, .saved)
        XCTAssertEqual(history.text(of: try XCTUnwrap(history.versions(key: key).last), key: key), "first\nsecond\nthird\n")
    }

    func testHistoryWindowRestoresAVersionAsOneUndo() async throws {
        let file = url("a.txt")
        try "old text\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(file))
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false   // one group per "click", as in the app
        defer { undo.groupsByEvent = true }
        undo.beginUndoGrouping()
        try type("new line\n", in: document)
        undo.endUndoGrouping()
        let window = HistoryWindowController.shared
        window.show(for: document)
        XCTAssertEqual(window.versions.count, 1)
        XCTAssertEqual(window.previewView.string, "old text\n")
        XCTAssertTrue(window.restoreButton.isEnabled)
        undo.beginUndoGrouping()
        window.restore(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(document.textStorage.string, "old text\n")
        HistoryManager.shared.flush()
        let key = try XCTUnwrap(window.key)
        XCTAssertEqual(HistoryManager.shared.versions(key: key).last?.kind, .beforeRestore, "the replaced text is kept too")
        document.undoManager?.undo()
        XCTAssertEqual(document.textStorage.string, "old text\nnew line\n")

        window.openAsTab(nil)
        XCTAssertEqual(workspace.activeDocument?.textStorage.string, "old text\n")
        XCTAssertTrue(workspace.activeDocument?.isDocumentEdited == true, "kept like any unsaved tab")
    }

    func testNoVersionsForPrivateTabsSecretsAndKeyFiles() async throws {
        let history = HistoryManager.shared
        let env = url(".env")
        try "A=1\n".write(to: env, atomically: true, encoding: .utf8)
        let envTab = try XCTUnwrap(workspace.openFile(env))
        XCTAssertNil(history.key(for: envTab), ".env files aren't copied")

        let secret = newTab("token: ghp_" + String(repeating: "x", count: 36))
        let secretKey = try XCTUnwrap(history.key(for: secret))
        try type("\nmore", in: secret)
        history.recordEditedNow()
        history.flush()
        XCTAssertTrue(history.versions(key: secretKey).isEmpty, "text with a token isn't copied")

        let note = newTab("plain note")
        try type(" edited", in: note)
        note.isPrivate = true
        XCTAssertNil(history.key(for: note))
        history.recordEditedNow()
        history.flush()
        XCTAssertTrue(history.versions(key: HistoryStore.key(forTab: note.sessionID)).isEmpty)

        let window = HistoryWindowController.shared
        window.show(for: note)
        XCTAssertNil(window.key)
        XCTAssertFalse(window.restoreButton.isEnabled)
    }

    // MARK: Private tabs

    func testPrivateTabsAreNeverWrittenToTheSession() throws {
        let sessionFolder = folder.appendingPathComponent("Session")
        let saved = SessionManager.shared
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        defer { SessionManager.shared = saved }
        let open = newTab("ordinary")
        open.updateChangeCount(.changeDone)
        let hidden = newTab("password = hunter22hunter")
        hidden.updateChangeCount(.changeDone)
        hidden.isPrivate = true
        SessionManager.shared.writeNow(synchronously: true)
        let state = SessionManager.shared.store.loadState().state
        XCTAssertTrue(state.tabs.contains { $0.id == open.sessionID })
        XCTAssertFalse(state.tabs.contains { $0.id == hidden.sessionID }, "a private untitled tab isn't kept")
        XCTAssertFalse(SessionManager.shared.store.snapshotExists(hidden.sessionID))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sessionFolder.path)) ?? []
        for name in files {
            let text = (try? String(contentsOf: sessionFolder.appendingPathComponent(name), encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("hunter22"), "\(name) holds the private text")
        }
    }

    func testATabWithAPasswordOffersToBecomePrivate() async throws {
        let document = newTab("DB_PASSWORD=correct-horse-battery\n")
        let editor = try XCTUnwrap(document.editor)
        await editor.checkForSecretsNow()
        let notice = try XCTUnwrap(editor.secretsNotice, "the notice shows")
        XCTAssertEqual(notice.buttons.first?.title, "Make Private")
        notice.buttons.first?.performClick(nil)
        XCTAssertTrue(document.isPrivate)
        XCTAssertNil(editor.secretsNotice)

        let plain = newTab("Just a shopping list\n")
        await plain.editor?.checkForSecretsNow()
        XCTAssertNil(plain.editor?.secretsNotice)
    }

    // MARK: Compare: taking a change back

    func testCompareTakesOneChangeBackIntoTheTab() async throws {
        let left = newTab("one\ntwo\nthree\nfour\n")
        let right = newTab("one\nTWO\nthree\nFOUR\n")
        let compare = CompareWindowController.shared
        compare.compare(.tab(left.sessionID), with: .tab(right.sessionID))
        XCTAssertEqual(compare.result.hunks.count, 2)
        XCTAssertFalse(compare.useLeftButton.isHidden)
        XCTAssertTrue(compare.useLeftButton.isEnabled, "the first change is selected")
        compare.useLeftChange(nil)
        XCTAssertEqual(right.textStorage.string, "one\ntwo\nthree\nFOUR\n", "only the first change")
        XCTAssertEqual(compare.result.hunks.count, 1)
        compare.useRightChange(nil)
        XCTAssertEqual(left.textStorage.string, "one\ntwo\nthree\nFOUR\n", "the other way round")
        XCTAssertTrue(compare.result.isIdentical)
        right.undoManager?.undo()
        XCTAssertEqual(right.textStorage.string, "one\nTWO\nthree\nFOUR\n", "undoable in the tab")
    }

    func testCompareShowsAKeptVersion() async throws {
        let file = url("b.txt")
        try "alpha\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(file))
        try type("beta\n", in: document)
        let window = HistoryWindowController.shared
        window.show(for: document)
        window.compareWithCurrent(nil)
        let compare = CompareWindowController.shared
        XCTAssertEqual(compare.result.rows.count, 2)
        XCTAssertTrue(compare.useLeftButton.isHidden == false, "a change can come back from the version")
        XCTAssertTrue(compare.useRightButton.isHidden, "the version itself can't be changed")
        compare.useLeftChange(nil)
        XCTAssertEqual(document.textStorage.string, "alpha\n")
    }
}
