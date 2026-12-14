import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.9: Nimopad stays quick with hundreds of tabs. Each test measures one operation with
/// 300 tabs open and checks it against a budget (generous, so a busy CI machine passes;
/// the numbers measured on a developer Mac are printed for comparison).
@MainActor
final class ManyTabsTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }
    private let count = 300

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        workspace.showWindow(nil)
        let body = (0..<60).map { "let value\($0) = compute(\($0)) // some code on this line" }.joined(separator: "\n")
        for n in 0..<count { try body.write(to: url(n), atomically: true, encoding: .utf8) }
    }

    override func tearDown() async throws {
        workspace.performTabUpdates {
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ n: Int) -> URL { folder.appendingPathComponent("file\(n).swift") }

    /// Time limits are for a Mac; a shared CI machine (NIMO_CI) gets four times as long.
    private func budget(_ seconds: Double) -> Double {
        ProcessInfo.processInfo.environment["NIMO_CI"] == nil ? seconds : seconds * 4
    }

    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let start = Date()
        try body()
        return Date().timeIntervalSince(start)
    }

    private func seconds(_ body: () async throws -> Void) async rethrows -> Double {
        let start = Date()
        try await body()
        return Date().timeIntervalSince(start)
    }

    private func openAll() {
        workspace.open((0..<count).map(url))
    }

    func testOpeningHundredsOfFilesAtOnce() {
        let time = seconds { openAll() }
        print("⏱ open \(count) files: \(String(format: "%.3f", time)) s")
        XCTAssertEqual(workspace.tabs.count, count)
        XCTAssertLessThan(time, budget(2.0), "41 s before 0.1.9")
    }

    func testRestoringHundredsOfTabs() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        let sessionFolder = folder.appendingPathComponent("session")
        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        openAll()
        workspace.tabs[10].textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "edited ")
        workspace.tabs[10].updateChangeCount(.changeDone)
        XCTAssertTrue(SessionManager.shared.prepareForTermination())
        workspace.performTabUpdates {
            for case let open as TextDocument in NSDocumentController.shared.documents { open.close() }
        }

        SessionManager.shared = SessionManager(store: SessionStore(directory: sessionFolder))
        SessionManager.shared.onWriteFailure = { _ in }
        let time = try await seconds { _ = await SessionManager.shared.restoreSession() }
        print("⏱ restore \(count) tabs: \(String(format: "%.3f", time)) s")
        XCTAssertEqual(workspace.tabs.count, count)
        XCTAssertTrue(workspace.tabs[10].textStorage.string.hasPrefix("edited "))
        XCTAssertLessThan(time, budget(2.5))
    }

    func testSwitchingAndTypingWithHundredsOfTabs() throws {
        openAll()
        var switching = 0.0, typing = 0.0
        for n in stride(from: 0, to: count, by: 15) {
            switching += seconds { workspace.activate(workspace.tabs[n]) }
            let textView = try XCTUnwrap(workspace.tabs[n].editor?.textView)
            typing += seconds { textView.insertText("x", replacementRange: textView.selectedRange()) }
        }
        let rounds = Double(count / 15)
        print("⏱ switch tab: \(String(format: "%.1f", switching / rounds * 1000)) ms, keystroke: \(String(format: "%.1f", typing / rounds * 1000)) ms")
        XCTAssertLessThan(switching / rounds, budget(0.05), "100 ms before 0.1.9")
        XCTAssertLessThan(typing / rounds, budget(0.05))
    }

    func testChangingASettingWithHundredsOfTabs() {
        openAll()
        for n in stride(from: 0, to: count, by: 10) { workspace.activate(workspace.tabs[n]) }   // many editors loaded
        let original = EditorSettings.fontSize
        defer { EditorSettings.fontSize = original }
        let time = seconds { EditorSettings.fontSize = original + 1 }
        print("⏱ change font size: \(String(format: "%.1f", time * 1000)) ms")
        XCTAssertLessThan(time, budget(0.05), "84 ms before 0.1.9")
    }

    func testMovingTheCursorDoesntRewriteTheWholeSession() async throws {
        let previous = SessionManager.shared
        defer { SessionManager.shared = previous }
        SessionManager.shared = SessionManager(store: SessionStore(directory: folder.appendingPathComponent("s3")))
        openAll()
        try await Task.sleep(for: .milliseconds(600))   // let the opening settle (and its save)
        _ = SessionManager.shared.writeNow(synchronously: true)
        let writes = SessionManager.shared.stateWrites
        let textView = try XCTUnwrap(workspace.activeDocument?.editor?.textView)
        for n in 0..<5 {
            textView.setSelectedRange(NSRange(location: n, length: 0))
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertEqual(SessionManager.shared.stateWrites, writes, "cursor moves are saved later, together")
        XCTAssertTrue(SessionManager.shared.hasPendingSelectionSave)
    }
}
