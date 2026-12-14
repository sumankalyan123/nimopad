import AppKit
import NimoCore

/// Tools ▸ Compare… (⌥⌘C): two texts side by side, lined up, with removed lines in red,
/// added in green and changed lines in amber (the changed words marked). Each side can be
/// an open tab, a file, the clipboard, or the saved version of a tab.
@MainActor
final class CompareWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = CompareWindowController()

    /// What one side shows.
    enum Source: Equatable {
        case tab(UUID)               // an open tab (by session id; follows live edits)
        case file(URL)
        case clipboard
        case savedVersion(UUID)      // the file on disk behind a tab
        case history(key: String, versionID: String, title: String)   // a kept version (version history)

        static func == (a: Source, b: Source) -> Bool {
            switch (a, b) {
            case (.tab(let x), .tab(let y)), (.savedVersion(let x), .savedVersion(let y)): x == y
            case (.file(let x), .file(let y)): x == y
            case (.clipboard, .clipboard): true
            case (.history(let k1, let v1, _), .history(let k2, let v2, _)): k1 == k2 && v1 == v2
            default: false
            }
        }
    }

    private(set) var left: Source?
    private(set) var right: Source?
    private(set) var result = DiffResult.empty
    private(set) var currentHunk: Int?

    let tableView = NSTableView()
    let leftPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let rightPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let summaryLabel = NSTextField(labelWithString: "")
    let ignoreWhitespaceButton = NSButton(checkboxWithTitle: "Ignore whitespace", target: nil, action: nil)
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    /// Takes the selected change from the other side into the tab (left → right, or right → left).
    let useLeftButton = NSButton(title: String(localized: "Use Left Change"), target: nil, action: nil)
    let useRightButton = NSButton(title: String(localized: "Use Right Change"), target: nil, action: nil)
    private var extraFiles: [URL] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.title = String(localized: "Compare")
        window.minSize = NSSize(width: 640, height: 320)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NimopadCompare")
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        // Light or dark switched while the window is open: draw the rows in the new colours.
        let content = AppearanceObservingView()
        content.onAppearanceChange = { [weak self] in self?.tableView.reloadData() }
        window.contentView = content
        build()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Line breaks of any kind: LF, CRLF (counted once) and CR alone (classic Mac files
    /// have no LF at all, and would otherwise skip the size limits).
    static func lineBreaks(in text: String) -> Int {
        var count = 0, previous: UInt16 = 0
        for unit in text.utf16 {
            if unit == 13 || (unit == 10 && previous != 13) { count += 1 }
            previous = unit
        }
        return count
    }

    // MARK: Building

    private func build() {
        guard let content = window?.contentView else { return }
        for popUp in [leftPopUp, rightPopUp] {
            popUp.target = self
            popUp.action = #selector(sourceChosen(_:))
            popUp.font = .systemFont(ofSize: 12)
        }
        leftPopUp.setAccessibilityLabel(String(localized: "Left side"))
        rightPopUp.setAccessibilityLabel(String(localized: "Right side"))
        let swap = NSButton(image: NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Swap sides")!,
                            target: self, action: #selector(swapSides(_:)))
        swap.bezelStyle = .accessoryBarAction
        swap.toolTip = String(localized: "Swap sides")
        previousButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: String(localized: "Previous change"))
        previousButton.target = self
        previousButton.action = #selector(previousChange(_:))
        previousButton.toolTip = String(localized: "Previous change (⌥↑)")
        nextButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: "Next change"))
        nextButton.target = self
        nextButton.action = #selector(nextChange(_:))
        nextButton.toolTip = String(localized: "Next change (⌥↓)")
        for button in [previousButton, nextButton] { button.bezelStyle = .accessoryBarAction; button.isBordered = true }
        previousButton.keyEquivalent = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        previousButton.keyEquivalentModifierMask = [.option]
        nextButton.keyEquivalent = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        nextButton.keyEquivalentModifierMask = [.option]
        ignoreWhitespaceButton.target = self
        ignoreWhitespaceButton.action = #selector(refresh(_:))
        ignoreWhitespaceButton.font = .systemFont(ofSize: 12)
        let refreshButton = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Compare again")!,
                                     target: self, action: #selector(refresh(_:)))
        refreshButton.bezelStyle = .accessoryBarAction
        refreshButton.toolTip = String(localized: "Compare again")
        summaryLabel.font = .systemFont(ofSize: 12)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let top = NSStackView(views: [leftPopUp, swap, rightPopUp, NSView(), ignoreWhitespaceButton, refreshButton])
        for (button, action, tip) in [
            (useLeftButton, #selector(useLeftChange(_:)), String(localized: "Replace this change in the right tab with the left side's lines (⌥⌘→)")),
            (useRightButton, #selector(useRightChange(_:)), String(localized: "Replace this change in the left tab with the right side's lines (⌥⌘←)")),
        ] {
            button.target = self
            button.action = action
            button.toolTip = tip
            button.bezelStyle = .accessoryBarAction
            button.font = .systemFont(ofSize: 12)
        }
        useLeftButton.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
        useLeftButton.imagePosition = .imageTrailing
        useLeftButton.keyEquivalent = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        useLeftButton.keyEquivalentModifierMask = [.option, .command]
        useRightButton.image = NSImage(systemSymbolName: "arrow.left", accessibilityDescription: nil)
        useRightButton.imagePosition = .imageLeading
        useRightButton.keyEquivalent = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        useRightButton.keyEquivalentModifierMask = [.option, .command]
        let bottom = NSStackView(views: [previousButton, nextButton, summaryLabel, NSView(), useRightButton, useLeftButton])
        for stack in [top, bottom] {
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(stack)
        }

        for (id, title, width) in [("leftNumber", "", 52.0), ("left", "Left", 400.0), ("rightNumber", "", 52.0), ("right", "Right", 400.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            if id.hasSuffix("Number") {
                column.minWidth = 40
                column.maxWidth = 80
                column.resizingMask = []
            } else {
                column.resizingMask = .autoresizingMask
            }
            tableView.addTableColumn(column)
        }
        tableView.headerView = nil
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.style = .plain
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.gridStyleMask = []
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked(_:))
        tableView.setAccessibilityLabel(String(localized: "Differences"))
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            leftPopUp.widthAnchor.constraint(equalToConstant: 260),
            rightPopUp.widthAnchor.constraint(equalToConstant: 260),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    // MARK: Opening

    /// Compares `left` with `right` and shows the window.
    func compare(_ left: Source, with right: Source) {
        self.left = left
        self.right = right
        if case .file(let url) = left, !extraFiles.contains(url) { extraFiles.append(url) }
        if case .file(let url) = right, !extraFiles.contains(url) { extraFiles.append(url) }
        reloadPopUps()
        comparedFingerprint = nil
        runDiff()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if !result.hunks.isEmpty { goToHunk(0) }
    }

    /// Tools ▸ Compare…: the active tab against the tab used before it (or the next one).
    func compareActiveTab() {
        let workspace = WorkspaceWindowController.shared
        guard let active = workspace.activeDocument else { NSSound.beep(); return }
        let other = workspace.tabs.first { $0 !== active && !$0.isLargeFile }
        if let other {
            compare(.tab(other.sessionID), with: .tab(active.sessionID))
        } else if active.fileURL != nil {
            compare(.savedVersion(active.sessionID), with: .tab(active.sessionID))
        } else {
            compare(.clipboard, with: .tab(active.sessionID))
        }
    }

    // MARK: Sources

    private func document(_ id: UUID) -> TextDocument? {
        WorkspaceWindowController.shared.tabs.first { $0.sessionID == id }
    }

    func title(of source: Source) -> String {
        switch source {
        case .tab(let id): return document(id)?.displayName ?? String(localized: "Closed tab")
        case .file(let url): return url.lastPathComponent
        case .clipboard: return "Clipboard"
        case .savedVersion(let id): return String(localized: "\(document(id)?.displayName ?? "Tab") (saved on disk)")
        case .history(_, _, let title): return title
        }
    }

    func text(of source: Source) -> String? {
        switch source {
        case .tab(let id):
            guard let document = document(id), !document.isLargeFile else { return nil }
            return document.textStorage.string
        case .file(let url):
            return readFile(url)
        case .clipboard:
            return NSPasteboard.general.string(forType: .string) ?? ""
        case .savedVersion(let id):
            guard let url = document(id)?.fileURL else { return nil }
            return readFile(url)
        case .history(let key, let versionID, _):
            guard let version = HistoryManager.shared.versions(key: key).first(where: { $0.id == versionID }) else { return nil }
            return HistoryManager.shared.text(of: version, key: key)
        }
    }

    /// Files on disk are read again only when their date or size changed: coming back to
    /// the Compare window then costs a quick look at the file, not reading (up to 32 MB) again.
    private var fileCache: [URL: (date: Date?, size: Int, text: String?)] = [:]
    private(set) var fileReads = 0

    private func readFile(_ url: URL) -> String? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let date = attributes?[.modificationDate] as? Date
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
        if let cached = fileCache[url], cached.date == date, cached.size == size { return cached.text }
        fileReads += 1
        let text = FileSearcher.read(url)
        fileCache[url] = (date, size, text)
        if fileCache.count > 8 { fileCache.removeAll() }   // only the files being compared matter
        return text
    }

    private func reloadPopUps() {
        for (popUp, selected) in [(leftPopUp, left), (rightPopUp, right)] {
            popUp.removeAllItems()
            var sources: [Source] = []
            for tab in WorkspaceWindowController.shared.tabs where !tab.isLargeFile { sources.append(.tab(tab.sessionID)) }
            for url in extraFiles { sources.append(.file(url)) }
            sources.append(.clipboard)
            for tab in WorkspaceWindowController.shared.tabs where tab.fileURL != nil && !tab.isLargeFile {
                sources.append(.savedVersion(tab.sessionID))
            }
            if let selected, !sources.contains(selected) { sources.insert(selected, at: 0) }
            for source in sources {
                popUp.addItem(withTitle: title(of: source))
                popUp.lastItem?.representedObject = SourceBox(source)
                popUp.lastItem?.image = icon(for: source)
            }
            popUp.menu?.addItem(.separator())
            popUp.addItem(withTitle: "Choose File…")
            popUp.lastItem?.representedObject = nil
            if let selected, let index = sources.firstIndex(of: selected) { popUp.selectItem(at: index) }
        }
    }

    private func icon(for source: Source) -> NSImage? {
        switch source {
        case .tab(let id): return FileIcon.image(for: document(id)?.fileURL ?? URL(fileURLWithPath: "/untitled.txt"))
        case .file(let url): return FileIcon.image(for: url)
        case .clipboard: return NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        case .savedVersion: return NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)
        case .history: return NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        }
    }

    final class SourceBox: NSObject {
        let source: Source
        init(_ source: Source) { self.source = source }
    }

    @objc private func sourceChosen(_ sender: NSPopUpButton) {
        if let box = sender.selectedItem?.representedObject as? SourceBox {
            if sender === leftPopUp { left = box.source } else { right = box.source }
            runDiff()
            if !result.hunks.isEmpty { goToHunk(0) }
            return
        }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Compare"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .OK, let url = panel.url {
                    if !self.extraFiles.contains(url) { self.extraFiles.append(url) }
                    if sender === self.leftPopUp { self.left = .file(url) } else { self.right = .file(url) }
                    self.runDiff()
                }
                self.reloadPopUps()
            }
        }
    }

    @objc func swapSides(_ sender: Any?) {
        swap(&left, &right)
        reloadPopUps()
        runDiff()
    }

    @objc func refresh(_ sender: Any?) {
        reloadPopUps()
        runDiff()
    }

    // MARK: Diff

    static let maxLines = 300_000
    /// Up to this many lines (both sides) a quick comparison is tried right away (it stops
    /// after about 0.1 s); bigger or harder ones run in the background, and can be cancelled.
    static let backgroundAboveLines = 20_000
    /// The comparison running in the background (a newer one replaces it).
    private var comparison: Task<Void, Never>?
    /// What the shown result was made from, to skip comparing the same texts again.
    private var comparedFingerprint: Int?
    /// What the background comparison is working on (the same request doesn't restart it).
    private var comparingFingerprint: Int?
    /// True while a background comparison is running (for tests).
    var isComparing: Bool { comparison != nil }

    private func runDiff() {
        guard let left, let right else { return }
        window?.title = String(localized: "Compare — \(title(of: left)) ↔ \(title(of: right))")
        guard let a = text(of: left), let b = text(of: right) else {
            comparedFingerprint = nil
            show(DiffResult.empty, message: String(localized: "One side can't be read (closed tab, binary or very large file)."))
            return
        }
        let lineCount = Self.lineBreaks(in: a) + Self.lineBreaks(in: b)
        if lineCount > Self.maxLines {
            comparedFingerprint = nil
            show(DiffResult.empty, message: String(localized: "These texts are too long to compare here (over \(Self.maxLines.formatted()) lines together)."))
            return
        }
        let options = LineDiff.Options(ignoreWhitespace: ignoreWhitespaceButton.state == .on)
        var hasher = Hasher()
        hasher.combine(a)
        hasher.combine(b)
        hasher.combine(options.ignoreWhitespace)
        let fingerprint = hasher.finalize()
        guard fingerprint != comparedFingerprint else { return }      // same texts: nothing to do
        if comparison != nil, fingerprint == comparingFingerprint { return }   // already on it
        comparison?.cancel()
        comparison = nil

        let tooDifferent = String(localized: "These texts are too different to compare line by line.")
        if lineCount <= Self.backgroundAboveLines,
           let result = LineDiff.compare(a, b, options: options, workLimit: LineDiff.interactiveWorkLimit) {
            show(result)
            comparedFingerprint = fingerprint
            return
        }
        // Don't leave the previous comparison on screen while this one runs.
        show(DiffResult.empty, message: String(localized: "Comparing \(lineCount.formatted()) lines…"))
        comparingFingerprint = fingerprint
        // Detached so it runs off the main thread; cancelling this task stops the diff itself.
        comparison = Task.detached(priority: .userInitiated) { [weak self] in
            let result = LineDiff.compare(a, b, options: options, workLimit: LineDiff.defaultWorkLimit,
                                          isCancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.comparison = nil
                self.comparedFingerprint = fingerprint
                if let result {
                    self.show(result)
                    if !result.hunks.isEmpty { self.goToHunk(0) }
                } else {
                    self.show(DiffResult.empty, message: tooDifferent)
                }
            }
        }
    }

    /// Closing the window stops a comparison that's still running.
    func windowWillClose(_ notification: Notification) {
        comparison?.cancel()
        comparison = nil
        comparingFingerprint = nil
    }

    /// Waits for a background comparison (tests).
    func waitForComparison() async { await comparison?.value }

    private func show(_ newResult: DiffResult, message: String? = nil) {
        result = newResult
        currentHunk = nil
        tableView.rowHeight = rowHeight
        tableView.reloadData()
        if let message {
            summaryLabel.stringValue = message
        } else {
            updateSummary()
        }
        updateButtons()
    }

    private func updateSummary() {
        if result.isIdentical {
            summaryLabel.stringValue = result.rows.isEmpty ? String(localized: "Both sides are empty.") : String(localized: "No differences — the texts are the same.")
            return
        }
        var parts: [String] = []
        let changes = result.hunks.count
        parts.append(String(localized: "\(changes) change\(changes == 1 ? "" : "s")"))
        if result.changedCount > 0 { parts.append(String(localized: "\(result.changedCount) modified")) }
        if result.addedCount > 0 { parts.append(String(localized: "\(result.addedCount) added")) }
        if result.removedCount > 0 { parts.append(String(localized: "\(result.removedCount) removed")) }
        var text = parts.joined(separator: " · ")
        if let currentHunk { text = String(localized: "Change \(currentHunk + 1) of \(changes)") + " — " + text }
        summaryLabel.stringValue = text
    }

    private func updateButtons() {
        previousButton.isEnabled = !result.hunks.isEmpty
        nextButton.isEnabled = !result.hunks.isEmpty
        useLeftButton.isHidden = editableTab(right) == nil
        useRightButton.isHidden = editableTab(left) == nil
        useLeftButton.isEnabled = currentHunk != nil
        useRightButton.isEnabled = currentHunk != nil
    }

    // MARK: Taking a change back

    /// The tab behind a side, if its text can be changed here.
    private func editableTab(_ source: Source?) -> TextDocument? {
        guard case .tab(let id)? = source, let document = document(id), !document.isLargeFile, document.editor != nil else { return nil }
        return document
    }

    @objc func useLeftChange(_ sender: Any?) { takeChange(intoRight: true) }
    @objc func useRightChange(_ sender: Any?) { takeChange(intoRight: false) }

    /// Replaces the selected change in one side's tab with the other side's lines (undoable
    /// in that tab), then compares again and moves to the next change.
    func takeChange(intoRight: Bool) {
        guard let index = currentHunk, let tab = editableTab(intoRight ? right : left), let editor = tab.editor else {
            NSSound.beep(); return
        }
        let seen = intoRight ? result : result.swapped
        let textView = editor.textView
        guard let change = seen.replacement(forHunk: index, inRight: textView.string),
              textView.shouldChangeText(in: change.range, replacementString: change.text) else { NSSound.beep(); return }
        textView.breakUndoCoalescing()
        textView.textStorage?.replaceCharacters(in: change.range, with: change.text)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.undoManager?.setActionName(String(localized: "Use Change"))
        comparedFingerprint = nil
        runDiff()
        if !result.hunks.isEmpty { goToHunk(min(index, result.hunks.count - 1)) } else { currentHunk = nil; updateButtons() }
    }

    @objc func nextChange(_ sender: Any?) {
        guard !result.hunks.isEmpty else { NSSound.beep(); return }
        let next = currentHunk.map { ($0 + 1) % result.hunks.count } ?? firstHunk(after: visibleTopRow)
        goToHunk(next)
    }

    @objc func previousChange(_ sender: Any?) {
        guard !result.hunks.isEmpty else { NSSound.beep(); return }
        let previous = currentHunk.map { ($0 - 1 + result.hunks.count) % result.hunks.count } ?? result.hunks.count - 1
        goToHunk(previous)
    }

    private var visibleTopRow: Int { max(0, tableView.rows(in: tableView.visibleRect).location) }

    private func firstHunk(after row: Int) -> Int {
        result.hunks.firstIndex { $0.lowerBound >= row } ?? 0
    }

    /// Selects change `index` and scrolls it into the middle of the view.
    func goToHunk(_ index: Int) {
        guard result.hunks.indices.contains(index) else { return }
        currentHunk = index
        let hunk = result.hunks[index]
        tableView.selectRowIndexes(IndexSet(integersIn: hunk), byExtendingSelection: false)
        let rect = tableView.rect(ofRow: hunk.lowerBound)
        if let clip = tableView.enclosingScrollView?.contentView {
            let y = max(0, rect.midY - clip.bounds.height / 3)
            clip.scroll(to: NSPoint(x: 0, y: min(y, max(0, tableView.bounds.height - clip.bounds.height))))
            tableView.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        updateSummary()
        updateButtons()
    }

    /// Double-click: go to that line in its tab.
    @objc private func rowDoubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard result.rows.indices.contains(row) else { return }
        let entry = result.rows[row]
        let column = tableView.clickedColumn
        let onRight = column >= 2
        let source = onRight ? right : left
        guard let line = onRight ? entry.right ?? entry.left : entry.left ?? entry.right,
              case .tab(let id) = source, let document = document(id) else { return }
        let workspace = WorkspaceWindowController.shared
        workspace.activate(document)
        workspace.window?.makeKeyAndOrderFront(nil)
        document.editor?.jump(toLine: line + 1, column: nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Tabs may have changed while the window was in the background (unchanged texts
        // aren't compared again).
        if left != nil { refresh(nil) }
    }

    // MARK: Table

    private var font: NSFont {
        let editor = EditorSettings.editorFont
        return NSFont(descriptor: editor.fontDescriptor, size: max(editor.pointSize - 1, 10)) ?? editor
    }
    private var rowHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 5 }

    func numberOfRows(in tableView: NSTableView) -> Int { result.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, result.rows.indices.contains(row) else { return nil }
        let entry = result.rows[row]
        let theme = Theme.current(for: tableView.effectiveAppearance)
        let isLeft = id.hasPrefix("left")
        let line = isLeft ? entry.left : entry.right
        // Reused as the table scrolls (a comparison can have hundreds of thousands of rows).
        let identifier = id.hasSuffix("Number") ? DiffCellView.numberIdentifier : DiffCellView.textIdentifier
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? DiffCellView ?? {
            let new = DiffCellView()
            new.identifier = identifier
            return new
        }()
        cell.toolTip = nil
        cell.isGutter = false
        cell.text.alignment = .natural
        let red = NSColor.systemRed, green = NSColor.systemGreen, amber = NSColor.systemOrange
        let strength: CGFloat = theme.isDark ? 0.20 : 0.13
        switch entry.kind {
        case .same: cell.fill = nil
        case .removed: cell.fill = isLeft ? red.withAlphaComponent(strength) : NSColor.labelColor.withAlphaComponent(0.04)
        case .added: cell.fill = isLeft ? NSColor.labelColor.withAlphaComponent(0.04) : green.withAlphaComponent(strength)
        case .changed: cell.fill = amber.withAlphaComponent(strength * 0.9)
        }
        if id.hasSuffix("Number") {
            cell.text.font = NSFont.monospacedDigitSystemFont(ofSize: max(font.pointSize - 2, 9), weight: .regular)
            cell.text.textColor = theme.gutterText
            cell.text.alignment = .right
            cell.text.stringValue = line.map { String($0 + 1) } ?? ""
            cell.isGutter = true
            return cell
        }
        guard let line else { cell.text.stringValue = ""; return cell }
        let raw = isLeft ? result.leftLines[line] : result.rightLines[line]
        let shown = NSMutableAttributedString(string: raw.replacingOccurrences(of: "\t", with: "    "),
                                              attributes: [.font: font, .foregroundColor: theme.text])
        if entry.kind == .changed {
            let changes = isLeft ? entry.leftChanges : entry.rightChanges
            let mark = (isLeft ? red : green).withAlphaComponent(theme.isDark ? 0.45 : 0.32)
            let rawString = raw as NSString
            for range in changes {
                let tabsBefore = rawString.substring(to: min(range.location, rawString.length)).filter { $0 == "\t" }.count
                let tabsInside = NSMaxRange(range) <= rawString.length ? rawString.substring(with: range).filter { $0 == "\t" }.count : 0
                let shifted = NSRange(location: range.location + tabsBefore * 3, length: range.length + tabsInside * 3)
                if NSMaxRange(shifted) <= shown.length { shown.addAttribute(.backgroundColor, value: mark, range: shifted) }
            }
        }
        cell.text.attributedStringValue = shown
        cell.toolTip = raw.count > 120 ? raw : nil
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { DiffRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let first = tableView.selectedRowIndexes.first else { return }
        if let index = result.hunks.firstIndex(where: { $0.contains(first) }) {
            currentHunk = index
            updateSummary()
            updateButtons()
        }
    }

    /// ⌘C copies the selected rows ("- old" / "+ new" like a patch).
    @objc func copy(_ sender: Any?) {
        var lines: [String] = []
        for row in tableView.selectedRowIndexes where result.rows.indices.contains(row) {
            let entry = result.rows[row]
            switch entry.kind {
            case .same: lines.append("  " + (entry.left.map { result.leftLines[$0] } ?? ""))
            case .removed: lines.append("- " + result.leftLines[entry.left!])
            case .added: lines.append("+ " + result.rightLines[entry.right!])
            case .changed:
                lines.append("- " + result.leftLines[entry.left!])
                lines.append("+ " + result.rightLines[entry.right!])
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}

/// A selected row keeps its red/green/amber colours: just a soft accent frame and tint.
final class DiffRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.accent.withAlphaComponent(theme.isDark ? 0.16 : 0.10).setFill()
        bounds.fill()
        theme.accent.withAlphaComponent(0.7).setFill()
        NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// One cell of the comparison: tinted background, one line of text, no wrapping.
final class DiffCellView: NSTableCellView {
    let text = NSTextField(labelWithString: "")
    var fill: NSColor? { didSet { needsDisplay = true } }
    var isGutter = false { didSet { needsDisplay = true } }
    static let numberIdentifier = NSUserInterfaceItemIdentifier("DiffNumber")
    static let textIdentifier = NSUserInterfaceItemIdentifier("DiffText")

    init() {
        super.init(frame: .zero)
        text.lineBreakMode = .byClipping
        text.maximumNumberOfLines = 1
        text.cell?.truncatesLastVisibleLine = false
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        textField = text
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        if let fill {
            fill.setFill()
            dirtyRect.intersection(bounds).fill()
        }
        if isGutter {
            NSColor.separatorColor.withAlphaComponent(0.4).setFill()
            NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set { super.backgroundStyle = .normal }
    }
}
