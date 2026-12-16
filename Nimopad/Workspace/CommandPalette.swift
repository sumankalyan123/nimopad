import AppKit
import NimoCore

/// A command the palette can run.
struct PaletteCommand {
    let title: String
    let group: String
    let run: @MainActor () -> Void
}

/// ⇧⌘P: a search box over every text tool and common command. Type a few letters
/// ("fjs" → Format JSON), move with ↑/↓, run with Return, close with Esc.
@MainActor
final class CommandPalette: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    static let shared = CommandPalette()

    private(set) var panel: NSPanel!
    let searchField = NSSearchField()
    let table = NSTableView()
    private var all: [PaletteCommand] = []
    private(set) var results: [PaletteCommand] = []

    private override init() {
        super.init()
        buildPanel()
    }

    private func buildPanel() {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                             styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.delegate = self
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        panel.contentView = background

        searchField.placeholderString = String(localized: "Type a command or text tool…")
        searchField.font = .systemFont(ofSize: 17)
        searchField.delegate = self
        searchField.focusRingType = .none
        searchField.setAccessibilityLabel(String(localized: "Search commands"))

        let column = NSTableColumn(identifier: .init("command"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 30
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(runSelected)
        table.setAccessibilityLabel(String(localized: "Commands"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let hint = NSTextField(labelWithString: String(localized: "↑↓ move   ↵ run   esc close   ·   tools work on the selection, or the whole file"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        for view in [searchField, scroll, hint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: background.topAnchor, constant: 14),
            searchField.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            hint.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -10),
        ])
    }

    // MARK: Showing

    func show(over window: NSWindow?) {
        all = Self.commands()
        searchField.stringValue = ""
        filter("")
        if let window {
            let frame = window.frame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 90))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    func close() { panel.orderOut(nil) }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Filtering

    func filter(_ query: String) {
        if query.isEmpty {
            results = all
        } else {
            results = all.compactMap { command -> (PaletteCommand, Int)? in
                guard let score = FuzzyMatch.score(query, command.title) ?? FuzzyMatch.score(query, command.group + " " + command.title)
                else { return nil }
                return (command, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        }
        table.reloadData()
        if !results.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
    }

    func controlTextDidChange(_ obj: Notification) { filter(searchField.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1); return true
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1); return true
        case #selector(NSResponder.insertNewline(_:)): runSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func moveSelection(by step: Int) {
        guard !results.isEmpty else { return }
        let row = min(max(0, table.selectedRow + step), results.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc func runSelected() {
        let row = table.selectedRow
        guard row >= 0, row < results.count else { return }
        let command = results[row]
        close()
        WorkspaceWindowController.shared.window?.makeKeyAndOrderFront(nil)
        command.run()
    }

    // MARK: Table

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRowView() }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let command = results[row]
        // Reused as the list scrolls and filters (every keystroke reloads it).
        let cell = tableView.makeView(withIdentifier: PaletteRow.identifier, owner: nil) as? PaletteRow ?? PaletteRow()
        cell.title.stringValue = command.title
        cell.group.stringValue = command.group
        cell.setAccessibilityLabel(String(localized: "\(command.title), \(command.group)"))
        return cell
    }

    // MARK: Commands

    static func commands() -> [PaletteCommand] {
        let workspace = WorkspaceWindowController.shared
        // A read-only large-file tab: nothing that edits it (text tools, line endings, language).
        let editable = workspace.activeDocument.map { $0.isTextTab } ?? false
        var list: [PaletteCommand] = editable ? TextTool.all.map { tool in
            PaletteCommand(title: tool.name, group: tool.group) { workspace.activeDocument?.editor?.apply(tool) }
        } : []
        func app(_ title: String, _ group: String = "Nimopad", _ run: @escaping @MainActor () -> Void) {
            list.append(PaletteCommand(title: title, group: group, run: run))
        }
        app("New Tab", "File") { NSDocumentController.shared.newDocument(nil) }
        app("New Window", "File") { workspace.newWindow(nil) }
        if workspace.tabs.count > 1 { app("Move Tab to New Window", "Window") { workspace.moveTabToNewWindow(nil) } }
        if WorkspaceWindowController.all.count > 1 { app("Merge All Windows", "Window") { workspace.mergeAllWindows(nil) } }
        app("Open…", "File") { NSDocumentController.shared.openDocument(nil) }
        app("Open Folder…", "File") { workspace.openFolderPanel(nil) }
        app("Save", "File") { workspace.activeDocument?.save(nil) }
        app("Save All", "File") { workspace.saveAllDocuments(nil) }
        app("Find in Files…", "Edit") { workspace.showFindInFiles(nil) }
        if workspace.activeDocument != nil {
            app(workspace.isSplit ? "Close Split View" : "Split Editor", "View") { workspace.toggleSplitEditor(nil) }
        }
        if editable {
            app("Fold All", "Code Folding") { workspace.activeDocument?.editor?.foldAll(nil) }
            app("Unfold All", "Code Folding") { workspace.activeDocument?.editor?.unfoldAll(nil) }
        }
        if workspace.isSplit {
            app("Focus Other Side", "View") { workspace.focusOtherSide(nil) }
            app("Swap Sides", "View") { workspace.swapSides() }
        }
        if editable {   // (the menu disables these for large files too)
            app("Compare…", "Tools") { workspace.compareTabs(nil) }
            app("Compare with Clipboard", "Tools") { workspace.compareWithClipboard(nil) }
            app("Compare with Saved Version", "Tools") { workspace.compareWithSavedVersion(nil) }
            app("Version History…", "File") { workspace.showVersionHistory(nil) }
            app(workspace.activeDocument?.isPrivate == true ? "Stop Keeping Tab Private" : "Make Tab Private", "Tabs") {
                workspace.togglePrivateTab(nil)
            }
        }
        if editable {
            app(MacroRecorder.shared.isRecording ? "Stop Recording Macro" : "Start Recording Macro", "Macros") {
                workspace.activeDocument?.editor?.toggleMacroRecording(nil)
            }
            if !MacroRecorder.shared.current.isEmpty {
                app("Play Macro", "Macros") { workspace.activeDocument?.editor?.playMacro(nil) }
            }
            for macro in MacroRecorder.shared.saved {
                app("Play Macro: \(macro.name)", "Macros") {
                    if let editor = workspace.activeDocument?.editor { MacroRecorder.shared.play(macro, in: editor.textView) }
                }
                app("Delete Saved Macro: \(macro.name)", "Macros") { MacroRecorder.shared.deleteSaved(named: macro.name) }
            }
            app("Insert Number Sequence… (Multiple Cursors)", "Edit") { workspace.activeDocument?.editor?.insertNumberSequence(nil) }
        }
        app("Add Next Occurrence (Multiple Cursors)", "Edit") { workspace.activeDocument?.editor?.textView.selectNextOccurrence(nil) }
        app("Select All Occurrences", "Edit") { workspace.activeDocument?.editor?.textView.selectAllOccurrences(nil) }
        app("Go to Line…", "Edit") { workspace.activeDocument?.editor?.goToLine(nil) }
        app(workspace.activeDocument?.isPinned == true ? "Unpin Tab" : "Pin Tab", "Tabs") { workspace.togglePinTab(nil) }
        app("Close Other Tabs", "Tabs") { workspace.closeOtherTabs(nil) }
        app("Reopen Closed Tab", "Tabs") { workspace.reopenClosedTab(nil) }
        app("Toggle Sidebar", "View") { workspace.toggleWorkspaceSidebar(nil) }
        app("Filter Files in Sidebar", "View") { workspace.focusSidebarFilter(nil) }
        if editable { app("Toggle Markdown Preview", "View") { workspace.activeDocument?.editor?.toggleMarkdownPreview(nil) } }
        app("Toggle Word Wrap", "View") { EditorSettings.wrapLines.toggle() }
        app("Toggle Invisible Characters", "View") { EditorSettings.showInvisibles.toggle() }
        app("Toggle Line Numbers", "View") { EditorSettings.showLineNumbers.toggle() }
        for choice in ThemeChoice.allCases {
            app("Theme: \(choice.label)", "Appearance") { EditorSettings.themeChoice = choice }
        }
        for ending in LineEnding.allCases where editable {
            app("Line Endings: \(ending.label)", "Format") {
                guard let editor = workspace.activeDocument?.editor else { return }
                let item = NSMenuItem()
                item.tag = LineEnding.allCases.firstIndex(of: ending) ?? 0
                editor.setLineEnding(item)
            }
        }
        for language in Language.all where editable {
            app("Language: \(language.name)", "Language") { workspace.activeDocument?.setLanguage(language) }
        }
        app("Settings…", "Nimopad") { SettingsWindowController.shared.showWindow(nil) }
        return list
    }
}

/// One command in the palette list: its name, and its menu on the right.
final class PaletteRow: NSStackView {
    static let identifier = NSUserInterfaceItemIdentifier("PaletteRow")
    let title = NSTextField(labelWithString: "")
    let group = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: 14)
        group.font = .systemFont(ofSize: 12)
        group.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        orientation = .horizontal
        edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for view in [title, NSView(), group] { addArrangedSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
}

/// A titled-but-chromeless panel that can become key (so the search field gets typing).
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}


/// A palette row: the selection is a rounded band in Nimopad's accent colour, the same whether
/// or not the palette has focus (not the system's blue or grey bar).
final class PaletteRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.accent.withAlphaComponent(theme.isDark ? 0.32 : 0.20).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}
