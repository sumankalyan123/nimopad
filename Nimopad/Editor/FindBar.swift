import AppKit
import NimoCore

/// The editor's find bar (⌘F, ⌥⌘F for replace): plain text, whole words or regular
/// expressions, with or without case; every match highlighted, "3 of 12", next/previous,
/// Replace and Replace All. Apple's own find bar has no regular expressions, so Nimopad has
/// its own, using the same search as Find in Files.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate, NSTextFieldDelegate {
    let findField = NSSearchField()
    let replaceField = NSTextField()
    let caseButton = FindBar.toggle("Aa", help: String(localized: "Match Case"))
    let wordButton = FindBar.toggle("W", help: String(localized: "Whole Words"))
    let regexButton = FindBar.toggle(".*", help: String(localized: "Regular Expression"))
    let countLabel = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let doneButton = NSButton(title: String(localized: "Done"), target: nil, action: nil)
    let replaceButton = NSButton(title: String(localized: "Replace"), target: nil, action: nil)
    let replaceAllButton = NSButton(title: String(localized: "All"), target: nil, action: nil)
    let previewButton = NSButton(title: String(localized: "Preview…"), target: nil, action: nil)
    /// Saved and recent searches (the bookmark menu).
    private(set) lazy var savedButton = SavedSearches.button(
        current: { [weak self] in self?.currentSearch }, apply: { [weak self] in self?.apply($0) }, window: { [weak self] in self?.window })
    /// The tab's line numbers (for the replacement preview).
    var lineIndex: (() -> LineIndex?)?
    /// The open replacement preview.
    private(set) var previewSheet: ReplacePreviewSheet?
    private let replaceRow: NSStackView

    /// The text view searched.
    weak var textView: NSTextView?
    /// Replaces the whole text as one undo step (the editor's own way).
    var replaceAllText: ((String, String) -> Void)?
    var onClose: (() -> Void)?

    /// Matches in the current text (at most `maxMatches`).
    private(set) var matches: [NSRange] = []
    private(set) var isTruncated = false
    private(set) var patternError: String?
    static let maxMatches = 10_000
    private var pendingSearch: DispatchWorkItem?
    /// A search that didn't finish in `quickTime` goes on in the background for at most
    /// `timeLimit`: a pattern like `(a+)+$` can otherwise freeze Nimopad for minutes.
    static let quickTime: Duration = .milliseconds(100)
    static var timeLimit: Duration = .seconds(5)
    private var backgroundSearch: Task<Void, Never>?
    private var searchGeneration = 0
    /// A background search or Replace All is running.
    private(set) var isSearching = false
    /// Counts edits, so a background Replace All never overwrites newer typing.
    private var editCount = 0

    /// The last search, shared by every tab (like the Mac's find pasteboard) and remembered.
    static var options: SearchOptions {
        get {
            let defaults = UserDefaults.standard
            return SearchOptions(caseSensitive: defaults.bool(forKey: "FindCaseSensitive"),
                                 wholeWord: defaults.bool(forKey: "FindWholeWord"),
                                 regex: defaults.bool(forKey: "FindRegex"))
        }
        set {
            let defaults = UserDefaults.standard
            defaults.set(newValue.caseSensitive, forKey: "FindCaseSensitive")
            defaults.set(newValue.wholeWord, forKey: "FindWholeWord")
            defaults.set(newValue.regex, forKey: "FindRegex")
        }
    }
    static var sharedQuery: String {
        get { NSPasteboard(name: .find).string(forType: .string) ?? "" }
        set {
            let board = NSPasteboard(name: .find)
            board.clearContents()
            board.setString(newValue, forType: .string)
        }
    }

    var showsReplace: Bool {
        get { !replaceRow.isHidden }
        set {
            replaceRow.isHidden = !newValue
            replaceToggle.image = NSImage(systemSymbolName: newValue ? "chevron.down" : "chevron.right",
                                          accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            let help = newValue ? String(localized: "Hide Replace") : String(localized: "Show Replace (⌥⌘F)")
            replaceToggle.toolTip = help
            replaceToggle.setAccessibilityLabel(help)
        }
    }

    /// The Replace row was showing last time (⌘F opens the bar the same way).
    static var prefersReplace: Bool {
        get { UserDefaults.standard.bool(forKey: "FindShowsReplace") }
        set { UserDefaults.standard.set(newValue, forKey: "FindShowsReplace") }
    }

    /// › / ⌄ at the left of the bar: shows or hides the Replace row.
    let replaceToggle = NSButton()

    @objc func toggleReplace(_ sender: Any?) {
        showsReplace.toggle()
        Self.prefersReplace = showsReplace
        window?.makeFirstResponder(showsReplace ? replaceField : findField)
    }

    private static func toggle(_ title: String, help: String) -> NSButton {
        let button = ToggleButton(title: title, target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .accessoryBarAction
        button.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
    }

    override init(frame: NSRect) {
        replaceRow = NSStackView()
        super.init(frame: frame)
        findField.placeholderString = String(localized: "Find")
        findField.sendsSearchStringImmediately = true
        findField.delegate = self
        findField.target = self
        findField.action = #selector(queryChanged(_:))
        findField.setAccessibilityLabel(String(localized: "Find"))
        replaceField.placeholderString = String(localized: "Replace")
        replaceField.delegate = self
        replaceField.setAccessibilityLabel(String(localized: "Replace with"))
        for button in [caseButton, wordButton, regexButton] {
            button.target = self
            button.action = #selector(optionChanged(_:))
        }
        for (button, symbol, label, action) in [(previousButton, "chevron.up", "Previous Match", #selector(findPrevious(_:))),
                                                (nextButton, "chevron.down", "Next Match", #selector(findNext(_:)))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.bezelStyle = .accessoryBarAction
            button.target = self
            button.action = action
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        previousButton.toolTip = String(localized: "Previous Match (⇧⌘G)")
        nextButton.toolTip = String(localized: "Next Match (⌘G)")
        doneButton.bezelStyle = .accessoryBarAction
        doneButton.target = self
        doneButton.action = #selector(done(_:))
        doneButton.setAccessibilityLabel(String(localized: "Close Find"))
        for button in [replaceButton, replaceAllButton] { button.bezelStyle = .accessoryBarAction }
        replaceButton.target = self
        replaceButton.action = #selector(replaceCurrent(_:))
        replaceButton.toolTip = String(localized: "Replace this match and find the next")
        replaceAllButton.target = self
        replaceAllButton.action = #selector(replaceAll(_:))
        replaceAllButton.toolTip = String(localized: "Replace every match (one undo step)")
        replaceAllButton.setAccessibilityLabel(String(localized: "Replace All"))
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .vertical)     // its own height, centred in the row
        countLabel.maximumNumberOfLines = 1
        countLabel.setAccessibilityLabel(String(localized: "Matches"))

        previewButton.bezelStyle = .accessoryBarAction
        previewButton.target = self
        previewButton.action = #selector(previewReplacements(_:))
        previewButton.toolTip = String(localized: "See every replacement before it's made, and choose which to make")
        replaceToggle.bezelStyle = .accessoryBarAction
        replaceToggle.isBordered = false
        replaceToggle.target = self
        replaceToggle.action = #selector(toggleReplace(_:))
        replaceToggle.contentTintColor = .secondaryLabelColor
        replaceToggle.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let findRow = NSStackView(views: [replaceToggle, savedButton, findField, caseButton, wordButton, regexButton, countLabel, previousButton, nextButton, doneButton])
        // The Replace field lines up under the Find field.
        let indent = NSView()
        indent.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for view in [indent, replaceField, replaceButton, replaceAllButton, previewButton] { replaceRow.addArrangedSubview(view) }
        for row in [findRow, replaceRow] {
            row.orientation = .horizontal
            row.spacing = 6
            row.setHuggingPriority(.defaultHigh, for: .vertical)
        }
        findRow.setCustomSpacing(10, after: regexButton)
        findRow.alignment = .centerY
        replaceRow.alignment = .centerY
        // Room on the right for the buttons; the fields take the rest.
        let rightSpacer = NSView()
        replaceRow.addArrangedSubview(rightSpacer)
        let column = NSStackView(views: [findRow, replaceRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            findRow.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: -10),
            replaceField.widthAnchor.constraint(equalTo: findField.widthAnchor),
            replaceField.leadingAnchor.constraint(equalTo: findField.leadingAnchor),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        showsReplace = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Find and Replace"))
        let options = Self.options
        caseButton.state = options.caseSensitive ? .on : .off
        wordButton.state = options.wholeWord ? .on : .off
        regexButton.state = options.regex ? .on : .off
        NotificationCenter.default.addObserver(self, selector: #selector(textDidChange(_:)), name: NSText.didChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override var isFlipped: Bool { false }

    // MARK: Searching

    var options: SearchOptions {
        SearchOptions(caseSensitive: caseButton.state == .on, wholeWord: wordButton.state == .on, regex: regexButton.state == .on)
    }

    /// The current search, or nil (empty query, or a pattern that doesn't compile).
    var search: TextSearch? {
        try? TextSearch(query: findField.stringValue, options: options)
    }

    @objc private func queryChanged(_ sender: Any?) {
        Self.sharedQuery = findField.stringValue
        scheduleSearch(select: true)
    }

    @objc private func optionChanged(_ sender: Any?) {
        Self.options = options
        scheduleSearch(select: true)
    }

    @objc private func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === textView else { return }
        editCount += 1
        guard !isHidden else { return }
        scheduleSearch(select: false)
    }

    /// Searches soon (right away for small texts; after a pause for big ones).
    func scheduleSearch(select: Bool) {
        pendingSearch?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.searchNow(select: select) } }
        pendingSearch = work
        let length = textView?.string.utf16.count ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + (length > 1_000_000 ? 0.25 : 0.03), execute: work)
    }

    /// Finds every match and highlights them; with `select`, moves to the first match after
    /// the cursor (as you type, like Safari and Xcode). `completion` runs when the matches are
    /// known: right away for most searches, later for one that goes on in the background.
    func searchNow(select: Bool, completion: (() -> Void)? = nil) {
        pendingSearch?.cancel()
        pendingSearch = nil
        backgroundSearch?.cancel()
        backgroundSearch = nil
        isSearching = false
        searchGeneration += 1
        clearHighlights()
        patternError = nil
        matches = []
        isTruncated = false
        guard let textView, !findField.stringValue.isEmpty else { updateCount(); completion?(); return }
        let search: TextSearch
        do {
            search = try TextSearch(query: findField.stringValue, options: options)
        } catch {
            patternError = String(localized: "Not a valid pattern")
            updateCount()
            completion?()
            return
        }
        let text = textView.string
        let limit = Self.maxMatches + 1
        let quick = search.ranges(in: text, limit: limit, shouldStop: TextSearch.deadline(after: Self.quickTime))
        guard quick.stopped else {
            finishSearch(quick.ranges, timedOut: false, select: select)
            completion?()
            return
        }
        // Too slow for one keystroke: go on in the background, from the start.
        isSearching = true
        countLabel.textColor = .secondaryLabelColor
        countLabel.stringValue = String(localized: "Searching…")
        let generation = searchGeneration
        let timeLimit = Self.timeLimit
        let work = Task.detached(priority: .userInitiated) {
            search.ranges(in: text, limit: limit, shouldStop: TextSearch.deadline(after: timeLimit))
        }
        backgroundSearch = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, generation == self.searchGeneration else { return }
            self.isSearching = false
            self.backgroundSearch = nil
            self.finishSearch(result.ranges, timedOut: result.stopped, select: select)
            completion?()
        }
    }

    /// Stops a search or Replace All that is still running (the bar is closing).
    func stopSearching() {
        pendingSearch?.cancel()
        pendingSearch = nil
        backgroundSearch?.cancel()
        backgroundSearch = nil
        searchGeneration += 1
        isSearching = false
    }

    /// For tests: searches and waits for a background search to finish.
    func searchAndWait() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            searchNow(select: false) { done.resume() }
        }
    }

    private func finishSearch(_ found: [NSRange], timedOut: Bool, select: Bool) {
        isTruncated = found.count > Self.maxMatches || (timedOut && !found.isEmpty)
        matches = Array(found.prefix(Self.maxMatches))
        if timedOut && found.isEmpty { patternError = String(localized: "Too slow: try a simpler pattern") }
        highlight()
        if select, let textView, !matches.isEmpty {
            let from = textView.selectedRange().location
            let next = matches.first { $0.location >= from } ?? matches[0]
            reveal(next, indicate: false)
        }
        updateCount()
    }

    private func highlight() {
        guard let layoutManager = textView?.layoutManager else { return }
        let theme = Theme.current(for: effectiveAppearance)
        let color = theme.accent.withAlphaComponent(theme.isDark ? 0.28 : 0.2)
        for range in matches { layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range) }
    }

    func clearHighlights() {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (textView.string as NSString).length))
    }

    /// Index of the match that is selected now, if any.
    private var currentIndex: Int? {
        guard let selection = textView?.selectedRange() else { return nil }
        return matches.firstIndex(of: selection)
    }

    private func updateCount() {
        let text: String
        if let patternError {
            text = patternError
            countLabel.textColor = .systemRed
        } else {
            countLabel.textColor = .secondaryLabelColor
            if findField.stringValue.isEmpty {
                text = ""
            } else if matches.isEmpty {
                text = String(localized: "No results")
            } else {
                let total = matches.count.formatted() + (isTruncated ? "+" : "")
                text = currentIndex.map { String(localized: "\($0 + 1) of \(total)") } ?? String(localized: "\(total) found")
            }
        }
        countLabel.stringValue = text
        countLabel.setAccessibilityValue(text)
        let hasMatches = !matches.isEmpty
        previousButton.isEnabled = hasMatches
        nextButton.isEnabled = hasMatches
        replaceAllButton.isEnabled = hasMatches
        replaceButton.isEnabled = hasMatches
        previewButton.isEnabled = hasMatches
    }

    private func reveal(_ range: NSRange, indicate: Bool) {
        guard let textView else { return }
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        if indicate { textView.showFindIndicator(for: range) }
        updateCount()
    }

    // MARK: Moving

    @objc func findNext(_ sender: Any?) { move(forward: true) }
    @objc func findPrevious(_ sender: Any?) { move(forward: false) }

    /// ⌘G / ⇧⌘G (also with the bar closed: the last search).
    func move(forward: Bool) {
        MacroRecorder.shared.recordFind(self, forward: forward)
        SavedSearches.used(currentSearch)
        if pendingSearch != nil || matches.isEmpty || isSearching {
            searchNow(select: false) { [weak self] in self?.moveNow(forward: forward) }
        } else {
            moveNow(forward: forward)
        }
    }

    private func moveNow(forward: Bool) {
        guard let textView, !matches.isEmpty else { NSSound.beep(); return }
        let selection = textView.selectedRange()
        let target: NSRange
        if forward {
            target = matches.first { $0.location > selection.location || ($0.location == selection.location && selection.length == 0) }
                ?? matches[0]
        } else {
            target = matches.last { $0.location < selection.location } ?? matches[matches.count - 1]
        }
        reveal(target, indicate: true)
    }

    // MARK: Replacing

    @objc func replaceCurrent(_ sender: Any?) {
        guard let textView, let search, let index = currentIndex else { move(forward: true); return }
        let range = matches[index]
        let replacement = search.replacement(for: range, in: textView.string, template: replaceField.stringValue)
        // One undo step per Replace (NSTextView would merge them, like typing).
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.undoManager?.setActionName(String(localized: "Replace"))
        textView.setSelectedRange(NSRange(location: range.location + (replacement as NSString).length, length: 0))
        searchNow(select: false) { [weak self] in self?.moveNow(forward: true) }
    }

    @objc func replaceAll(_ sender: Any?) {
        guard let textView, let search, !isSearching else { NSSound.beep(); return }
        SavedSearches.used(currentSearch)
        let text = textView.string, template = replaceField.stringValue
        let quick = search.replacingMatches(in: text, with: template, shouldStop: TextSearch.deadline(after: Self.quickTime))
        guard quick.stopped else { applyReplaceAll(quick.text, count: quick.count); return }
        // A big text or a slow pattern: replace in the background, then apply it if nothing
        // was typed meanwhile.
        isSearching = true
        countLabel.textColor = .secondaryLabelColor
        countLabel.stringValue = String(localized: "Replacing…")
        let edits = editCount, generation = searchGeneration, timeLimit = Self.timeLimit
        let work = Task.detached(priority: .userInitiated) {
            search.replacingMatches(in: text, with: template, shouldStop: TextSearch.deadline(after: timeLimit))
        }
        backgroundSearch = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, generation == self.searchGeneration else { return }
            self.isSearching = false
            self.backgroundSearch = nil
            if result.stopped {
                NSSound.beep()
                self.countLabel.textColor = .systemRed
                self.countLabel.stringValue = String(localized: "Too slow: nothing replaced")
            } else if edits != self.editCount {
                self.searchNow(select: false)       // the text changed meanwhile; start again
            } else {
                self.applyReplaceAll(result.text, count: result.count)
            }
        }
    }

    private func applyReplaceAll(_ text: String, count: Int) {
        guard count > 0 else { NSSound.beep(); return }
        replaceAllText?(text, String(localized: "Replace All"))
        searchNow(select: false)
        countLabel.stringValue = String(localized: "Replaced \(count.formatted())")
    }

    // MARK: Saved searches and preview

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
        Self.options = search.options
        Self.sharedQuery = search.query
        if !search.replacement.isEmpty { showsReplace = true }
        searchNow(select: true)
    }

    /// Replace ▸ Preview…: every change listed before it's made.
    @objc func previewReplacements(_ sender: Any?) {
        if pendingSearch != nil { searchNow(select: false) }
        guard let textView, let search, !matches.isEmpty, !isSearching else { NSSound.beep(); return }
        SavedSearches.used(currentSearch)
        let index = lineIndex?() ?? LineIndex(textView.string)
        guard let sheet = ReplacePreviewSheet(textView: textView, search: search, matches: matches,
                                              template: replaceField.stringValue, lineIndex: index),
              let sheetWindow = sheet.window else { return }
        sheet.onReplaced = { [weak self] count in
            self?.searchNow(select: false)
            self?.countLabel.stringValue = String(localized: "Replaced \(count.formatted())")
        }
        previewSheet = sheet
        if let window { window.beginSheet(sheetWindow) { [weak self] _ in self?.previewSheet = nil } } else { sheet.showWindow(nil) }
    }

    // MARK: Closing and keys

    @objc func done(_ sender: Any?) { onClose?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if control === replaceField { replaceCurrent(nil); return true }
            move(forward: !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
            return true
        case #selector(NSResponder.cancelOperation(_:)):   // Esc
            onClose?()
            return true
        default:
            return false
        }
    }
}
