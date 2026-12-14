import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// 0.1.9: every control VoiceOver can reach has a name. Walks the real views (workspace
/// with tabs, sidebar, toolbar, find bar, status bar, Find in Files, Compare, the command
/// palette and the large-file viewer) the way VoiceOver sees them, and lists anything a
/// VoiceOver user would hear only as "button" or "text field".
@MainActor
final class AccessibilityTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("a11y-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "# Notes\n\nSome *markdown*.\n".write(to: folder.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try "let x = 1\n".write(to: folder.appendingPathComponent("src/main.swift"), atomically: true, encoding: .utf8)
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        EditorSettings.largeFileThresholdOverride = nil
        CompareWindowController.shared.close()
        workspace.hideFindInFiles()
        for case let document as TextDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        for folder in workspace.folders { workspace.closeFolder(folder) }
        try? FileManager.default.removeItem(at: folder)
    }

    /// How many controls the last checks looked at (so a check that finds nothing has to
    /// have actually looked).
    private var checked = 0

    /// Controls under `root` that VoiceOver would announce without a name.
    private func unnamedControls(in root: NSView) -> [String] {
        var problems: [String] = []
        // What VoiceOver treats as a control (by its role), whatever class draws it: Nimopad's
        // toolbar, tab and sidebar buttons are custom views.
        let controlRoles: Set<NSAccessibility.Role> = [.button, .checkBox, .radioButton, .popUpButton, .menuButton,
                                                        .textField, .comboBox, .slider, .incrementor, .scrollBar]
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            // AppKit's own scroll bars are announced by direction ("vertical scroll bar").
            let isStandardScroller = view is NSScroller && view.superview is NSScrollView
            // Standard controls answer through their cell; custom views must be elements themselves.
            let cell = (view as? NSControl)?.cell
            let viewRole = view.accessibilityRole()
            let role = viewRole == nil || viewRole == .unknown ? cell?.accessibilityRole() : viewRole
            let isElement = view.isAccessibilityElement() || cell?.isAccessibilityElement() == true
            if let role, controlRoles.contains(role), isElement, !isStandardScroller {
                let label = view.accessibilityLabel() ?? cell?.accessibilityLabel() ?? ""
                let title = (view as? NSButton)?.title ?? view.accessibilityTitle() ?? ""
                let value = (view as? NSTextField).map { $0.isEditable ? "" : $0.stringValue } ?? ""
                let placeholder = (view as? NSTextField)?.placeholderString ?? ""
                let help = view.toolTip ?? view.accessibilityHelp() ?? ""
                checked += 1
                let named = [label, title, value, placeholder, help].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if !named {
                    problems.append("\(type(of: view)) in \(type(of: view.superview ?? view)) (\(role.rawValue))")
                }
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return problems
    }

    private func roots() -> [NSView] {
        [workspace.window?.contentView, workspace.window?.contentView?.superview].compactMap { $0 }
    }

    func testTheWorkspaceHasNoUnnamedControls() throws {
        workspace.openFolder(folder)
        let document = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("notes.md")))
        _ = workspace.openFile(folder.appendingPathComponent("src/main.swift"))
        workspace.activate(document)
        document.editor?.performFind(.showReplaceInterface)
        document.editor?.setPreviewVisible(true)
        workspace.window?.contentView?.layoutSubtreeIfNeeded()
        let problems = roots().flatMap(unnamedControls)
        XCTAssertEqual(problems, [], "controls without a name:\n" + problems.joined(separator: "\n"))
        XCTAssertGreaterThan(checked, 25, "the toolbar, tabs, sidebar, find bar and status bar were looked at")
    }

    func testFindInFilesAndThePaletteHaveNoUnnamedControls() async throws {
        workspace.openFolder(folder)
        _ = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("notes.md")))
        workspace.showFindInFiles(nil)
        let panel = workspace.content.findPanel
        panel.findField.stringValue = "let"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.startSearch { done.resume() } }
        let problems = unnamedControls(in: panel)
        XCTAssertEqual(problems, [], "Find in Files:\n" + problems.joined(separator: "\n"))

        workspace.showCommandPalette(nil)
        defer { CommandPalette.shared.close() }
        let paletteView = try XCTUnwrap(CommandPalette.shared.panel.contentView)
        let paletteProblems = unnamedControls(in: paletteView)
        XCTAssertEqual(paletteProblems, [], "Command palette:\n" + paletteProblems.joined(separator: "\n"))
    }

    func testCompareAndTheLargeFileViewerHaveNoUnnamedControls() throws {
        let a = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("notes.md")))
        let b = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("src/main.swift")))
        CompareWindowController.shared.compare(.tab(a.sessionID), with: .tab(b.sessionID))
        let compareView = try XCTUnwrap(CompareWindowController.shared.window?.contentView)
        let problems = unnamedControls(in: compareView)
        XCTAssertEqual(problems, [], "Compare:\n" + problems.joined(separator: "\n"))

        EditorSettings.largeFileThresholdOverride = 1_000
        try String(repeating: "a log line\n", count: 200).write(to: folder.appendingPathComponent("big.log"), atomically: true, encoding: .utf8)
        let big = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("big.log")))
        let viewer = try XCTUnwrap(big.largeViewer)
        let viewerProblems = unnamedControls(in: viewer)
        XCTAssertEqual(viewerProblems, [], "Large-file viewer:\n" + viewerProblems.joined(separator: "\n"))
    }

    private func newOtherTab() -> TextDocument {
        let document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return document
    }

    func testCustomViewsHaveRolesAndLabels() throws {
        let document = try XCTUnwrap(workspace.openFile(folder.appendingPathComponent("notes.md")))
        let tab = try XCTUnwrap(workspace.content.tabBar.tabViews.first { $0.document === document })
        XCTAssertEqual(tab.accessibilityRole(), .radioButton)
        XCTAssertTrue(tab.isAccessibilityElement(), "VoiceOver can reach each tab")
        XCTAssertTrue(workspace.content.tabBar.isAccessibilityElement())
        let other = newOtherTab()
        XCTAssertTrue(workspace.activeDocument === other)
        XCTAssertTrue(tab.accessibilityPerformPress(), "pressing a tab with VoiceOver switches to it")
        XCTAssertTrue(workspace.activeDocument === document)
        XCTAssertEqual(tab.accessibilityCustomActions()?.map(\.name), ["Close Tab"])
        XCTAssertEqual(tab.accessibilityLabel(), "notes.md")
        XCTAssertNotNil(document.editor?.textView.accessibilityRole())
        let bar = try XCTUnwrap(document.editor?.findBar)
        XCTAssertEqual(bar.accessibilityLabel(), "Find and Replace")
    }
}
