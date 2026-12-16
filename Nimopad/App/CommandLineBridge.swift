import AppKit

/// What the `nimo` command asks for, through nimopad:// links (files themselves arrive the
/// normal way, as "open document" events, which also give the sandbox access to them):
///
///     nimopad://goto?path=/a/b.swift&line=12&column=5   move to a line once the file is open
///     nimopad://wait?path=/a/b.txt&token=…               tell `nimo --wait` when its tab closes
///     nimopad://note?pasteboard=app.nimopad.cli.…        a new note with piped text
///     nimopad://show                                      bring Nimopad forward
///
/// Links only act on tabs that are open; a web page can't open files through them.
@MainActor
final class CommandLineBridge {
    static let shared = CommandLineBridge()

    private var pendingGoto: [String: (line: Int, column: Int?)] = [:]
    private var waiting: [String: [String]] = [:]

    static func key(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// Handles a nimopad:// link. Returns false for anything else.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "nimopad", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        func value(_ name: String) -> String? { components.queryItems?.first { $0.name == name }?.value }
        let workspace = WorkspaceWindowController.shared
        switch components.host {
        case "show":
            NSApp.activate()
            workspace.showWindow(nil)
        case "note":
            guard let name = value("pasteboard"), name.hasPrefix("app.nimopad.cli."),
                  let text = NSPasteboard(name: NSPasteboard.Name(name)).string(forType: .string) else { return true }
            QuickCapture.shared.newNote(with: text)
        case "goto":
            guard let path = value("path"), let line = value("line").flatMap(Int.init) else { return true }
            let target = (line, value("column").flatMap(Int.init))
            if let document = openDocument(path) { go(document, to: target) } else { pendingGoto[Self.key(path)] = target }
        case "wait":
            guard let path = value("path"), let token = value("token"), token.count <= 80 else { return true }
            waiting[Self.key(path), default: []].append(token)
            if openDocument(path) == nil, !FileManager.default.fileExists(atPath: path) { finish(Self.key(path)) }
        default:
            break
        }
        return true
    }

    private func openDocument(_ path: String) -> TextDocument? {
        let key = Self.key(path)
        return WorkspaceWindowController.allTabs.first { $0.fileURL.map(Self.key) == key }
    }

    private func go(_ document: TextDocument, to target: (line: Int, column: Int?)) {
        (document.workspace ?? WorkspaceWindowController.shared).show(document)
        if let viewer = document.largeViewer {
            viewer.goTo(line: target.line - 1)
        } else {
            document.editor?.jump(toLine: target.line, column: target.column)
        }
    }

    // MARK: Tabs

    /// A tab opened: a line asked for before it was open.
    func documentOpened(_ document: TextDocument) {
        guard let url = document.fileURL, let target = pendingGoto.removeValue(forKey: Self.key(url)) else { return }
        DispatchQueue.main.async { [weak document] in
            MainActor.assumeIsolated { if let document { self.go(document, to: target) } }
        }
    }

    /// A tab closed: `nimo --wait` for it can return.
    func documentClosed(_ document: TextDocument) {
        guard let url = document.fileURL else { return }
        finish(Self.key(url))
    }

    /// Nimopad quits: every waiting `nimo` returns.
    func finishAll() {
        for key in Array(waiting.keys) { finish(key) }
    }

    private func finish(_ key: String) {
        for token in waiting.removeValue(forKey: key) ?? [] {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("app.nimopad.closed.\(token)"), object: nil, userInfo: nil, deliverImmediately: true)
        }
    }

    /// Tokens waiting for a path (tests).
    func waitingTokens(for path: String) -> [String] { waiting[Self.key(path)] ?? [] }

    // MARK: Installing

    /// Where `nimo` is inside this app.
    static var toolPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/nimo").path }

    /// The Terminal command that puts `nimo` on the PATH.
    static var installCommand: String { "sudo ln -sf \"\(toolPath)\" /usr/local/bin/nimo" }

    /// Help ▸ Install Command Line Tool…: the command to paste into Terminal (a sandboxed app
    /// can't write to /usr/local/bin itself).
    static func showInstallInstructions() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Install the nimo command")
        alert.informativeText = String(localized: "Paste this into Terminal (it asks for your Mac password):\n\n\(installCommand)\n\nThen: nimo file.txt, nimo file.swift:42, command | nimo, and git config --global core.editor \"nimo --wait\".")
        alert.addButton(withTitle: String(localized: "Copy Command"))
        alert.addButton(withTitle: String(localized: "Close"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(installCommand, forType: .string)
        }
    }
}
