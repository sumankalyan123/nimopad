import AppKit
import CryptoKit
import NimoCore

/// Edit ▸ Find ▸ Find in Files… (⇧⌘F): a panel under the editor that searches every file
/// of the open folders (or the open tabs, or a folder you choose), lists matches by file,
/// and can replace them all. Changed files open as tabs, so every replacement can be
/// checked, undone (⌘Z) or saved (File ▸ Save All).
@MainActor
final class FindInFilesPanel: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate {
    weak var workspace: WorkspaceWindowController?

    let findField = NSSearchField()
    let replaceField = NSTextField()
    let filesField = NSTextField()
    let caseButton = FindInFilesPanel.toggle("textformat", help: String(localized: "Match Case"))
    let wordButton = FindInFilesPanel.toggle("w.square", help: String(localized: "Whole Words"))
    let regexButton = FindInFilesPanel.toggle("asterisk", help: String(localized: "Regular Expression"))
    let scopePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    let outlineView = FindResultsOutlineView()
    private let findButton = NSButton(title: String(localized: "Find"), target: nil, action: nil)
    private let replaceAllButton = NSButton(title: String(localized: "Replace All"), target: nil, action: nil)
    /// Shown after a Replace All that wrote files directly: puts the originals back.
    let undoReplaceButton = NSButton(title: String(localized: "Undo Replace"), target: nil, action: nil)
    /// Above this many files, Replace All changes files that aren't open directly on disk
    /// (opening hundreds of tabs at once would freeze Nimopad).
    static let maxFilesAsTabs = 50
    /// The files the last Replace All wrote directly, for Undo Replace: each original is kept
    /// in a temporary folder (not in memory: thousands of files could take gigabytes), and
    /// a digest of what was written tells whether the file changed again since.
    private(set) var lastDirectWrites: [DirectWrite] = [] {
        didSet { if lastDirectWrites.isEmpty { discardUndoFolder() } }
    }
    struct DirectWrite: Sendable {
        let url: URL
        let original: URL
        let written: SHA256.Digest
    }
    private var undoFolder: URL?

    private func discardUndoFolder() {
        if let undoFolder { try? FileManager.default.removeItem(at: undoFolder) }
        undoFolder = nil
    }

    /// A new folder for the originals of the files Replace All is about to change.
    private func makeUndoFolder() -> URL? {
        discardUndoFolder()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.undoFolderPrefix)\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        undoFolder = folder
        return folder
    }

    nonisolated static let undoFolderPrefix = "nimopad-undo-"

    /// Undo Replace copies left by a previous run (Nimopad quit or crashed): removed at launch and quit.
    nonisolated static func removeLeftoverUndoFolders() {
        let temporary = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? [] where name.hasPrefix(undoFolderPrefix) {
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name))
        }
    }

    /// Results so far, one group per file.
    private(set) var groups: [ResultGroup] = []
    private(set) var isSearching = false
    private var searchTask: Task<Void, Never>?
    private var lastSearch: TextSearch?
    /// Folders picked with "Choose Folder…" (kept with their sandbox permission).
    private var chosenFolders: [URL] = []

    /// Where to search.
    enum Scope: Equatable {
        case allFolders
        case folder(URL)
        case openTabs
    }

    final class ResultGroup {
        let url: URL                 // a file, or nimopad-tab://<id> for an untitled tab
        let title: String
        let detail: String
        private(set) var matches: [ResultLine] = []
        let isTruncated: Bool
        init(url: URL, title: String, detail: String, matches: [TextMatch], isTruncated: Bool) {
            self.url = url
            self.title = title
            self.detail = detail
            self.isTruncated = isTruncated
            self.matches = matches.map { ResultLine(match: $0, group: self) }
        }
    }

    final class ResultLine {
        let match: TextMatch
        unowned let group: ResultGroup
        init(match: TextMatch, group: ResultGroup) { self.match = match; self.group = group }
    }

    static let untitledScheme = "nimopad-tab"

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        build()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    // MARK: Layout

    private func build() {
        findField.placeholderString = String(localized: "Find in files")
        findField.sendsSearchStringImmediately = false
        findField.sendsWholeSearchString = true
        findField.delegate = self
        findField.target = self
        findField.action = #selector(find(_:))
        findField.setAccessibilityLabel(String(localized: "Find in files"))
        replaceField.placeholderString = String(localized: "Replace with")
        replaceField.delegate = self
        replaceField.setAccessibilityLabel(String(localized: "Replace with"))
        filesField.placeholderString = String(localized: "*.swift, *.md")
        filesField.toolTip = String(localized: "Only these files (empty = all). Separate with commas; !*.min.js leaves files out.")
        filesField.delegate = self
        filesField.setAccessibilityLabel(String(localized: "File types"))
        for field in [replaceField, filesField] {
            field.bezelStyle = .roundedBezel
            field.font = .systemFont(ofSize: 12)
            field.controlSize = .regular
        }
        findField.font = .systemFont(ofSize: 12)

        scopePopUp.controlSize = .regular
        scopePopUp.font = .systemFont(ofSize: 12)
        scopePopUp.target = self
        scopePopUp.action = #selector(scopeChanged(_:))
        scopePopUp.setAccessibilityLabel(String(localized: "Search in"))

        findButton.target = self
        findButton.action = #selector(find(_:))
        findButton.bezelStyle = .push
        findButton.keyEquivalent = ""
        replaceAllButton.target = self
        replaceAllButton.action = #selector(replaceAll(_:))
        undoReplaceButton.target = self
        undoReplaceButton.action = #selector(undoReplace(_:))
        undoReplaceButton.bezelStyle = .push
        undoReplaceButton.isHidden = true
        replaceAllButton.bezelStyle = .push

        let closeButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!,
                                   target: self, action: #selector(close(_:)))
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = String(localized: "Close (Esc)")

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        let inLabel = NSTextField(labelWithString: String(localized: "In"))
        let filesLabel = NSTextField(labelWithString: String(localized: "Files"))
        for label in [inLabel, filesLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        let savedButton = SavedSearches.button(
            current: { [weak self] in self?.currentSearch }, apply: { [weak self] in self?.apply($0) }, window: { [weak self] in self?.window })
        let row1 = NSStackView(views: [savedButton, findField, caseButton, wordButton, regexButton, inLabel, scopePopUp, filesLabel, filesField, findButton, closeButton])
        let row2 = NSStackView(views: [replaceField, replaceAllButton, undoReplaceButton, spinner, statusLabel])
        for row in [row1, row2] {
            row.orientation = .horizontal
            row.spacing = 6
            row.alignment = .centerY
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
        }
        row1.setCustomSpacing(12, after: regexButton)
        row1.setCustomSpacing(12, after: scopePopUp)

        let column = NSTableColumn(identifier: .init("result"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 20
        outlineView.indentationPerLevel = 14
        outlineView.backgroundColor = .clear
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(resultClicked(_:))
        outlineView.doubleAction = #selector(resultClicked(_:))
        outlineView.contextMenuForItem = { [weak self] item in self?.contextMenu(for: item) }
        outlineView.setAccessibilityLabel(String(localized: "Search results"))
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        NSLayoutConstraint.activate([
            row1.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            // The rows reach the right edge when there's room. In a narrow window they run
            // past it and are clipped, so the (often hidden) panel never holds the window wide.
            // (Below the split view's holding priorities, so the window's size wins.)
            row1.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).withPriority(.init(200)),
            row2.topAnchor.constraint(equalTo: row1.bottomAnchor, constant: 6),
            row2.leadingAnchor.constraint(equalTo: row1.leadingAnchor),
            row2.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10).withPriority(.init(200)),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            replaceField.widthAnchor.constraint(equalTo: findField.widthAnchor),
            filesField.widthAnchor.constraint(equalToConstant: 120),
            scopePopUp.widthAnchor.constraint(lessThanOrEqualToConstant: 200),
            scroll.topAnchor.constraint(equalTo: row2.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // Looser than the rows' pull to the right edge, so the find field takes the spare width.
        findField.setContentHuggingPriority(.init(190), for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Find in Files"))
        updateStatus()
    }

    private static func toggle(_ symbol: String, help: String) -> NSButton {
        let button = ToggleButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(),
                                  target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .accessoryBarAction
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        outlineView.reloadData()
    }

    // MARK: Scope

    /// Refills "In": open folders, each folder, open tabs, chosen folders, Choose Folder….
    func reloadScopes() {
        let previous = scopePopUp.selectedItem?.representedObject as? String
        scopePopUp.removeAllItems()
        let folders = workspace?.folders.map(\.url) ?? []
        func add(_ title: String, _ key: String, image: String? = nil) {
            scopePopUp.addItem(withTitle: title)
            scopePopUp.lastItem?.representedObject = key
            if let image { scopePopUp.lastItem?.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
        }
        if !folders.isEmpty { add(folders.count == 1 ? String(localized: "Open Folder") : String(localized: "All Open Folders"), "all", image: "folder") }
        if folders.count > 1 { for url in folders { add(url.lastPathComponent, "folder:" + url.path, image: "folder") } }
        add(String(localized: "Open Tabs"), "tabs", image: "doc.on.doc")
        for url in chosenFolders where !folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) { add(url.lastPathComponent, "folder:" + url.path, image: "folder") }
        scopePopUp.menu?.addItem(.separator())
        add(String(localized: "Choose Folder…"), "choose")
        if let previous, let index = scopePopUp.itemArray.firstIndex(where: { $0.representedObject as? String == previous }), previous != "choose" {
            scopePopUp.selectItem(at: index)
        } else {
            scopePopUp.selectItem(at: 0)
        }
    }

    var scope: Scope {
        guard let key = scopePopUp.selectedItem?.representedObject as? String else { return .openTabs }
        if key == "all" { return .allFolders }
        if key.hasPrefix("folder:") { return .folder(URL(fileURLWithPath: String(key.dropFirst(7)))) }
        return .openTabs
    }

    func select(scope: Scope) {
        let key: String
        switch scope {
        case .allFolders: key = "all"
        case .folder(let url): key = "folder:" + url.path
        case .openTabs: key = "tabs"
        }
        if let index = scopePopUp.itemArray.firstIndex(where: { $0.representedObject as? String == key }) {
            scopePopUp.selectItem(at: index)
        }
    }

    /// Search just `url` (e.g. a subfolder picked in the sidebar).
    func searchIn(folder url: URL) {
        let open = workspace?.folders.map(\.url.standardizedFileURL) ?? []
        if !open.contains(url.standardizedFileURL) && !chosenFolders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            chosenFolders.append(url)
        }
        reloadScopes()
        select(scope: .folder(url))
    }

    @objc private func scopeChanged(_ sender: NSPopUpButton) {
        guard sender.selectedItem?.representedObject as? String == "choose", let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Search Here"
        panel.message = "Choose a folder to search."
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .OK, let url = panel.url {
                    // (A folder picked in an Open panel stays readable while Nimopad runs: no
                    // security-scoped access to start, and none left open.)
                    if !self.chosenFolders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                        self.chosenFolders.append(url)
                    }
                    self.reloadScopes()
                    self.select(scope: .folder(url))
                } else {
                    self.reloadScopes()
                }
            }
        }
    }

    // MARK: Searching

    var options: SearchOptions {
        SearchOptions(caseSensitive: caseButton.state == .on, wholeWord: wordButton.state == .on, regex: regexButton.state == .on)
    }

    @objc func find(_ sender: Any?) {
        startSearch()
    }

    /// Starts a search with the panel's settings (cancels one that's running).
    /// `completion` runs on the main thread when it finishes (used by tests).
    func startSearch(completion: (@MainActor () -> Void)? = nil) {
        guard !isReplacing else { NSSound.beep(); completion?(); return }   // Stop it first
        searchTask?.cancel()
        groups = []
        outlineView.reloadData()
        let query = findField.stringValue
        guard !query.isEmpty else { statusLabel.stringValue = ""; completion?(); return }
        let search: TextSearch
        do {
            search = try TextSearch(query: query, options: options)
        } catch SearchError.invalidPattern(let message) {
            statusLabel.stringValue = String(localized: "Invalid regular expression: \(message)")
            completion?()
            return
        } catch {
            completion?()
            return
        }
        lastSearch = search
        SavedSearches.used(currentSearch)
        lastDirectWrites = []                 // Undo Replace is for the last Replace All only
        undoReplaceButton.isHidden = true
        let filter = FileNameFilter(filesField.stringValue)

        // Open tabs: their current text (unsaved changes included) wins over the disk.
        var overrides: [URL: String] = [:]
        var untitled: [(TextDocument, String)] = []
        for document in workspace?.tabs ?? [] where document.isTextTab {
            if let url = document.fileURL { overrides[url.standardizedFileURL] = document.textStorage.string }
            else { untitled.append((document, document.textStorage.string)) }
        }
        let roots: [URL]
        var tabFiles: [URL] = []
        switch scope {
        case .allFolders: roots = workspace?.folders.map(\.url) ?? []
        case .folder(let url): roots = [url]
        case .openTabs:
            roots = []
            tabFiles = (workspace?.tabs ?? []).compactMap { $0.isTextTab ? $0.fileURL : nil }.filter { filter.matches($0.lastPathComponent) }
        }
        let searchUntitled = scope == .openTabs && filter.isEmpty

        isSearching = true
        spinner.startAnimation(nil)
        statusLabel.stringValue = String(localized: "Searching…")
        replaceAllButton.isEnabled = false

        // Untitled tabs are searched right here (they're in memory and usually small).
        if searchUntitled {
            for (document, text) in untitled {
                let (matches, _) = search.matches(in: text, limit: FileSearcher.maxMatchesPerFile,
                                                  shouldStop: TextSearch.deadline(after: .seconds(1)))   // a slow pattern
                guard !matches.isEmpty else { continue }
                let url = URL(string: "\(Self.untitledScheme)://\(document.sessionID.uuidString)")!
                append([ResultGroup(url: url, title: document.displayName ?? "Untitled", detail: String(localized: "unsaved tab"),
                                    matches: matches, isTruncated: false)])
            }
        }

        let rootsForDisplay = roots
        let tabList = tabFiles
        let overrideMap = overrides
        searchTask = Task { [weak self] in
            var summary = FileSearchSummary()
            let files: [URL] = await Task.detached(priority: .userInitiated) {
                // Folder by folder, files in path order (like the sidebar), so results read top-down.
                (roots.isEmpty ? tabList : roots.flatMap { root in
                    FolderScanner.files(in: root, filter: filter).sorted {
                        FolderScanner.relativePath(of: $0, in: root).localizedStandardCompare(FolderScanner.relativePath(of: $1, in: root)) == .orderedAscending
                    }
                })
            }.value
            var index = 0
            let batchSize = 150
            while index < files.count {
                if Task.isCancelled { break }
                let batch = Array(files[index..<min(index + batchSize, files.count)])
                index += batch.count
                let found: ([FileSearchResult], FileSearchSummary) = await Task.detached(priority: .userInitiated) {
                    var results: [FileSearchResult] = []
                    let part = FileSearcher.search(files: batch, with: search, overrides: overrideMap) { results.append($0) }
                    return (results, part)
                }.value
                summary.filesSearched += found.1.filesSearched
                summary.filesSkipped += found.1.filesSkipped
                summary.filesTimedOut += found.1.filesTimedOut
                guard let self, !Task.isCancelled else { return }
                self.append(found.0.map { result in
                    let root = rootsForDisplay.first { result.url.path.hasPrefix($0.path + "/") }
                    let relative = root.map { FolderScanner.relativePath(of: result.url, in: $0) } ?? result.url.lastPathComponent
                    let folder = (relative as NSString).deletingLastPathComponent
                    return ResultGroup(url: result.url, title: result.url.lastPathComponent,
                                       detail: folder.isEmpty ? (root?.lastPathComponent ?? "") : folder,
                                       matches: result.matches, isTruncated: result.isTruncated)
                })
                self.statusLabel.stringValue = String(localized: "Searching… \(index.formatted()) of \(files.count.formatted()) files")
            }
            guard let self else { return }
            if Task.isCancelled && self.searchTask?.isCancelled == false { return }
            self.isSearching = false
            self.spinner.stopAnimation(nil)
            self.updateStatus(searched: summary.filesSearched + (searchUntitled ? untitled.count : 0), skipped: summary.filesSkipped,
                              timedOut: summary.filesTimedOut)
            completion?()
        }
    }

    private func append(_ newGroups: [ResultGroup]) {
        guard !newGroups.isEmpty else { return }
        groups.append(contentsOf: newGroups)
        outlineView.reloadData()
        // Expand files while the list is short; long lists stay collapsed and readable.
        if groups.count <= 30 { for group in newGroups { outlineView.expandItem(group) } }
    }

    var matchCount: Int { groups.reduce(0) { $0 + $1.matches.count } }

    private func updateStatus(searched: Int? = nil, skipped: Int = 0, timedOut: Int = 0) {
        replaceAllButton.isEnabled = !groups.isEmpty && !isSearching
        guard let searched else { statusLabel.stringValue = ""; return }
        if groups.isEmpty {
            statusLabel.stringValue = String(localized: "No matches in \(searched.formatted()) file\(searched == 1 ? "" : "s")")
        } else {
            let count = matchCount
            statusLabel.stringValue = String(localized: "\(count.formatted()) match\(count == 1 ? "" : "es") in \(groups.count.formatted()) file\(groups.count == 1 ? "" : "s")")
                + (groups.contains(where: \.isTruncated) ? " " + String(localized: "(some files have more)") : "")
        }
        if skipped > 0 { statusLabel.stringValue += " · " + String(localized: "\(skipped.formatted()) binary or very large file\(skipped == 1 ? "" : "s") skipped") }
        if timedOut > 0 {
            statusLabel.stringValue += " · " + String(localized: "\(timedOut.formatted()) file\(timedOut == 1 ? "" : "s") took too long to search (try a simpler pattern)")
        }
    }

    // MARK: Right-click

    /// Open, copy the line or the path, show in Finder, or leave the file out of the search.
    func contextMenu(for item: Any) -> NSMenu? {
        let line = item as? ResultLine
        guard let group = line?.group ?? item as? ResultGroup else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: String(localized: "Open")) { [weak self] in
            if let target = line ?? group.matches.first { self?.open(target) }
        })
        if let line {
            menu.addItem(ClosureMenuItem(title: String(localized: "Copy Line")) {
                EditorViewController.copyToPasteboard(line.match.lineText.trimmingCharacters(in: .whitespaces))
            })
        }
        guard group.url.scheme != Self.untitledScheme else { return menu }   // an unsaved tab: no file
        let url = group.url
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: String(localized: "Copy Path")) { EditorViewController.copyToPasteboard(url.path) })
        menu.addItem(ClosureMenuItem(title: String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: String(localized: "Leave Out “\(url.lastPathComponent)”")) { [weak self] in
            self?.leaveOut(url.lastPathComponent)
        })
        let type = url.pathExtension
        if !type.isEmpty {
            menu.addItem(ClosureMenuItem(title: String(localized: "Leave Out All .\(type) Files")) { [weak self] in self?.leaveOut("*.\(type)") })
        }
        return menu
    }

    /// Adds `!pattern` to the file types box and searches again.
    func leaveOut(_ pattern: String) {
        let current = filesField.stringValue.trimmingCharacters(in: .whitespaces)
        let exclusion = "!" + pattern
        guard !FileNameFilter(current).exclude.contains(pattern) else { return }
        filesField.stringValue = current.isEmpty ? exclusion : current + ", " + exclusion
        startSearch()
    }

    // MARK: Opening a result

    @objc private func resultClicked(_ sender: Any?) {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0 else { return }
        let item = outlineView.item(atRow: row)
        if let line = item as? ResultLine {
            open(line)
        } else if let group = item as? ResultGroup, let first = group.matches.first {
            // Double-click or Return opens the first match; a single click folds the file.
            let opens = sender == nil || NSApp.currentEvent?.clickCount == 2
            if opens { open(first) }
            else if outlineView.isItemExpanded(group) { outlineView.collapseItem(group) } else { outlineView.expandItem(group) }
        }
    }

    /// Opens the file and selects the match.
    func open(_ line: ResultLine) {
        guard let workspace else { return }
        let document: TextDocument?
        if line.group.url.scheme == Self.untitledScheme {
            document = workspace.tabs.first { $0.sessionID.uuidString == line.group.url.host }
            if let document { workspace.activate(document) }
        } else {
            document = workspace.openFile(line.group.url, preview: false)
        }
        guard let document else { return }
        if document.isLargeFile {
            document.largeViewer?.goTo(line: line.match.line - 1)
            return
        }
        guard let editor = document.editor else { return }
        let length = (editor.textView.string as NSString).length
        // The file may have changed since the search; fall back to the line.
        var range = line.match.range
        if NSMaxRange(range) > length { editor.jump(toLine: line.match.line, column: line.match.column); return }
        if let search = lastSearch, search.ranges(in: (editor.textView.string as NSString).substring(with: range)).isEmpty {
            editor.jump(toLine: line.match.line, column: line.match.column)
            return
        }
        range = NSRange(location: range.location, length: range.length)
        editor.textView.setSelectedRange(range)
        editor.textView.scrollRangeToVisible(range)
        editor.textView.showFindIndicator(for: range)
        window?.makeFirstResponder(editor.textView)
    }

    // MARK: Replace

    @objc func replaceAll(_ sender: Any?) {
        // Not while a search runs (Return in the Replace field): only part of the results are in.
        guard !isSearching, !isReplacing else { NSSound.beep(); return }
        guard let window, !groups.isEmpty, lastSearch != nil else { return }
        let alert = NSAlert()
        let count = matchCount
        alert.messageText = String(localized: "Replace \(count.formatted()) match\(count == 1 ? "" : "es") in \(groups.count.formatted()) file\(groups.count == 1 ? "" : "s")?")
        alert.informativeText = groups.count > Self.maxFilesAsTabs
            ? String(localized: "That's too many files to open as tabs. Files that are open change in their tabs; the others are changed directly on disk. You can put them back with Undo Replace (until you search again).")
            : String(localized: "The changed files open as tabs, so you can check them, undo with ⌘Z, and save with File ▸ Save All (⌥⌘S).")
        alert.addButton(withTitle: String(localized: "Replace All"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { self?.performReplaceAll() }
            }
        }
    }

    /// The background Replace All over files that aren't open (more than 50 files).
    private var replaceTask: Task<Void, Never>?
    var isReplacing: Bool { replaceTask != nil }

    /// Replaces in every file of the results. Up to 50 files open as tabs; past that, open
    /// files change in their tabs and the rest are rewritten on disk in the background, with
    /// progress and Stop. `completion` gets the number of replacements when all is done.
    func performReplaceAll(completion: (@MainActor (Int) -> Void)? = nil) {
        guard let workspace, let search = lastSearch, !isReplacing else { completion?(0); return }
        let template = replaceField.stringValue
        let writeDirectly = groups.count > Self.maxFilesAsTabs
        var total = 0, readOnly = 0
        var onDisk: [URL] = []
        lastDirectWrites = []
        for group in groups {
            let document: TextDocument?
            if group.url.scheme == Self.untitledScheme {
                document = workspace.tabs.first { $0.sessionID.uuidString == group.url.host }
            } else if let open = workspace.openDocument(for: group.url) {
                document = open
            } else if writeDirectly {
                onDisk.append(group.url)
                continue
            } else {
                document = workspace.openFile(group.url, preview: false, reportErrors: false)
            }
            guard let document, let editor = document.editor else { continue }
            if !document.isTextTab { readOnly += 1; continue }   // opened in the read-only viewer
            // A slow pattern leaves the tab unchanged rather than freezing Nimopad.
            let result = search.replacingMatches(in: editor.textView.string, with: template,
                                                 shouldStop: TextSearch.deadline(after: .seconds(2)))
            guard result.count > 0 else { continue }
            editor.replaceAllText(with: result.text, actionName: "Replace All")
            total += result.count
        }
        groups = []
        outlineView.reloadData()
        replaceAllButton.isEnabled = false
        guard writeDirectly else {
            statusLabel.stringValue = String(localized: "Replaced \(total.formatted()) match\(total == 1 ? "" : "es"). Check the tabs, then File ▸ Save All (⌥⌘S).")
                + (readOnly > 0 ? " " + String(localized: "\(readOnly) large file\(readOnly == 1 ? "" : "s") left unchanged (read-only).") : "")
            completion?(total)
            return
        }
        guard let backups = makeUndoFolder() else {
            statusLabel.stringValue = String(localized: "Replace All couldn't keep copies for Undo, so no files were changed on disk.")
            completion?(total)
            return
        }
        replaceInBackground(onDisk, search: search, template: template, backups: backups, alreadyReplaced: total, completion: completion)
    }

    /// For tests: Replace All, waiting for the files on disk too.
    func replaceAllAndWait() async -> Int {
        await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            performReplaceAll { done.resume(returning: $0) }
        }
    }

    private func replaceInBackground(_ urls: [URL], search: TextSearch, template: String, backups: URL,
                                     alreadyReplaced: Int, completion: (@MainActor (Int) -> Void)?) {
        spinner.startAnimation(nil)
        replaceAllButton.title = String(localized: "Stop")
        replaceAllButton.action = #selector(stopReplacing(_:))
        replaceAllButton.isEnabled = true
        statusLabel.stringValue = String(localized: "Replacing in \(urls.count.formatted()) files…")
        replaceTask = Task { [weak self] in
            var total = alreadyReplaced, written = 0, skipped = 0, done = 0
            var writes: [DirectWrite] = []
            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                let outcome = await Task.detached(priority: .userInitiated) {
                    Self.replaceOnDisk(url, search: search, template: template, backup: backups.appendingPathComponent("\(index)"))
                }.value
                done += 1
                if let (count, write) = outcome {
                    total += count; written += 1; writes.append(write)
                } else {
                    skipped += 1
                }
                if done % 25 == 0 { self?.statusLabel.stringValue = String(localized: "Replacing… \(done.formatted()) of \(urls.count.formatted()) files") }
            }
            guard let self else { return }
            let stopped = done < urls.count
            self.lastDirectWrites = writes
            self.replaceTask = nil
            self.spinner.stopAnimation(nil)
            self.replaceAllButton.title = String(localized: "Replace All")
            self.replaceAllButton.action = #selector(self.replaceAll(_:))
            self.replaceAllButton.isEnabled = false
            self.statusLabel.stringValue = (stopped ? String(localized: "Stopped.") + " " : "")
                + String(localized: "Replaced \(total.formatted()) match\(total == 1 ? "" : "es"); \(written.formatted()) file\(written == 1 ? "" : "s") changed on disk")
                + (skipped > 0 ? ", " + String(localized: "\(skipped) skipped (unchanged, unreadable or with damaged characters).") : ".")
            self.undoReplaceButton.isHidden = writes.isEmpty
            completion?(total)
        }
    }

    @objc func stopReplacing(_ sender: Any?) {
        replaceTask?.cancel()
        replaceAllButton.isEnabled = false
        statusLabel.stringValue = String(localized: "Stopping…")
    }

    /// Replaces in a file that isn't open, writing it back in its own encoding (runs off the
    /// main thread). Keeps the original at `backup` for Undo Replace. Nil if skipped.
    nonisolated private static func replaceOnDisk(_ url: URL, search: TextSearch, template: String,
                                                  backup: URL) -> (Int, DirectWrite)? {
        guard let original = try? Data(contentsOf: url),
              let decoded = try? TextCodec.decode(original),
              !decoded.hadInvalidBytes else { return nil }                 // never damage a file further
        let result = search.replacingMatches(in: decoded.text, with: template,
                                             shouldStop: TextSearch.deadline(after: FileSearcher.replaceTimeLimit))
        guard result.count > 0,
              let data = try? TextCodec.encode(result.text, as: decoded.encoding, includeBOM: decoded.hasBOM),
              (try? original.write(to: backup)) != nil else { return nil }
        guard (try? safelyReplaceContents(of: url, with: data)) != nil else {
            try? FileManager.default.removeItem(at: backup)
            return nil
        }
        return (result.count, DirectWrite(url: url, original: backup, written: SHA256.hash(data: data)))
    }

    /// Writes `data` to a temporary file next to `url` (with the file's permissions), then
    /// swaps it in. If anything fails — disk full, a locked file — the original is untouched.
    /// A link is followed: the file it points to changes, and the link stays a link.
    nonisolated static func safelyReplaceContents(of link: URL, with data: Data) throws {
        let fileManager = FileManager.default
        let url = link.resolvingSymlinksInPath()
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".nimopad-\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            if let permissions = try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] {
                try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    /// Puts back the files the last Replace All changed on disk (not ones changed again since).
    @objc func undoReplace(_ sender: Any?) {
        var restored = 0, kept = 0
        for write in lastDirectWrites {
            guard let current = try? Data(contentsOf: write.url), SHA256.hash(data: current) == write.written,
                  let original = try? Data(contentsOf: write.original) else { kept += 1; continue }
            if (try? Self.safelyReplaceContents(of: write.url, with: original)) != nil { restored += 1 }
        }
        lastDirectWrites = []
        undoReplaceButton.isHidden = true
        statusLabel.stringValue = String(localized: "Put back \(restored.formatted()) file\(restored == 1 ? "" : "s")")
            + (kept > 0 ? "; \(kept) changed again since, left as they are." : ".")
    }

    @objc func close(_ sender: Any?) {
        searchTask?.cancel()
        workspace?.hideFindInFiles()
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if control === findField, !findField.stringValue.isEmpty { return false }   // first Esc clears the field
            close(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if control === replaceField { replaceAll(nil) } else { startSearch() }
            return true
        }
        return false
    }

    /// Puts the cursor in the find field (with the editor's selection as the search).
    func focus(prefill: String?) {
        if let prefill, !prefill.isEmpty, !prefill.contains(where: \.isNewline) { findField.stringValue = prefill }
        window?.makeFirstResponder(findField)
        findField.currentEditor()?.selectAll(nil)
    }

    // MARK: Outline data

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return groups.count }
        return (item as? ResultGroup)?.matches.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return groups[index] }
        return (item as! ResultGroup).matches[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is ResultGroup }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is ResultGroup ? 24 : 20 }

    // MARK: Saved searches and the live replacement preview

    /// What's in the fields now.
    var currentSearch: SavedSearch {
        SavedSearch(query: findField.stringValue, replacement: replaceField.stringValue, options: options)
    }

    /// Puts a saved or recent search into the fields and searches.
    func apply(_ search: SavedSearch) {
        findField.stringValue = search.query
        replaceField.stringValue = search.replacement
        caseButton.state = search.options.caseSensitive ? .on : .off
        wordButton.state = search.options.wholeWord ? .on : .off
        regexButton.state = search.options.regex ? .on : .off
        startSearch()
    }

    /// Typing in Replace shows each result's replacement right away.
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === replaceField else { return }
        let visible = outlineView.rows(in: outlineView.visibleRect)
        guard visible.length > 0 else { return }
        outlineView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
    }

    /// The replacement for a result line's match (nil when Replace is empty).
    func previewReplacement(for match: TextMatch) -> String? {
        guard !replaceField.stringValue.isEmpty, let search = lastSearch else { return nil }
        return search.replacement(for: match.rangeInLine, in: match.lineText, template: replaceField.stringValue)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        // Rows are reused as the list scrolls (a search can have thousands of results).
        let theme = Theme.current(for: effectiveAppearance)
        if let group = item as? ResultGroup {
            let cell = outlineView.makeView(withIdentifier: FindResultCell.groupIdentifier, owner: nil) as? FindResultCell
                ?? FindResultCell(identifier: FindResultCell.groupIdentifier, withIcon: true)
            cell.imageView?.image = group.url.scheme == Self.untitledScheme
                ? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
                : FileIcon.image(for: group.url)
            let text = NSMutableAttributedString(string: group.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor])
            text.append(NSAttributedString(string: "  " + group.detail, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            let count = group.matches.count
            text.append(NSAttributedString(string: "   \(count)\(group.isTruncated ? "+" : "")", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: theme.accent]))
            cell.textField?.attributedStringValue = text
            cell.toolTip = group.url.isFileURL ? group.url.path : group.title
            cell.setAccessibilityLabel(String(localized: "\(group.title), \(count) match\(count == 1 ? "" : "es")"))
            return cell
        }
        guard let line = item as? ResultLine else { return nil }
        let cell = outlineView.makeView(withIdentifier: FindResultCell.lineIdentifier, owner: nil) as? FindResultCell
            ?? FindResultCell(identifier: FindResultCell.lineIdentifier, withIcon: false)
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let number = String(line.match.line)
        let text = NSMutableAttributedString(string: number.padding(toLength: max(number.count, 5), withPad: " ", startingAt: 0) + " ",
                                             attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
        let body = NSMutableAttributedString(string: line.match.lineText.replacingOccurrences(of: "\t", with: "  "),
                                             attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        // Tabs became two spaces: shift the highlight accordingly.
        let prefix = (line.match.lineText as NSString).substring(to: min(line.match.rangeInLine.location, (line.match.lineText as NSString).length))
        let shift = prefix.filter { $0 == "\t" }.count
        let highlight = NSRange(location: line.match.rangeInLine.location + shift, length: line.match.rangeInLine.length)
        if NSMaxRange(highlight) <= body.length {
            if let replacement = previewReplacement(for: line.match) {
                // Live preview: the match struck through, its replacement after it.
                body.addAttributes([.backgroundColor: NSColor.systemRed.withAlphaComponent(0.22), .strikethroughStyle: 1,
                                    .foregroundColor: NSColor.labelColor], range: highlight)
                body.insert(NSAttributedString(string: replacement, attributes: [
                    .font: font, .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.systemGreen.withAlphaComponent(0.25)]), at: NSMaxRange(highlight))
            } else {
                body.addAttributes([.backgroundColor: theme.accent.withAlphaComponent(theme.isDark ? 0.35 : 0.22),
                                    .foregroundColor: NSColor.labelColor], range: highlight)
            }
        }
        text.append(body)
        cell.textField?.attributedStringValue = text
        cell.toolTip = String(localized: "Line \(line.match.line), column \(line.match.column)")
        cell.setAccessibilityLabel(String(localized: "Line \(line.match.line): \(line.match.lineText.trimmingCharacters(in: .whitespaces))"))
        return cell
    }
}

/// A Find in Files result row (a file, or a matching line), built once and reused.
final class FindResultCell: NSTableCellView {
    static let groupIdentifier = NSUserInterfaceItemIdentifier("FindResultGroup")
    static let lineIdentifier = NSUserInterfaceItemIdentifier("FindResultLine")

    init(identifier: NSUserInterfaceItemIdentifier, withIcon: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        textField = field
        addSubview(field)
        var leading = leadingAnchor
        if withIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            imageView = icon
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
            ])
            leading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leading, constant: 6),
            field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
}

/// Return opens the selected result.
final class FindResultsOutlineView: NSOutlineView {
    /// The right-click menu for a result (a file or a line), set by the panel.
    var contextMenuForItem: ((Any) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let item = item(atRow: row) else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return contextMenuForItem?(item)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0, let action = doubleAction {
            NSApp.sendAction(action, to: target, from: nil)
            return
        }
        super.keyDown(with: event)
    }
}

extension NSLayoutConstraint {
    /// The same constraint with a lower priority (for chaining inside `activate`).
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
