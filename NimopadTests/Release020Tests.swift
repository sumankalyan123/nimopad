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
        EditorSettings.opensLogsInViewerOverride = true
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
        EditorSettings.opensLogsInViewerOverride = false
        LargeFileViewer.followedFiles.removeAll()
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

    func testHistoryWindowSummarySaysAgeAndWhetherItDiffers() {
        let now = Date()
        let fresh = HistoryVersion(id: "a", date: now.addingTimeInterval(-5), kind: .saved, length: 3, hash: "x")
        XCTAssertEqual(HistoryWindowController.summary(of: fresh, text: "abc", current: "abc", now: now),
                       "From a moment ago · Same as the tab now")
        let older = HistoryVersion(id: "b", date: now.addingTimeInterval(-3600), kind: .saved, length: 3, hash: "y")
        let line = HistoryWindowController.summary(of: older, text: "abc", current: "abd", now: now)
        XCTAssertTrue(line.hasPrefix("From "), line)
        XCTAssertFalse(line.contains("moment"), line)
        XCTAssertTrue(line.hasSuffix("Different from the tab now"), line)
        XCTAssertEqual(HistoryWindowController.summary(of: fresh, text: nil, current: "abc", now: now), "From a moment ago")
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

    // MARK: Log viewer

    private func openLog(_ name: String, _ text: String) async throws -> (TextDocument, LargeFileViewer) {
        try text.write(to: url(name), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url(name)))
        let viewer = try XCTUnwrap(document.largeViewer, ".log files open in the log viewer")
        await viewer.waitUntilIndexed()
        return (document, viewer)
    }

    private func append(_ text: String, to name: String) throws {
        let handle = try FileHandle(forWritingTo: url(name))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func testLogsOpenInTheViewerWithColouredLevels() async throws {
        let (_, viewer) = try await openLog("app.log", "2026-12-14 10:00:00 INFO start\n2026-12-14 10:00:01 ERROR boom\n")
        viewer.layoutSubtreeIfNeeded()
        viewer.textView.display()
        XCTAssertTrue(viewer.textView.showsLevels)
        XCTAssertTrue(viewer.infoLabel.stringValue.hasPrefix("Log, read-only"), viewer.infoLabel.stringValue)
        XCTAssertFalse(viewer.followButton.isHidden)
    }

    func testFilterShowsOrHidesMatchingLines() async throws {
        let lines = (0..<100).map { $0 % 10 == 0 ? "ERROR \($0)" : "info \($0)" }
        let (_, viewer) = try await openLog("filter.log", lines.joined(separator: "\n") + "\n")
        viewer.filterField.stringValue = "error"
        viewer.applyFilter(nil)
        await viewer.waitForFilter()
        XCTAssertEqual(viewer.textView.rowCount, 10)
        XCTAssertEqual(viewer.textView.line(forRow: 3), 30)
        XCTAssertEqual(viewer.filterStatus.stringValue, "10 of 100 lines")
        viewer.textView.selection = 2...3
        viewer.textView.copy(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "ERROR 20\nERROR 30", "copies the lines shown")

        viewer.filterModePopUp.selectItem(at: 1)      // hide them instead
        viewer.applyFilter(nil)
        await viewer.waitForFilter()
        XCTAssertEqual(viewer.textView.rowCount, 90)
        XCTAssertEqual(viewer.textView.line(forRow: 9), 11)

        viewer.goTo(line: 50)                         // a hidden line: the filter goes away
        XCTAssertNil(viewer.textView.filter)
        XCTAssertEqual(viewer.textView.currentLine, 50)

        viewer.filterField.stringValue = ""
        viewer.applyFilter(nil)
        XCTAssertEqual(viewer.textView.rowCount, 100)
    }

    func testFollowShowsNewLinesAndRotationReopens() async throws {
        let (document, viewer) = try await openLog("follow.log", "line 1\nline 2\n")
        viewer.isFollowing = true
        try append("line 3\nERROR line 4\n", to: "follow.log")
        XCTAssertTrue(viewer.refreshFromDisk())
        await viewer.waitForGrowth()
        XCTAssertEqual(viewer.file.lineCount, 4)
        XCTAssertEqual(viewer.file.line(3), "ERROR line 4")
        XCTAssertGreaterThanOrEqual(viewer.textView.topLine, viewer.textView.maxTopLine - 1, "follows the end")

        // The filter keeps up with new lines.
        viewer.filterField.stringValue = "error"
        viewer.applyFilter(nil)
        await viewer.waitForFilter()
        try append("ERROR line 5\nok\n", to: "follow.log")
        viewer.refreshFromDisk()
        await viewer.waitForGrowth()
        XCTAssertEqual(viewer.textView.filter?.matches, [3, 4])

        // Rotated (replaced by a new file): the tab reads it again, and keeps following.
        try "fresh\n".write(to: url("follow.log"), atomically: true, encoding: .utf8)
        XCTAssertFalse(viewer.refreshFromDisk())
        for _ in 0..<40 where workspace.tabs.first(where: { $0.fileURL?.lastPathComponent == "follow.log" }) === document {
            try await Task.sleep(for: .milliseconds(25))
        }
        let now = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "follow.log" })
        XCTAssertFalse(now === document)
        let newViewer = try XCTUnwrap(now.largeViewer)
        await newViewer.waitUntilIndexed()
        try await Task.sleep(for: .milliseconds(300))     // the index tick turns following back on
        XCTAssertTrue(newViewer.isFollowing)
        newViewer.isFollowing = false
        XCTAssertTrue(LargeFileViewer.followedFiles.isEmpty)
    }

    func testJumpToTime() async throws {
        var calendar = Calendar.current
        calendar.timeZone = .current
        let lines = (0..<600).map { String(format: "2026-12-14 %02d:%02d:00 INFO tick", $0 / 60, $0 % 60) }
        let (_, viewer) = try await openLog("time.log", lines.joined(separator: "\n") + "\n")
        let target = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 7, minute: 15)))
        let line = await withCheckedContinuation { (done: CheckedContinuation<Int?, Never>) in
            viewer.jump(to: target) { done.resume(returning: $0) }
        }
        XCTAssertEqual(line, 435)
        XCTAssertEqual(viewer.textView.currentLine, 435)
    }

    func testAGrownLargeFileIsReadInPlace() async throws {
        let (document, viewer) = try await openLog("grow.log", "a\nb\n")
        try append("c\n", to: "grow.log")
        DiskChanges.check()
        await viewer.waitForGrowth()
        XCTAssertTrue(workspace.tabs.contains { $0 === document }, "not reopened")
        XCTAssertEqual(viewer.file.lineCount, 3)
        XCTAssertFalse(document.largeFileChangedOnDisk)
    }

    // MARK: Quick capture

    func testQuickCaptureMakesAndAddsToNotes() throws {
        let capture = QuickCapture.shared
        let first = try XCTUnwrap(capture.newNote(with: "idea one"))
        XCTAssertTrue(workspace.activeDocument === first)
        XCTAssertEqual(first.textStorage.string, "idea one")
        XCTAssertTrue(first.isDocumentEdited, "kept like any unsaved tab")

        let pasteboard = NSPasteboard(name: .init("nimo-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("idea two", forType: .string)
        var error: NSString?
        capture.addSelectionToNote(pasteboard, userData: nil, error: &error)
        XCTAssertNil(error)
        XCTAssertEqual(first.textStorage.string, "idea one\nidea two\n", "added to the last note")

        pasteboard.clearContents()
        pasteboard.setString("fresh", forType: .string)
        capture.newNoteFromSelection(pasteboard, userData: nil, error: &error)
        XCTAssertEqual(workspace.activeDocument?.textStorage.string, "fresh")
        XCTAssertFalse(workspace.activeDocument === first)

        first.close()
        capture.addToNote("after closing")         // the last note is gone: a new one
        XCTAssertEqual(workspace.activeDocument?.textStorage.string, "fresh\nafter closing\n",
                       "the newest note is the last captured one")
        pasteboard.clearContents()
        capture.addSelectionToNote(pasteboard, userData: nil, error: &error)
        XCTAssertNotNil(error, "no text: says so")
    }

    func testShortcutsRegisterWithTheSystem() {
        QuickCapture.shared.registerHotKeys()
        defer { QuickCapture.shared.unregisterHotKeys() }
        XCTAssertEqual(QuickCapture.shared.registeredHotKeyCount, 2)
        QuickCapture.shared.unregisterHotKeys()
        XCTAssertEqual(QuickCapture.shared.registeredHotKeyCount, 0)
    }

    func testServicesAreDeclared() throws {
        let services = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
        XCTAssertEqual(Set(services.compactMap { $0["NSMessage"] as? String }), ["newNoteFromSelection", "addSelectionToNote"])
        for service in services {
            XCTAssertTrue(QuickCapture.shared.responds(to: NSSelectorFromString((service["NSMessage"] as? String ?? "") + ":userData:error:")))
        }
    }

    // MARK: Macros and column editing

    func testMacroQuotesEveryLineToTheEnd() throws {
        let document = newTab("alpha\nbeta\ngamma\n")
        let editor = try XCTUnwrap(document.editor)
        let textView = editor.textView
        workspace.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true; MacroRecorder.shared.reset() }

        undo.beginUndoGrouping()
        editor.toggleMacroRecording(nil)
        XCTAssertTrue(MacroRecorder.shared.isRecording)
        XCTAssertFalse(try XCTUnwrap(document.editor?.statusBar).macroLabel.isHidden, "the status bar says so")
        textView.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
        textView.insertText("\",", replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.doCommand(by: #selector(NSResponder.moveDown(_:)))
        textView.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
        editor.toggleMacroRecording(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(MacroRecorder.shared.current.steps.count, 5)
        XCTAssertEqual(textView.string, "\"alpha\",\nbeta\ngamma\n")

        undo.beginUndoGrouping()
        let runs = MacroRecorder.shared.play(in: textView, toEnd: true)
        undo.endUndoGrouping()
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(textView.string, "\"alpha\",\n\"beta\",\n\"gamma\",\n")
        undo.undo()
        XCTAssertEqual(textView.string, "\"alpha\",\nbeta\ngamma\n", "all runs undo in one step")
    }

    func testMacrosWithFindAndMenuCommandsAndSavedMacros() throws {
        let document = newTab("id=1 x\nid=22 y\nid=333 z\n")
        let editor = try XCTUnwrap(document.editor)
        let textView = editor.textView
        workspace.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        let recorder = MacroRecorder.shared
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true; recorder.reset(); recorder.saved = [] }

        undo.beginUndoGrouping()
        recorder.startRecording(in: textView)
        let bar = editor.findBar
        bar.findField.stringValue = #"\d+"#
        bar.regexButton.state = .on
        bar.move(forward: true)                                 // selects "1"
        let item = NSMenuItem(title: "Upper", action: #selector(NSResponder.uppercaseWord(_:)), keyEquivalent: "")
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: nil, userInfo: ["MenuItem": item])
        textView.insertText("#", replacementRange: NSRange(location: NSNotFound, length: 0))
        recorder.stopRecording()
        undo.endUndoGrouping()
        XCTAssertEqual(recorder.current.steps.first, .find(query: #"\d+"#, caseSensitive: false, wholeWord: false, regex: true, forward: true))
        XCTAssertTrue(recorder.current.steps.contains(.action("uppercaseWord:", tag: 0, object: nil)), "menu commands to the editor")
        XCTAssertEqual(textView.string, "id=# x\nid=22 y\nid=333 z\n")

        recorder.saveCurrent(as: "Number to hash")
        XCTAssertEqual(recorder.saved.map(\.name), ["Number to hash"])
        let saved = try XCTUnwrap(recorder.saved.first)
        recorder.reset()
        undo.beginUndoGrouping()
        XCTAssertEqual(recorder.play(saved, in: textView, toEnd: true), 2, "stops when Find finds nothing more")
        undo.endUndoGrouping()
        XCTAssertEqual(textView.string, "id=# x\nid=# y\nid=# z\n")

        // The saved macro shows in Edit ▸ Macros.
        let menu = NSMenu()
        menu.addItem(withTitle: "Start Recording", action: nil, keyEquivalent: "")
        SavedMacrosMenu.shared.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.last?.title, "Number to hash")
        recorder.deleteSaved(named: "Number to hash")
        SavedMacrosMenu.shared.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.count, 1)
    }

    func testInsertNumberSequenceAtEveryCursor() throws {
        let document = newTab("a\nb\nc\n")
        let editor = try XCTUnwrap(document.editor)
        editor.textView.setCursors([NSRange(location: 0, length: 0), NSRange(location: 2, length: 0), NSRange(location: 4, length: 0)])
        editor.insertNumbers(start: 8, step: 1, width: 2)
        XCTAssertEqual(editor.textView.string, "08a\n09b\n10c\n")
    }

    // MARK: A better Replace

    private func findBar(for document: TextDocument, _ query: String, regex: Bool = false) throws -> FindBar {
        let editor = try XCTUnwrap(document.editor)
        editor.performFind(.showReplaceInterface)
        let bar = editor.findBar
        bar.findField.stringValue = query
        bar.regexButton.state = regex ? .on : .off
        bar.caseButton.state = .off
        bar.wordButton.state = .off
        bar.searchNow(select: false)
        return bar
    }

    func testReplacePreviewListsChangesAndReplacesOnlyTheChecked() throws {
        let document = newTab("v1 = 1\nv2 = 2\nv3 = 3\n")
        let bar = try findBar(for: document, #"v(\d)"#, regex: true)
        bar.replaceField.stringValue = "value$1"
        XCTAssertTrue(bar.previewButton.isEnabled)
        bar.previewReplacements(nil)
        let sheet = try XCTUnwrap(bar.previewSheet)
        XCTAssertEqual(sheet.changes.count, 3)
        XCTAssertEqual(sheet.changes.map(\.line), [1, 2, 3])
        XCTAssertEqual(sheet.changes[1].before.string, "v2 = 2")
        XCTAssertEqual(sheet.changes[1].after.string, "value2 = 2")
        sheet.setChecked(false, at: 1)
        XCTAssertEqual(sheet.summaryLabel.stringValue, "2 of 3 checked")
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true }
        undo.beginUndoGrouping()
        sheet.replaceChecked(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(document.textStorage.string, "value1 = 1\nv2 = 2\nvalue3 = 3\n")
        XCTAssertEqual(bar.matches.count, 1, "searched again")
        undo.undo()
        XCTAssertEqual(document.textStorage.string, "v1 = 1\nv2 = 2\nv3 = 3\n", "one undo step")
    }

    func testSavedAndRecentSearches() throws {
        let savedBefore = SavedSearches.saved, recentBefore = SavedSearches.recent
        defer { SavedSearches.saved = savedBefore; SavedSearches.recent = recentBefore }
        SavedSearches.saved = []
        SavedSearches.recent = []
        let document = newTab("TODO one\nFIXME two\n")
        let bar = try findBar(for: document, "TODO|FIXME", regex: true)
        bar.replaceField.stringValue = "NOTE"
        bar.findNext(nil)
        XCTAssertEqual(SavedSearches.recent.first, SavedSearch(query: "TODO|FIXME", replacement: "NOTE", options: SearchOptions(regex: true)))

        SavedSearches.save(bar.currentSearch, as: "Tasks")
        bar.findField.stringValue = "something else"
        bar.regexButton.state = .off
        bar.apply(try XCTUnwrap(SavedSearches.saved.first))
        XCTAssertEqual(bar.findField.stringValue, "TODO|FIXME")
        XCTAssertEqual(bar.regexButton.state, .on)
        XCTAssertEqual(bar.matches.count, 2)

        let menu = SavedSearches.menu(current: { bar.currentSearch }, apply: { bar.apply($0) }, window: { nil })
        let titles = menu.items.map(\.title)
        XCTAssertTrue(titles.contains("Save Search…"))
        XCTAssertTrue(titles.contains("Tasks"))
        XCTAssertTrue(titles.contains("Delete Saved Search"))
        XCTAssertTrue(titles.contains { $0.hasPrefix("TODO|FIXME → NOTE") }, "recent: \(titles)")
        SavedSearches.delete(named: "Tasks")
        XCTAssertTrue(SavedSearches.saved.isEmpty)
    }

    func testFindInFilesShowsReplacementsWhileTyping() async throws {
        try "let total = 1\n".write(to: url("a.swift"), atomically: true, encoding: .utf8)
        let panel = workspace.content.findPanel
        workspace.openFolder(folder)
        defer { for folder in workspace.folders { workspace.closeFolder(folder) }; workspace.hideFindInFiles() }
        workspace.showFindInFiles(nil)
        panel.replaceField.stringValue = ""          // the panel is shared: earlier tests may have filled it
        panel.findField.stringValue = "total"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        let match = try XCTUnwrap(panel.groups.first?.matches.first?.match)
        XCTAssertNil(panel.previewReplacement(for: match), "no preview while Replace is empty")
        panel.replaceField.stringValue = "sum"
        XCTAssertEqual(panel.previewReplacement(for: match), "sum")
        XCTAssertEqual(SavedSearches.recent.first?.query, "total", "Find in Files searches are remembered")
    }

    // MARK: CSV and JSON views

    func testCSVOpensAsATableWithColouredColumns() async throws {
        try "name;city;age\nAda;London;36\n\"Lin; Q\";Paris;41\n".write(to: url("people.csv"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("people.csv")))
        XCTAssertEqual(document.language, .csv)
        let editor = try XCTUnwrap(document.editor)
        XCTAssertEqual(editor.previewKind, .table)
        editor.toggleMarkdownPreview(nil)
        XCTAssertTrue(editor.isShowingPreview)
        XCTAssertTrue(editor.preview.isHidden, "not the Markdown preview")
        let table = editor.dataPreview
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in table.render(document.textStorage.string) { done.resume() } }
        XCTAssertEqual(table.tableView.numberOfRows, 2)
        XCTAssertEqual(table.tableView.tableColumns.map(\.title), ["name", "city", "age"])
        XCTAssertEqual(table.summaryLabel.stringValue, "2 rows × 3 columns")
        let cell = (table.tableView(table.tableView, viewFor: table.tableView.tableColumns[0], row: 1) as? NSTableCellView)?.textField
        XCTAssertEqual(cell?.stringValue, "Lin; Q")
        table.headerCheckbox.performClick(nil)
        XCTAssertEqual(table.tableView.numberOfRows, 3, "the first row is data now")
        let item = NSMenuItem(title: "", action: #selector(EditorViewController.toggleMarkdownPreview(_:)), keyEquivalent: "")
        XCTAssertTrue(editor.validateMenuItem(item))
        XCTAssertEqual(item.title, "Table Preview")
        editor.toggleMarkdownPreview(nil)
        XCTAssertFalse(editor.isShowingPreview)
        XCTAssertTrue(table.isHidden)
    }

    func testJSONTreeWithPaths() async throws {
        try #"{"users": [{"name": "Ada", "tags": ["x"]}], "count": 1}"#.write(to: url("data.json"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("data.json")))
        let editor = try XCTUnwrap(document.editor)
        XCTAssertEqual(editor.previewKind, .tree)
        editor.toggleMarkdownPreview(nil)
        let tree = editor.dataPreview
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in tree.render(document.textStorage.string) { done.resume() } }
        let outline = tree.outlineView
        XCTAssertTrue(tree.summaryLabel.stringValue.hasPrefix("Object, 2 keys"), tree.summaryLabel.stringValue)
        outline.expandItem(nil, expandChildren: true)
        let paths = (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? JSONNode)?.path }
        XCTAssertEqual(paths, [".users", ".users[0]", ".users[0].name", ".users[0].tags", ".users[0].tags[0]", ".count"],
                       "the tree starts with the top-level keys")
        outline.selectRowIndexes([2], byExtendingSelection: false)
        tree.copyPath(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), ".users[0].name")
        tree.copyValue(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Ada")

        try XCTUnwrap(document.editor).textView.insertText("{oops", replacementRange: NSRange(location: 0, length: 0))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in tree.render(document.textStorage.string) { done.resume() } }
        XCTAssertEqual(tree.summaryLabel.stringValue, "Not valid JSON yet")
        XCTAssertEqual(outline.numberOfRows, 0)
    }

    // MARK: The nimo command

    func testNimoLinksGoToALineAndWaitForTheTab() async throws {
        let file = url("main.swift")
        try (1...50).map { "line \($0)" }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let bridge = CommandLineBridge.shared
        let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        // The line can arrive before the file is open: it's applied when the tab opens.
        XCTAssertTrue(bridge.handle(URL(string: "nimopad://goto?path=\(path)&line=20&column=3")!))
        (NSApp.delegate as? AppDelegate)?.application(NSApp, open: [file])
        let document = try XCTUnwrap(workspace.tabs.first { $0.fileURL?.lastPathComponent == "main.swift" })
        for _ in 0..<20 where document.editor?.textView.selectedRange().location == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let index = document.lineIndex
        let selection = try XCTUnwrap(document.editor?.textView.selectedRange())
        XCTAssertEqual(index.lineNumber(at: selection.location), 20)
        XCTAssertEqual(selection.location - index.startOffset(ofLine: 20), 2, "column 3")

        // --wait: a notification named after the token when the tab closes.
        let token = "test-\(UUID().uuidString)"
        let closed = expectation(description: "told nimo")
        let observer = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("app.nimopad.closed.\(token)"),
                                                                           object: nil, queue: .main) { _ in closed.fulfill() }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }
        (NSApp.delegate as? AppDelegate)?.application(NSApp, open: [URL(string: "nimopad://wait?path=\(path)&token=\(token)")!])
        XCTAssertEqual(bridge.waitingTokens(for: file.path), [token])
        document.close()
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertTrue(bridge.waitingTokens(for: file.path).isEmpty)
    }

    func testNimoPipedTextBecomesANote() throws {
        let name = "app.nimopad.cli.\(UUID().uuidString)"
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        pasteboard.clearContents()
        pasteboard.setString("piped output\n", forType: .string)
        defer { pasteboard.releaseGlobally() }
        CommandLineBridge.shared.handle(URL(string: "nimopad://note?pasteboard=\(name)")!)
        XCTAssertEqual(workspace.activeDocument?.textStorage.string, "piped output\n")
        // Other pasteboards are ignored (a web page can't make Nimopad read them).
        let count = workspace.tabs.count
        CommandLineBridge.shared.handle(URL(string: "nimopad://note?pasteboard=general")!)
        XCTAssertEqual(workspace.tabs.count, count)
        XCTAssertFalse(CommandLineBridge.shared.handle(URL(string: "https://example.com")!))
    }

    func testTheCommandIsInsideTheAppAndRegistered() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: CommandLineBridge.toolPath), CommandLineBridge.toolPath)
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertTrue(types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("nimopad") == true })
        XCTAssertTrue(CommandLineBridge.installCommand.contains("/usr/local/bin/nimo"))
    }

    // MARK: Shortcuts

    func testShortcutsActions() async throws {
        let newNote = NewNoteIntent()
        newNote.text = "from Shortcuts"
        _ = try await newNote.perform()
        let note = try XCTUnwrap(workspace.activeDocument)
        XCTAssertEqual(note.textStorage.string, "from Shortcuts")

        let add = AddToNoteIntent()
        add.text = "more"
        _ = try await add.perform()
        XCTAssertEqual(note.textStorage.string, "from Shortcuts\nmore\n")

        let read = FrontTabTextIntent()
        read.selectionOnly = false
        let all = try await read.perform()
        XCTAssertEqual(all.value, "from Shortcuts\nmore\n")
        note.editor?.textView.setSelectedRange(NSRange(location: 5, length: 9))
        read.selectionOnly = true
        let selected = try await read.perform()
        XCTAssertEqual(selected.value, "Shortcuts")

        XCTAssertEqual(NimopadShortcuts.appShortcuts.count, 3)
        let metadata = Bundle.main.url(forResource: "Metadata", withExtension: "appintents")
        XCTAssertNotNil(metadata, "the actions are listed for the Shortcuts app")
    }
}
