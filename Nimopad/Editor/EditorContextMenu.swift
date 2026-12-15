import AppKit
import NimoCore

/// The editor's right-click menu: AppKit's text menu (Look Up, Cut/Copy/Paste, Services…)
/// with Nimopad's commands added — open the link or file clicked, find the selection, the
/// text tools, preview, and the file's own path.
extension EditorViewController {
    /// Items for a right-click at `index` (a UTF-16 offset): `top` first, `bottom` after Paste.
    func contextMenuItems(at index: Int) -> (top: [NSMenuItem], bottom: [NSMenuItem]) {
        var top: [NSMenuItem] = []
        switch ClickTarget.at(index, in: textView.string as NSString) {
        case .link(let url)?:
            top.append(ClosureMenuItem(title: String(localized: "Open Link")) { NSWorkspace.shared.open(url) })
            top.append(ClosureMenuItem(title: String(localized: "Copy Link")) { Self.copyToPasteboard(url.absoluteString) })
        case .path(let path, let line)?:
            if let url = resolve(path) {
                let title = line.map { String(localized: "Open “\(url.lastPathComponent)” at Line \($0)") }
                    ?? String(localized: "Open “\(url.lastPathComponent)”")
                top.append(ClosureMenuItem(title: title) {
                    let workspace = WorkspaceWindowController.shared
                    guard let document = workspace.openFile(url, preview: false) else { return }
                    if let line { document.editor?.jump(toLine: line, column: nil) }
                })
            }
        case nil:
            break
        }

        var bottom: [NSMenuItem] = [.separator()]
        bottom.append(item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), target: textView))
        bottom.append(.separator())

        // Find what's selected (a word or a short phrase on one line).
        let selected = (textView.string as NSString).substring(with: textView.selectedRange())
        if !selected.isEmpty, selected.count <= 200, !selected.contains(where: \.isNewline) {
            let shown = Self.quoted(selected)
            bottom.append(ClosureMenuItem(title: String(localized: "Find \(shown)")) { [weak self] in self?.performFind(.showFindInterface) })
            bottom.append(ClosureMenuItem(title: String(localized: "Find \(shown) in Files")) {
                WorkspaceWindowController.shared.showFindInFiles(nil)
            })
            bottom.append(item(String(localized: "Select All \(shown)"), #selector(EditorTextView.selectAllOccurrences(_:)), target: textView))
        } else {
            bottom.append(ClosureMenuItem(title: String(localized: "Find…")) { [weak self] in self?.performFind(.showFindInterface) })
            bottom.append(ClosureMenuItem(title: String(localized: "Find in Files…")) { WorkspaceWindowController.shared.showFindInFiles(nil) })
        }
        bottom.append(.separator())

        bottom.append(textToolsItem(changesSelection: textView.selectedRange().length > 0))
        bottom.append(item(String(localized: "Indent"), #selector(EditorTextView.shiftRight(_:)), target: textView))
        bottom.append(item(String(localized: "Outdent"), #selector(EditorTextView.shiftLeft(_:)), target: textView))
        bottom.append(item(String(localized: "Go to Line…"), #selector(goToLine(_:)), target: self))

        if let kind = previewKind {
            bottom.append(.separator())
            let name = Self.previewName(kind)
            let title = isShowingPreview ? String(localized: "Hide \(name)") : String(localized: "Show \(name)")
            bottom.append(item(title, #selector(toggleMarkdownPreview(_:)), target: self))
        }

        if let url = textDocument?.fileURL {
            bottom.append(.separator())
            bottom.append(ClosureMenuItem(title: String(localized: "Copy File Path")) { Self.copyToPasteboard(url.path) })
            bottom.append(ClosureMenuItem(title: String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            let workspace = WorkspaceWindowController.shared
            if workspace.folders.contains(where: { url.standardizedFileURL.path.hasPrefix($0.url.standardizedFileURL.path + "/") }) {
                bottom.append(ClosureMenuItem(title: String(localized: "Reveal in Sidebar")) { [weak self] in
                    guard let document = self?.textDocument else { return }
                    workspace.activate(document)
                    workspace.revealActiveInSidebar(nil)
                })
            }
        }
        bottom.append(.separator())
        return (top, bottom)
    }

    /// Text Tools ▸ JSON, Lines, Case, Encode… (the same tools as the Tools menu).
    private func textToolsItem(changesSelection: Bool) -> NSMenuItem {
        let menu = NSMenu()
        let note = NSMenuItem(title: changesSelection ? String(localized: "Changes the selected text") : String(localized: "Changes the whole file"),
                              action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        var groups: [String] = []
        for tool in TextTool.all where !groups.contains(tool.group) { groups.append(tool.group) }
        for group in groups {
            let submenu = NSMenu()
            for tool in TextTool.all where tool.group == group {
                let entry = item(tool.name, #selector(applyTextTool(_:)), target: self)
                entry.representedObject = tool.id
                submenu.addItem(entry)
            }
            let groupItem = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            groupItem.submenu = submenu
            menu.addItem(groupItem)
        }
        let tools = NSMenuItem(title: String(localized: "Text Tools"), action: nil, keyEquivalent: "")
        tools.submenu = menu
        return tools
    }

    private func item(_ title: String, _ action: Selector, target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        return item
    }

    /// A file path written in the text, if it names a file Nimopad can open: as written
    /// (absolute or ~), beside this file, or inside an open folder.
    func resolve(_ path: String) -> URL? {
        var candidates: [URL] = []
        if path.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: path))
        } else if path.hasPrefix("~/"), let home = getpwuid(getuid())?.pointee.pw_dir {
            // The real home folder (inside the sandbox, ~ would be the app's own container).
            candidates.append(URL(fileURLWithPath: String(cString: home)).appendingPathComponent(String(path.dropFirst(2))))
        } else {
            if let folder = textDocument?.fileURL?.deletingLastPathComponent() { candidates.append(folder.appendingPathComponent(path)) }
            for folder in WorkspaceWindowController.shared.folders { candidates.append(folder.url.appendingPathComponent(path)) }
        }
        return candidates.lazy.map(\.standardizedFileURL).first { url in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
        }
    }

    static func previewName(_ kind: PreviewKind) -> String {
        switch kind {
        case .markdown: String(localized: "Markdown Preview")
        case .table: String(localized: "Table Preview")
        case .tree: String(localized: "JSON Tree")
        case .picture: String(localized: "SVG Preview")
        }
    }

    /// The preview a file of this name gets (Markdown, CSV, JSON, SVG), judged by its name.
    static func previewKind(forFileNamed name: String) -> PreviewKind? {
        if name.lowercased().hasSuffix(".svg") { return .picture }
        return switch Language.detect(fileName: name, content: "").family {
        case .markdown: .markdown
        case .csv: .table
        case .json: .tree
        default: nil
        }
    }

    /// “text”, shortened when long.
    static func quoted(_ text: String) -> String {
        let trimmed = text.count > 28 ? String(text.prefix(26)) + "…" : text
        return "“\(trimmed)”"
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
