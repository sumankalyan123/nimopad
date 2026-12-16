import AppKit
import NimoCore
import SwiftUI

/// The app's entry point. `main()` starts AppKit, installs our menus and runs the event loop.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// NSApplication holds its delegate weakly, so we keep a strong reference here.
    private static var instance: AppDelegate?
    private var aboutWindow: NSWindow?
    /// True while the previous session is being brought back at launch.
    private var restoringSession = false

    /// The app is running as the host of the unit tests (they must not touch your real tabs).
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Debug aid: `-NimoScratchSession YES` runs with a throwaway session (and doesn't save
    /// toolbar changes), so a second copy can be checked while your own copy keeps your tabs.
    static var usesScratchSession: Bool {
        #if DEBUG
        return isRunningTests || UserDefaults.standard.bool(forKey: "NimoScratchSession")
        #else
        return isRunningTests
        #endif
    }

    static func main() {
        EditorSettings.registerDefaults()
        let app = NSApplication.shared
        _ = NimoDocumentController()   // the first one created becomes the shared controller
        if usesScratchSession {
            SessionManager.shared = SessionManager(store: SessionStore(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("test-host-session-\(UUID().uuidString)")))
            SessionManager.shared.isEnabled = false
            HistoryManager.shared = HistoryManager(store: HistoryStore(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("test-host-history-\(UUID().uuidString)")))
            HistoryManager.shared.isEnabled = false
            // Tests that need the log viewer for small .log files turn it on themselves.
            if isRunningTests { EditorSettings.opensLogsInViewerOverride = false }
        }
        let delegate = AppDelegate()
        instance = delegate
        app.delegate = delegate
        app.mainMenu = MainMenu.build()
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = EditorSettings.themeChoice.appearance
        restoringSession = SessionManager.shared.isEnabled && SessionManager.shared.hasSavedTabs
    }

    // No automatic "Untitled": with no tabs, the welcome screen shows instead.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // Undo Replace is only offered until Nimopad quits: its copies can go.
        if !Self.isRunningTests { FindInFilesPanel.removeLeftoverUndoFolders() }
        CommandLineBridge.shared.finishAll()     // any `nimo --wait` returns
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Private tabs aren't kept: say so before their unsaved text is lost.
        let privateEdited = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
            .filter { $0.isPrivate && $0.isDocumentEdited }
        if !privateEdited.isEmpty, !Self.isRunningTests {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = privateEdited.count == 1
                ? String(localized: "Quit and lose the unsaved text of a private tab?")
                : String(localized: "Quit and lose the unsaved text of \(privateEdited.count) private tabs?")
            alert.informativeText = String(localized: "Nimopad never writes private tabs to disk, so their text isn't kept when it quits. Save it first (⌘S) if you need it.")
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        // Keep every tab, saved or not…
        if SessionManager.shared.prepareForTermination() {
            WorkspaceWindowController.isTerminating = true
            return .terminateNow
        }
        // …unless that can't be written right now: then ask about unsaved changes, like any Mac app.
        guard NSDocumentController.shared.documents.contains(where: \.isDocumentEdited) else {
            WorkspaceWindowController.isTerminating = true
            return .terminateNow
        }
        (NSDocumentController.shared as? NimoDocumentController)?.sessionAlreadyFailed = true
        NSDocumentController.shared.reviewUnsavedDocuments(
            withAlertTitle: "Quit", cancellable: true, delegate: self,
            didReviewAllSelector: #selector(documentController(_:didReviewAll:contextInfo:)), contextInfo: nil)
        return .terminateLater
    }

    @objc private func documentController(_ controller: NSDocumentController, didReviewAll: Bool,
                                          contextInfo: UnsafeMutableRawPointer?) {
        if didReviewAll { WorkspaceWindowController.isTerminating = true }
        NSApp.reply(toApplicationShouldTerminate: didReviewAll)
    }

    /// Back in Nimopad: pick up files other apps changed meanwhile.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard !restoringSession, !Self.isRunningTests else { return }
        DiskChanges.check()
    }

    /// Files and folders from Finder, the Dock, or `open` on the command line.
    func application(_ application: NSApplication, open urls: [URL]) {
        // nimopad:// links come from the `nimo` command; everything else is files and folders.
        let files = urls.filter { !CommandLineBridge.shared.handle($0) }
        if !files.isEmpty { WorkspaceWindowController.shared.open(files) }
    }

    /// Help ▸ Install Command Line Tool…
    @objc func installCommandLineTool(_ sender: Any?) {
        CommandLineBridge.showInstallInstructions()
    }

    /// Clicking the Dock icon brings the workspace back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WorkspaceWindowController.shared.showWelcome() }
        return true
    }

    /// Help ▸ What's New in Nimopad
    /// ⌘W when another window is in front (Settings, About, What's New, Compare…): the
    /// workspace isn't in the responder chain then, so the Close Tab item lands here and
    /// closes that window instead.
    @objc func closeTab(_ sender: Any?) {
        close(NSApp.keyWindow, sender: sender)
    }

    func close(_ window: NSWindow?, sender: Any?) {
        guard let window, window.styleMask.contains(.closable) else { NSSound.beep(); return }
        window.performClose(sender)
    }

    // Workspace commands that make sense from any window (also with Settings or Compare in
    // front, or no window at all): they land here then and go to the workspace window.
    @objc func openFolderPanel(_ sender: Any?) { frontWorkspace().openFolderPanel(sender) }
    @objc func showFindInFiles(_ sender: Any?) { frontWorkspace().showFindInFiles(sender) }
    @objc func showCommandPalette(_ sender: Any?) { frontWorkspace().showCommandPalette(sender) }
    @objc func saveAllDocuments(_ sender: Any?) { WorkspaceWindowController.shared.saveAllDocuments(sender) }
    /// File ▸ New Window with no Nimopad window in front: a new window (or, if the only one
    /// is hidden, that one comes back with a new tab).
    @objc func newWindow(_ sender: Any?) {
        let workspace = WorkspaceWindowController.shared
        if workspace.window?.isVisible == true {
            workspace.newWindow(sender)
        } else {
            workspace.showWindow(nil)
            WorkspaceWindowController.opening(into: workspace) { NSDocumentController.shared.newDocument(nil) }
        }
    }

    private func frontWorkspace() -> WorkspaceWindowController {
        let workspace = WorkspaceWindowController.shared
        workspace.showWindow(nil)
        workspace.window?.makeKeyAndOrderFront(nil)
        return workspace
    }

    /// Window ▸ Nimopad (⌘0): the workspace window, with all its tabs.
    @objc func showWorkspace(_ sender: Any?) { _ = frontWorkspace() }

    /// Help ▸ Acknowledgements: the licences of third-party software in Nimopad (Sparkle),
    /// shown read-only in a preview tab.
    @objc func showAcknowledgements(_ sender: Any?) {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") else { NSSound.beep(); return }
        _ = frontWorkspace().openFile(url, preview: true)
    }

    @objc func showWhatsNew(_ sender: Any?) { WhatsNewWindowController.shared.showAll() }

    /// Help ▸ System Requirements: what Nimopad needs, and what this Mac is.
    @objc func showSystemRequirements(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "System Requirements")
        alert.informativeText = """
            \(AppInfo.requirements)

            This Mac: \(AppInfo.thisMac), \(AppInfo.thisMacOS).
            Nimopad \(AppInfo.version) (\(AppInfo.build)).
            """
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    /// Help ▸ Nimopad Website (downloads and release notes).
    @objc func openWebsite(_ sender: Any?) {
        guard let page = Bundle.main.infoDictionary?["NimoReleasesPage"] as? String, let url = URL(string: page) else { return }
        NSWorkspace.shared.open(url)
    }

    /// App ▸ Settings… (⌘,)
    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Updates (website version): schedules the automatic checks you allowed.
        Updates.shared.start()
        // Quick capture: Services menu entries, and ⌃⌥N / ⌃⌥⇧N from any app.
        NSApp.servicesProvider = QuickCapture.shared
        if !Self.isRunningTests {
            NSUpdateDynamicServices()
            if QuickCapture.isOn { QuickCapture.shared.registerHotKeys() }
        }
        // Undo Replace copies from a previous run that didn't quit normally.
        if !Self.isRunningTests { DispatchQueue.global(qos: .utility).async { FindInFilesPanel.removeLeftoverUndoFolders() } }
        // Test aid (Debug, update-test and launch-check copies only): `-NimoQuitAfter 3` quits
        // through the normal ⌘Q path after 3 s — which is when Sparkle installs an update.
        let quitAfter = AppInfo.allowsTestOptions ? UserDefaults.standard.double(forKey: "NimoQuitAfter") : 0
        if quitAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) { NSApp.terminate(nil) }
        }
        if !Self.usesScratchSession {
            // After an update, show what changed (once).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { WhatsNewWindowController.showIfUpdated() }
        }
        if restoringSession {
            Task { @MainActor in
                let report = await SessionManager.shared.restoreSession()
                restoringSession = false
                if report.restoredCount == 0 && NSDocumentController.shared.documents.isEmpty {
                    WorkspaceWindowController.shared.showWelcome()
                }
                SessionManager.showReport(report)
                // Files changed while Nimopad was closed (tabs with unsaved edits are asked about).
                DiskChanges.check()
            }
        } else if !Self.isRunningTests {
            DispatchQueue.main.async {
                if NSDocumentController.shared.documents.isEmpty { WorkspaceWindowController.shared.showWelcome() }
            }
        }
        #if DEBUG
        // Debug aid: `-NimoPreview YES` shows the Markdown preview of the front tab.
        if UserDefaults.standard.bool(forKey: "NimoPreview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let workspace = WorkspaceWindowController.shared
                if let markdown = workspace.tabs.first(where: { $0.language.family == .markdown }) {
                    workspace.activate(markdown)
                    markdown.editor?.setPreviewVisible(true)
                }
            }
        }
        // Debug aid: `-NimoPalette json` opens the command palette filtered by the text.
        if let query = UserDefaults.standard.string(forKey: "NimoPalette") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                CommandPalette.shared.show(over: WorkspaceWindowController.shared.window)
                CommandPalette.shared.searchField.stringValue = query
                CommandPalette.shared.filter(query)
            }
        }
        // Debug aid: `-NimoType "text"` types into the front tab after launch (for end-to-end checks).
        if let text = UserDefaults.standard.string(forKey: "NimoType") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let controller = WorkspaceWindowController.shared.activeDocument?.editor
                controller?.textView.insertText(text.replacingOccurrences(of: "\\n", with: "\n"),
                                                replacementRange: controller?.textView.selectedRange() ?? NSRange(location: 0, length: 0))
                // Close the undo group like the end of a real keystroke (marks the tab edited).
                if let undo = WorkspaceWindowController.shared.activeDocument?.undoManager, undo.groupingLevel > 0 { undo.endUndoGrouping() }
            }
        }
        // Debug aid: `-NimoWindowWidth 700` resizes the window (e.g. to check toolbar wrapping).
        let width = UserDefaults.standard.double(forKey: "NimoWindowWidth")
        if width > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let window = WorkspaceWindowController.shared.window else { return }
                var frame = window.frame
                frame.size.width = width
                window.setFrame(frame, display: true)
            }
        }
        // Debug aids for checking the Phase 2 features on screen:
        // -NimoFilter q (sidebar filter), -NimoFindInFiles q, -NimoCompare YES, -NimoCursors YES.
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let workspace = WorkspaceWindowController.shared
            if let query = defaults.string(forKey: "NimoFilter") { workspace.sidebar.applyFilter(query) }
            if let query = defaults.string(forKey: "NimoFindInFiles") {
                workspace.showFindInFiles(nil)
                workspace.content.findPanel.findField.stringValue = query
                workspace.content.findPanel.startSearch()
            }
            if defaults.bool(forKey: "NimoCursors"), let text = workspace.activeDocument?.editor?.textView {
                text.setSelectedRange(NSRange(location: 0, length: 0))
                text.selectNextOccurrence(nil)
                text.selectAllOccurrences(nil)
            }
            // -NimoRename README.md: start renaming that file in the sidebar.
            if let name = defaults.string(forKey: "NimoRename"), let root = workspace.folders.first?.root,
               let node = root.child(named: name) {
                workspace.sidebar.beginRename(node)
            }
            if defaults.bool(forKey: "NimoCompare") {
                CompareWindowController.shared.compareActiveTab()
            }
        }
        // Debug aid: launch with `-NimoDumpViews YES` to write the on-screen window's view
        // tree to the app's temp folder (used to diagnose drawing problems).
        if UserDefaults.standard.bool(forKey: "NimoDumpViews") {
            let delay = UserDefaults.standard.double(forKey: "NimoDumpAfter")
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 2)) { Self.dumpViews() }
        }
        #endif
    }

    #if DEBUG
    private static func render(_ layer: CALayer, scale: CGFloat, to name: String) {
        let size = layer.bounds.size
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        guard let image = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent(name))
    }

    private static func dumpViews() {
        var out = ""
        func dump(_ view: NSView, _ depth: Int) {
            let layer = view.layer.map { "layer(frame=\($0.frame) contents=\($0.contents != nil) sublayers=\($0.sublayers?.count ?? 0) super=\($0.superlayer === view.superview?.layer) hidden=\($0.isHidden) opacity=\($0.opacity))" } ?? "no-layer"
            out += String(repeating: "  ", count: depth) +
                "\(type(of: view)) frame=\(view.frame) hidden=\(view.isHidden) alpha=\(view.alphaValue) wantsLayer=\(view.wantsLayer) appearance=\(view.effectiveAppearance.name.rawValue) vibrancy=\(view.allowsVibrancy)/\(view.effectiveAppearance.allowsVibrancy) \(layer)\n"
            for sub in view.layer?.sublayers ?? [] where !view.subviews.contains(where: { $0.layer === sub }) {
                let bg = sub.backgroundColor.map { "\($0.components ?? [])" } ?? "nil"
                out += String(repeating: "  ", count: depth + 1) +
                    "  ·sublayer \(type(of: sub)) name=\(sub.name ?? "-") frame=\(sub.frame) contents=\(sub.contents != nil) bg=\(bg) opaque=\(sub.isOpaque) opacity=\(sub.opacity) hidden=\(sub.isHidden) z=\(sub.zPosition) delegate=\(sub.delegate.map { String(describing: type(of: $0)) } ?? "nil")\n"
            }
            view.subviews.forEach { dump($0, depth + 1) }
        }
        for case let document as TextDocument in NSDocumentController.shared.documents {
            let text = document.textStorage.string.replacingOccurrences(of: "\n", with: "⏎")
            out += "DOCUMENT title=\(document.displayName ?? "?") edited=\(document.isDocumentEdited) file=\(document.fileURL?.lastPathComponent ?? "-") selection=\(document.editorSelection.location) text=\(text.prefix(80))\n"
        }
        for window in NSApp.windows where window.isVisible || window.isSheet {
            out += "WINDOW \(type(of: window)) title=\(window.title) sheet=\(window.attachedSheet.map { String(describing: type(of: $0)) } ?? "-") modal=\(NSApp.modalWindow === window) frame=\(window.frame)\n"
            if let root = window.contentView?.superview { dump(root, 0) }
        }
        // Do clicks on a tab reach it, now that the tab bar sits under the (transparent) title bar?
        if let window = WorkspaceWindowController.shared.window, let frameView = window.contentView?.superview {
            for tab in WorkspaceWindowController.shared.content.tabBar.tabViews.prefix(2) {
                let point = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
                let hit = frameView.hitTest(point)
                var view = hit
                while let current = view, !(current is TabItemView) { view = current.superview }
                out += "HITTEST tab '\(tab.title)' -> \(hit.map { String(describing: type(of: $0)) } ?? "nil") reachesTab=\(view != nil)\n"
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-viewtree.txt")
        try? out.write(to: url, atomically: true, encoding: .utf8)

        // The sidebar list drawn on its own (window-server vibrancy isn't captured below).
        let outline = WorkspaceWindowController.shared.sidebar.outlineView
        if let rep = outline.bitmapImageRepForCachingDisplay(in: outline.visibleRect) {
            outline.cacheDisplay(in: outline.visibleRect, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("nimo-sidebar.png"))
        }

        // The Compare window, if open.
        if CompareWindowController.shared.window?.isVisible == true,
           let layer = CompareWindowController.shared.window?.contentView?.superview?.layer {
            render(layer, scale: CompareWindowController.shared.window?.backingScaleFactor ?? 2, to: "nimo-compare.png")
        }

        // The command palette, if open.
        if CommandPalette.shared.panel.isVisible, let layer = CommandPalette.shared.panel.contentView?.superview?.layer {
            render(layer, scale: CommandPalette.shared.panel.backingScaleFactor, to: "nimo-palette.png")
        }

        // Render the window's composited layer tree (what the window server shows) to a PNG.
        if let window = WorkspaceWindowController.shared.window,
           let layer = window.contentView?.superview?.layer {
            let scale = window.backingScaleFactor
            let size = layer.bounds.size
            if let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                       bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.scaleBy(x: scale, y: scale)
                layer.render(in: context)
                // The sidebar sits in a window-server blended layer that render(in:) skips:
                // draw it on top from its own view.
                let sidebar = WorkspaceWindowController.shared.sidebar.view
                if sidebar.window != nil, !sidebar.isHiddenOrHasHiddenAncestor,
                   let rep = sidebar.bitmapImageRepForCachingDisplay(in: sidebar.bounds) {
                    sidebar.cacheDisplay(in: sidebar.bounds, to: rep)
                    if let cgImage = rep.cgImage {
                        let frame = sidebar.convert(sidebar.bounds, to: nil)
                        context.draw(cgImage, in: frame)
                    }
                }
                if let image = context.makeImage() {
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("nimo-window.png"))
                }
            }
        }
    }
    #endif

    @objc private func aboutWindowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: notification.object)
        DispatchQueue.main.async { self.aboutWindow = nil }
    }

    /// The About window, while it's open (for tests).
    var aboutWindowIfOpen: NSWindow? { aboutWindow }

    /// "About Nimopad" menu item. The window content is SwiftUI (see AboutView.swift).
    @objc func showAbout(_ sender: Any?) {
        if aboutWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            window.title = String(localized: "About Nimopad")
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            aboutWindow = window
            // Let it go when closed: its blinking cursor would otherwise keep waking the
            // app twice a second for as long as Nimopad runs.
            NotificationCenter.default.addObserver(self, selector: #selector(aboutWindowWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
        }
        aboutWindow?.makeKeyAndOrderFront(sender)
    }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(closeTab(_:)) {
            // Only reached when the workspace isn't the key window.
            item.title = String(localized: "Close Window")
            return NSApp.keyWindow?.styleMask.contains(.closable) == true
        }
        if item.action == #selector(saveAllDocuments(_:)) {
            return WorkspaceWindowController.sharedIfCreated?.hasUnsavedFiles ?? false
        }
        return true
    }
}
