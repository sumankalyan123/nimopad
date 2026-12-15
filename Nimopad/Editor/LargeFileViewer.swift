import AppKit
import NimoCore

/// Large-file mode: files over the size limit (Settings, 50 MB by default) open here
/// instead of the normal editor. Lines are read from the memory-mapped file only when they
/// scroll into view, so a multi-GB log opens in a moment. Read-only, with Find and Go to Line.
@MainActor
final class LargeFileViewer: NSView, NSSearchFieldDelegate {
    let file: LargeTextFile
    let textView: LargeFileTextView
    let findField = NSSearchField()
    let infoLabel = NSTextField(labelWithString: "")
    let findStatus = NSTextField(labelWithString: "")
    private let scroller = NSScroller()
    /// Sideways, for lines wider than the window (the trackpad works too).
    let horizontalScroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 200, height: 15))
    private let caseButton = ToggleButton()
    /// The banner's icon: a log, or a big file.
    private let bannerIcon = NSImageView()
    private var bannerSymbol = ""
    // Read by deinit, which may run on any thread; cancelling a task is safe from anywhere.
    nonisolated(unsafe) private var indexTask: Task<Void, Never>?
    nonisolated(unsafe) private var findTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    /// Called when the visible line or the index changes (status bar).
    var onChange: (() -> Void)?
    /// "Open as Text" was clicked (the document reopens fully in the normal editor).
    var onOpenAsText: (() -> Void)?
    /// The file was replaced or got shorter (a rotated log): the tab must read it again.
    var onReload: (() -> Void)?

    // Log tools: a second bar under the banner.
    let filterField = NSSearchField()
    let filterModePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let filterRegexButton = ToggleButton(title: ".*", target: nil, action: nil)
    let filterStatus = NSTextField(labelWithString: "")
    let followButton = ToggleButton()
    let jumpButton = NSButton(title: String(localized: "Jump to Time…"), target: nil, action: nil)
    nonisolated(unsafe) private var filterTask: Task<Void, Never>?
    private var followTimer: Timer?
    /// Files being followed, so a viewer made again (after a rotation) keeps following.
    static var followedFiles: Set<URL> = []

    /// Up to this size, the banner offers to open the file in the normal editor anyway.
    static let openAsTextLimit = 300 * 1024 * 1024

    init(file: LargeTextFile) {
        self.file = file
        textView = LargeFileTextView(file: file)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        if file.url.pathExtension.lowercased() == "log" { textView.showsLevels = true; decidedIfLog = true }
        build()
        startIndexing()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    deinit {
        // No main-actor work here: deinit may run on another thread. The timers stop
        // themselves once the viewer is gone.
        indexTask?.cancel()
        findTask?.cancel()
        filterTask?.cancel()
    }

    private func build() {
        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        let icon = bannerIcon
        icon.contentTintColor = .secondaryLabelColor
        infoLabel.font = .systemFont(ofSize: 12)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        findField.placeholderString = String(localized: "Find in this file")
        findField.font = .systemFont(ofSize: 12)
        findField.sendsWholeSearchString = true
        findField.delegate = self
        findField.target = self
        findField.action = #selector(findNext(_:))
        findField.setAccessibilityLabel(String(localized: "Find in large file"))
        caseButton.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: "Match Case")
        caseButton.setButtonType(.pushOnPushOff)
        caseButton.bezelStyle = .accessoryBarAction
        caseButton.toolTip = String(localized: "Match Case")
        let previous = NSButton(image: NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous")!,
                                target: self, action: #selector(findPrevious(_:)))
        let next = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next")!,
                            target: self, action: #selector(findNext(_:)))
        for button in [previous, next] { button.bezelStyle = .accessoryBarAction; button.isBordered = true }
        previous.toolTip = String(localized: "Previous (⇧⌘G)")
        next.toolTip = String(localized: "Next (⌘G)")
        findStatus.font = .systemFont(ofSize: 11)
        findStatus.textColor = .secondaryLabelColor

        var bannerViews: [NSView] = [icon, infoLabel]
        if file.byteCount <= Self.openAsTextLimit {
            let openButton = NSButton(title: String(localized: "Open as Text"), target: self, action: #selector(openAsText(_:)))
            openButton.bezelStyle = .accessoryBarAction
            openButton.isBordered = true
            openButton.font = .systemFont(ofSize: 11)
            openButton.toolTip = String(localized: "Load the whole file into the normal editor so you can edit it (uses more memory)")
            bannerViews.append(openButton)
        }
        let left = NSStackView(views: bannerViews)
        let right = NSStackView(views: [findStatus, findField, caseButton, previous, next])
        for stack in [left, right] {
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            banner.addSubview(stack)
        }

        let logBar = buildLogBar()
        addSubview(logBar)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.onScroll = { [weak self] in self?.updateScroller(); self?.onChange?() }
        textView.contextMenuForLine = { [weak self] line in self?.contextMenu(forLine: line) }
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.scrollerStyle = .overlay
        scroller.knobStyle = .default
        scroller.target = self
        scroller.action = #selector(scrollerMoved(_:))
        scroller.isEnabled = true
        scroller.setAccessibilityLabel(String(localized: "Scroll through the file"))

        addSubview(banner)
        addSubview(textView)
        addSubview(scroller)
        horizontalScroller.translatesAutoresizingMaskIntoConstraints = false
        horizontalScroller.scrollerStyle = .overlay
        horizontalScroller.target = self
        horizontalScroller.action = #selector(horizontalScrollerMoved(_:))
        horizontalScroller.isEnabled = true
        horizontalScroller.isHidden = true
        horizontalScroller.setAccessibilityLabel(String(localized: "Scroll sideways"))
        addSubview(horizontalScroller)
        textView.onHorizontalChange = { [weak self] in self?.updateHorizontalScroller() }
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: topAnchor),
            banner.leadingAnchor.constraint(equalTo: leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: 36),
            left.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            left.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            right.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            findField.widthAnchor.constraint(equalToConstant: 180),
            logBar.topAnchor.constraint(equalTo: banner.bottomAnchor),
            logBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            logBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            logBar.heightAnchor.constraint(equalToConstant: 32),
            textView.topAnchor.constraint(equalTo: logBar.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroller.topAnchor.constraint(equalTo: textView.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: textView.bottomAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroller.widthAnchor.constraint(equalToConstant: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)),
            horizontalScroller.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            horizontalScroller.trailingAnchor.constraint(equalTo: scroller.leadingAnchor),
            horizontalScroller.bottomAnchor.constraint(equalTo: textView.bottomAnchor),
            horizontalScroller.heightAnchor.constraint(equalToConstant: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Large file viewer"))
        updateInfo()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 35, width: bounds.width, height: 1).fill()   // under the 36 pt banner (flipped view)
        NSRect(x: 0, y: 67, width: bounds.width, height: 1).fill()   // under the 32 pt log bar
    }

    override var isFlipped: Bool { true }

    // MARK: Index

    private func startIndexing() {
        let file = self.file
        indexTask = Task.detached(priority: .userInitiated) {
            file.buildIndex(isCancelled: { Task.isCancelled })
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }   // the viewer is gone
            MainActor.assumeIsolated { self.indexTick() }
        }
    }

    /// While lines are being counted: redraw, update the banner and scroller.
    private func indexTick() {
        decideIfLog()
        textView.needsDisplay = true
        updateInfo()
        updateScroller()
        onChange?()
        if file.isIndexed {
            refreshTimer?.invalidate()
            refreshTimer = nil
            if pendingFilter { applyFilter(nil) }
            if Self.followedFiles.contains(file.url.standardizedFileURL), !isFollowing { isFollowing = true }
        }
    }

    // MARK: Log tools

    private var decidedIfLog = false
    /// Logs (a .log name, or levels and times in the first lines) get coloured levels.
    private func decideIfLog() {
        guard !decidedIfLog, file.isIndexed || file.lineCount > 200 else { return }
        decidedIfLog = true
        let sample = (0..<min(200, file.lineCount)).map { file.line($0, maxLength: 300) }
        let levels = sample.filter { LogLine.level(in: $0) != nil }.count
        let times = sample.filter { LogLine.date(in: $0) != nil }.count
        textView.showsLevels = levels >= max(3, sample.count / 10) || times >= max(3, sample.count / 2)
    }

    private func buildLogBar() -> NSView {
        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        filterField.placeholderString = String(localized: "Filter lines")
        filterField.font = .systemFont(ofSize: 12)
        filterField.sendsWholeSearchString = true
        filterField.target = self
        filterField.action = #selector(applyFilter(_:))
        filterField.setAccessibilityLabel(String(localized: "Filter lines"))
        filterModePopUp.addItems(withTitles: [String(localized: "Show matching lines"), String(localized: "Hide matching lines")])
        filterModePopUp.controlSize = .small
        filterModePopUp.font = .systemFont(ofSize: 11)
        filterModePopUp.target = self
        filterModePopUp.action = #selector(applyFilter(_:))
        filterModePopUp.setAccessibilityLabel(String(localized: "Filter mode"))
        filterRegexButton.setButtonType(.pushOnPushOff)
        filterRegexButton.bezelStyle = .accessoryBarAction
        filterRegexButton.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        filterRegexButton.toolTip = String(localized: "Regular Expression")
        filterRegexButton.setAccessibilityLabel(String(localized: "Regular Expression"))
        filterRegexButton.target = self
        filterRegexButton.action = #selector(applyFilter(_:))
        filterStatus.font = .systemFont(ofSize: 11)
        filterStatus.textColor = .secondaryLabelColor
        filterStatus.lineBreakMode = .byTruncatingTail
        filterStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        jumpButton.bezelStyle = .accessoryBarAction
        jumpButton.font = .systemFont(ofSize: 11)
        jumpButton.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        jumpButton.imagePosition = .imageLeading
        jumpButton.target = self
        jumpButton.action = #selector(jumpToTime(_:))
        jumpButton.toolTip = String(localized: "Go to the first line at or after a time")
        followButton.titles = (String(localized: "Following"), String(localized: "Follow"))
        followButton.image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: nil)
        followButton.imagePosition = .imageLeading
        followButton.setButtonType(.pushOnPushOff)
        followButton.bezelStyle = .accessoryBarAction
        followButton.font = .systemFont(ofSize: 11)
        followButton.target = self
        followButton.action = #selector(toggleFollow(_:))
        followButton.toolTip = String(localized: "Show new lines as they're added, like tail -f")
        let left = NSStackView(views: [filterField, filterModePopUp, filterRegexButton, filterStatus])
        let right = NSStackView(views: [jumpButton, followButton])
        for stack in [left, right] {
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            left.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            right.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            filterField.widthAnchor.constraint(equalToConstant: 200),
        ])
        return bar
    }

    // MARK: Filter

    /// Filter is waiting for the lines to be counted.
    private var pendingFilter = false
    /// True while a filter is being worked out (tests wait for it).
    var isFiltering: Bool { filterTask != nil }

    // MARK: Right-click

    /// Copy, and show or hide the lines like the one clicked (its numbers, times and ids may
    /// differ: one "Timeout after 3000ms" finds every timeout).
    func contextMenu(forLine line: Int) -> NSMenu {
        let menu = NSMenu()
        let count = textView.selection.map { $0.count } ?? 1
        menu.addItem(ClosureMenuItem(title: count > 1 ? String(localized: "Copy \(count.formatted()) Lines") : String(localized: "Copy Line")) {
            [weak self] in self?.textView.copy(nil)
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: String(localized: "Show Only Lines Like This")) { [weak self] in self?.filter(like: line, hiding: false) })
        menu.addItem(ClosureMenuItem(title: String(localized: "Hide Lines Like This")) { [weak self] in self?.filter(like: line, hiding: true) })
        if !filterField.stringValue.isEmpty {
            menu.addItem(ClosureMenuItem(title: String(localized: "Show All Lines")) { [weak self] in
                self?.filterField.stringValue = ""
                self?.applyFilter(nil)
            })
        }
        return menu
    }

    /// Filters by a pattern made from `line` (shown in the filter box, so it can be edited).
    func filter(like line: Int, hiding: Bool) {
        let text = file.line(line, maxLength: 400)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { NSSound.beep(); return }
        filterField.stringValue = SimilarLines.pattern(for: text)
        filterRegexButton.state = .on
        filterModePopUp.selectItem(at: hiding ? 1 : 0)
        applyFilter(nil)
    }

    @objc func applyFilter(_ sender: Any?) {
        filterTask?.cancel()
        filterTask = nil
        let query = filterField.stringValue
        let keepLine = textView.currentLine
        guard !query.isEmpty else {
            pendingFilter = false
            textView.filter = nil
            filterStatus.stringValue = ""
            scrollKeeping(line: keepLine)
            return
        }
        guard file.isIndexed else {
            pendingFilter = true
            filterStatus.stringValue = String(localized: "Counting lines first…")
            return
        }
        pendingFilter = false
        let options = SearchOptions(caseSensitive: false, wholeWord: false, regex: filterRegexButton.state == .on)
        if options.regex, (try? TextSearch(query: query, options: options)) == nil {
            filterStatus.stringValue = String(localized: "Not a valid pattern")
            return
        }
        let hides = filterModePopUp.indexOfSelectedItem == 1
        let file = self.file
        filterStatus.stringValue = String(localized: "Filtering…")
        filterTask = Task { [weak self] in
            let matches = await Task.detached(priority: .userInitiated) {
                file.lines(matching: query, options: options, limit: Self.maxFilterMatches, isCancelled: { Task.isCancelled })
            }.value
            guard let self, !Task.isCancelled, let matches else { return }
            self.filterTask = nil
            self.textView.filter = LineFilter(matches: matches, hides: hides)
            self.updateFilterStatus()
            self.scrollKeeping(line: keepLine)
        }
    }

    nonisolated static let maxFilterMatches = 5_000_000

    /// Waits for a filter being worked out (tests).
    func waitForFilter() async { await filterTask?.value }

    private func updateFilterStatus() {
        guard let filter = textView.filter else { filterStatus.stringValue = ""; return }
        let shown = filter.rowCount(lineCount: file.lineCount).formatted()
        let total = file.lineCount.formatted()
        filterStatus.stringValue = String(localized: "\(shown) of \(total) lines")
            + (filter.matches.count >= Self.maxFilterMatches ? " " + String(localized: "(first 5,000,000 matches)") : "")
    }

    /// Clears the filter (Find or Go to Line went to a line it hides).
    func clearFilter() {
        guard textView.filter != nil || !filterField.stringValue.isEmpty else { return }
        filterTask?.cancel()
        filterTask = nil
        filterField.stringValue = ""
        textView.filter = nil
        filterStatus.stringValue = ""
    }

    private func scrollKeeping(line: Int) {
        let row = textView.row(forLine: line)
        textView.scroll(toLine: row - textView.visibleRows / 3)
        updateScroller()
        textView.needsDisplay = true
        onChange?()
    }

    // MARK: Follow

    var isFollowing = false {
        didSet {
            followButton.state = isFollowing ? .on : .off
            let url = file.url.standardizedFileURL
            if isFollowing { Self.followedFiles.insert(url) } else { Self.followedFiles.remove(url) }
            followTimer?.invalidate()
            followTimer = nil
            guard isFollowing else { updateInfo(); return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { _ = self.refreshFromDisk() }
            }
            RunLoop.main.add(timer, forMode: .common)
            followTimer = timer
            _ = refreshFromDisk()
            scrollToEnd()
            updateInfo()
        }
    }

    @objc func toggleFollow(_ sender: Any?) { isFollowing.toggle() }

    private func scrollToEnd() {
        textView.selection = nil
        textView.scroll(toLine: textView.rowCount)
        updateScroller()
    }

    /// Reads what was added to the file since it was opened. Returns false if the file was
    /// replaced or got shorter (the tab must open it again; `onReload` is called when following).
    @discardableResult
    func refreshFromDisk() -> Bool {
        guard file.isIndexed, !isGrowing else { return true }
        switch file.extend() {
        case .unchanged:
            return true
        case .shrank:
            if isFollowing { followTimer?.invalidate(); followTimer = nil; onReload?() }
            return false
        case .grew:
            isGrowing = true
            let file = self.file
            let previousCount = max(file.lineCount - 1, 0)    // the old last line may have grown too
            let query = filterField.stringValue
            let options = SearchOptions(regex: filterRegexButton.state == .on)
            let filtered = textView.filter
            Task { [weak self] in
                let newMatches: [Int]? = await Task.detached(priority: .userInitiated) {
                    file.buildIndex()
                    guard filtered != nil, !query.isEmpty else { return nil }
                    return file.lines(matching: query, options: options, from: previousCount)
                }.value
                guard let self else { return }
                self.isGrowing = false
                if var filter = self.textView.filter, let newMatches {
                    filter.matches.removeAll { $0 >= previousCount }
                    filter.matches += newMatches
                    self.textView.filter = filter
                    self.updateFilterStatus()
                }
                let wasAtEnd = self.textView.topLine >= self.textView.maxTopLine - 1
                self.updateInfo()
                if self.isFollowing || wasAtEnd { self.scrollToEnd() }
                self.updateScroller()
                self.textView.needsDisplay = true
                self.onChange?()
            }
            return true
        }
    }
    private var isGrowing = false

    /// Waits until new lines are read (tests).
    func waitForGrowth() async {
        while isGrowing { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Jump to time

    @objc func jumpToTime(_ sender: Any?) {
        guard file.isIndexed, let window else { NSSound.beep(); return }
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        picker.dateValue = LogLine.date(in: file.line(textView.currentLine, maxLength: 200)) ?? Date()
        picker.sizeToFit()
        let alert = NSAlert()
        alert.messageText = String(localized: "Jump to Time")
        alert.informativeText = String(localized: "Go to the first line at or after this time (for logs in time order).")
        alert.accessoryView = picker
        alert.addButton(withTitle: String(localized: "Go"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                self?.jump(to: picker.dateValue)
            }
        }
    }

    /// Goes to the first line at or after `date` (bisection in the background).
    func jump(to date: Date, completion: (@MainActor (Int?) -> Void)? = nil) {
        let file = self.file
        Task { [weak self] in
            let line = await Task.detached(priority: .userInitiated) {
                LogLine.firstLine(atOrAfter: date, lineCount: file.lineCount) { file.line($0, maxLength: 200) }
            }.value
            guard let self else { return }
            if let line {
                self.goTo(line: line)
            } else {
                NSSound.beep()
            }
            completion?(line)
        }
    }

    /// Waits until every line is indexed (tests).
    func waitUntilIndexed() async {
        await indexTask?.value
        decideIfLog()
        updateInfo()
        updateScroller()
    }

    /// Set when the file is here for one very long line rather than its size (its length).
    var longLine: Int? { didSet { updateInfo() } }

    private func updateInfo() {
        let size = ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file)
        let lines = file.lineCount.formatted()
        if let longLine {
            infoLabel.stringValue = String(localized: "Read-only · one line is \(longLine.formatted()) characters long")
            infoLabel.toolTip = String(localized: "Opened in the fast viewer: the editor takes seconds to lay out a line this long. Lines are shown up to 4,000 characters; Find searches all of it. Open as Text to edit (slow).")
            return
        }
        let symbol = textView.showsLevels ? "doc.text.magnifyingglass" : "bolt.horizontal.circle"
        if bannerSymbol != symbol {
            bannerSymbol = symbol
            bannerIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        if file.isIndexed {
            let kind = textView.showsLevels ? String(localized: "Log, read-only") : String(localized: "Large file, read-only")
            infoLabel.stringValue = "\(kind) · \(size) · " + String(localized: "\(lines) lines")
                + (isFollowing ? " · " + String(localized: "following") : "")
        } else {
            infoLabel.stringValue = String(localized: "Large file, read-only · \(size) · counting lines \(Int(file.indexProgress * 100))%")
        }
        infoLabel.toolTip = String(localized: "Opened in large-file mode for speed: lines load as you scroll. \(file.encoding.label). Lines longer than 4,000 characters are shown cut short (…); Find and Copy use the whole line.")
    }

    // MARK: Scrolling

    private func updateScroller() {
        let total = max(textView.rowCount, 1)
        let rows = textView.visibleRows
        scroller.knobProportion = CGFloat(min(1, Double(rows) / Double(total)))
        let maxTop = textView.maxTopLine
        scroller.doubleValue = maxTop > 0 ? min(1, Double(textView.topLine) / Double(maxTop)) : 0
        scroller.isHidden = total <= rows
    }

    private func updateHorizontalScroller() {
        let overflow = textView.contentWidth - textView.textAreaWidth
        horizontalScroller.isHidden = overflow <= 1
        guard overflow > 1 else { return }
        horizontalScroller.knobProportion = max(0.05, textView.textAreaWidth / textView.contentWidth)
        horizontalScroller.doubleValue = min(1, textView.horizontalOffset / overflow)
    }

    @objc private func horizontalScrollerMoved(_ sender: NSScroller) {
        let overflow = max(0, textView.contentWidth - textView.textAreaWidth)
        switch sender.hitPart {
        case .decrementPage: textView.horizontalOffset -= textView.textAreaWidth * 0.8
        case .incrementPage: textView.horizontalOffset += textView.textAreaWidth * 0.8
        default: textView.horizontalOffset = sender.doubleValue * overflow
        }
    }

    @objc private func scrollerMoved(_ sender: NSScroller) {
        let rows = textView.visibleRows
        switch sender.hitPart {
        case .decrementPage: textView.scroll(toLine: textView.topLine - rows)
        case .incrementPage: textView.scroll(toLine: textView.topLine + rows)
        default:
            textView.scroll(toLine: Int((sender.doubleValue * Double(textView.maxTopLine)).rounded()))
        }
    }

    /// Shows line `line` (0-based) near the top and selects it.
    func goTo(line: Int) {
        let target = min(max(0, line), max(file.lineCount - 1, 0))
        if let filter = textView.filter, filter.isMatch(target) == filter.hides { clearFilter() }   // a hidden line
        let row = textView.row(forLine: target)
        textView.selection = row...row
        textView.highlight = nil
        textView.scroll(toLine: row - textView.visibleRows / 3)
        updateScroller()
        window?.makeFirstResponder(textView)
        onChange?()
    }

    @objc private func openAsText(_ sender: Any?) { onOpenAsText?() }

    // MARK: Find

    func focusFind() {
        window?.makeFirstResponder(findField)
        findField.currentEditor()?.selectAll(nil)
    }

    @objc func findNext(_ sender: Any?) { find(forward: true) }
    @objc func findPrevious(_ sender: Any?) { find(forward: false) }

    /// Searches from the current match (or the top visible line). `completion` is for tests.
    func find(forward: Bool, completion: (@MainActor (LargeTextFile.Hit?) -> Void)? = nil) {
        let query = findField.stringValue
        guard !query.isEmpty else { completion?(nil); return }
        findTask?.cancel()
        let file = self.file
        let caseSensitive = caseButton.state == .on
        let start: Int
        if let hit = textView.highlight?.hit {
            start = forward ? hit.byteOffset + 1 : hit.byteOffset
        } else {
            start = file.byteRange(ofLine: textView.currentLine)?.lowerBound ?? 0
        }
        let from = min(start, file.byteCount)
        findStatus.stringValue = String(localized: "Searching…")
        findTask = Task { [weak self] in
            let hit = await Task.detached(priority: .userInitiated) {
                file.find(query, from: from, forward: forward, caseSensitive: caseSensitive, isCancelled: { Task.isCancelled })
            }.value
            guard let self, !Task.isCancelled else { return }
            if let hit {
                self.findStatus.stringValue = String(localized: "Line \((hit.line + 1).formatted())")
                if let filter = self.textView.filter, filter.isMatch(hit.line) == filter.hides { self.clearFilter() }
                self.textView.selection = nil
                self.textView.highlight = (hit, file.characterRange(of: hit))
                let row = self.textView.row(forLine: hit.line)
                if row < self.textView.topLine || row >= self.textView.topLine + self.textView.visibleRows - 1 {
                    self.textView.scroll(toLine: row - self.textView.visibleRows / 3)
                }
                self.textView.revealHighlight()
                self.textView.needsDisplay = true
                self.onChange?()
            } else {
                self.findStatus.stringValue = String(localized: "Not found")
                NSSound.beep()
            }
            completion?(hit)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            find(forward: !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            window?.makeFirstResponder(self.textView)
            return true
        default:
            return false
        }
    }

    /// ⌘F / ⌘G / ⇧⌘G from the Edit ▸ Find menu.
    override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        switch NSTextFinder.Action(rawValue: tag) {
        case .nextMatch: findNext(sender)
        case .previousMatch: findPrevious(sender)
        default: focusFind()
        }
    }
}

/// Draws only the visible lines of a large file, with line numbers. Click selects a line,
/// Shift-click a range of lines; ⌘C copies them.
@MainActor
final class LargeFileTextView: NSView {
    let file: LargeTextFile
    private(set) var topLine = 0
    private var xOffset: CGFloat = 0
    private var scrollRemainder: CGFloat = 0
    /// Width of the widest line drawn so far (for the horizontal scroller).
    private(set) var contentWidth: CGFloat = 0
    var onHorizontalChange: (() -> Void)?
    var textAreaWidth: CGFloat { max(1, bounds.width - gutterWidth - 10) }

    /// How far the text is scrolled sideways (kept within the widest line).
    var horizontalOffset: CGFloat {
        get { xOffset }
        set {
            xOffset = min(max(0, newValue), max(0, contentWidth - textAreaWidth + 20))
            needsDisplay = true
            onHorizontalChange?()
        }
    }
    /// Selected rows (0-based; the same as lines unless a filter is on).
    var selection: ClosedRange<Int>? { didSet { needsDisplay = true } }

    /// Only some lines shown (Filter): rows map to file lines through it.
    var filter: LineFilter? {
        didSet { selection = nil; needsDisplay = true }
    }
    /// Colour error, warning and debug lines (logs).
    var showsLevels = false { didSet { needsDisplay = true } }
    /// Rows to show: every line, or the filtered ones.
    var rowCount: Int { filter?.rowCount(lineCount: file.lineCount) ?? file.lineCount }
    /// The file line shown in `row`.
    func line(forRow row: Int) -> Int? {
        if let filter { return filter.line(forRow: row, lineCount: file.lineCount) }
        return row >= 0 && row < file.lineCount ? row : nil
    }
    /// The row showing `line` (the next one if that line is filtered out).
    func row(forLine line: Int) -> Int { filter?.row(forLine: line) ?? line }
    /// The file line of the selection, or of the top row.
    var currentLine: Int { line(forRow: selection?.lowerBound ?? topLine) ?? 0 }
    /// The current Find match.
    var highlight: (hit: LargeTextFile.Hit, range: NSRange?)? {
        didSet { highlightedLine = Self.lineText(for: highlight, in: file, maxLength: maxLineLength); needsDisplay = true }
    }
    /// What's drawn for the match's line, and where the match is in it.
    private var highlightedLine: (text: String, range: NSRange)?

    /// Lines are drawn up to `maxLength` characters; a match further along a long line shows
    /// the line from shortly before the match instead ("… text"), so it can be seen.
    static func lineText(for highlight: (hit: LargeTextFile.Hit, range: NSRange?)?, in file: LargeTextFile,
                         maxLength: Int) -> (text: String, range: NSRange)? {
        guard let highlight, let range = highlight.range else { return nil }
        if NSMaxRange(range) <= maxLength {
            return (file.line(highlight.hit.line, maxLength: maxLength), range)
        }
        guard let window = file.text(around: highlight.hit, contextBefore: 200, maxLength: maxLength) else { return nil }
        return ("… " + window.text, NSRange(location: window.match.location + 2, length: window.match.length))
    }
    var onScroll: (() -> Void)?

    var font: NSFont { EditorSettings.editorFont }
    var lineHeight: CGFloat { (font.ascender - font.descender + font.leading) * EditorSettings.lineHeight }
    var visibleRows: Int { max(1, Int(bounds.height / lineHeight)) }
    private let maxLineLength = 4_000

    init(file: LargeTextFile) {
        self.file = file
        super.init(frame: .zero)
        clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: EditorSettings.didChange, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Large file contents"))
    }

    /// VoiceOver reads the lines on screen (the file is read-only, and far too big to hand
    /// over whole).
    override func accessibilityValue() -> Any? {
        let last = min(topLine + visibleRows, rowCount)
        guard topLine < last else { return "" }
        return (topLine..<last).compactMap { line(forRow: $0) }.map { file.line($0, maxLength: 1_000) }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    @objc private func settingsChanged() { needsDisplay = true }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }

    private var gutterWidth: CGFloat {
        let digits = max(4, String(max(file.lineCount, 1)).count)
        return CGFloat(digits) * (font.maximumAdvancement.width) * 0.75 + 24
    }

    /// The last line can scroll up to the top row but one (as far as the scroller goes too).
    var maxTopLine: Int { max(rowCount - visibleRows + 1, 0) }

    func scroll(toLine line: Int) {
        let newTop = min(max(0, line), maxTopLine)
        guard newTop != topLine else { return }
        topLine = newTop
        needsDisplay = true
        onScroll?()
    }

    /// Scrolls sideways so the Find match is visible.
    func revealHighlight() {
        guard let range = highlightedLine?.range else { return }
        let advance = font.maximumAdvancement.width * 0.6
        let x = CGFloat(range.location) * advance
        let width = bounds.width - gutterWidth - 30
        if x < xOffset || x > xOffset + width {
            contentWidth = max(contentWidth, x + width)
            horizontalOffset = x - width / 3
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.background.setFill()
        dirtyRect.intersection(bounds).fill()
        let gutter = gutterWidth
        theme.gutterBackground.setFill()
        NSRect(x: 0, y: 0, width: gutter, height: bounds.height).intersection(dirtyRect).fill()

        let font = self.font
        let height = lineHeight
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: max(font.pointSize - 2, 9), weight: .regular)
        let textAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme.text]
        let numberAttributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: theme.gutterText]
        let count = rowCount
        let baselineOffset = (height - (font.ascender - font.descender)) / 2
        let levelColours = showsLevels ? Self.levelColours(theme) : [:]

        NSGraphicsContext.saveGraphicsState()
        for row in 0...visibleRows {
            let index = topLine + row
            guard index < count, let line = line(forRow: index) else { break }
            let y = CGFloat(row) * height
            let rowRect = NSRect(x: gutter, y: y, width: bounds.width - gutter, height: height)
            if let selection, selection.contains(index) {
                theme.selection.setFill()
                rowRect.fill()
            } else if highlight?.hit.line == line {
                theme.currentLine.setFill()
                rowRect.fill()
            }
            let number = NSAttributedString(string: String(line + 1), attributes: numberAttributes)
            let numberSize = number.size()
            number.draw(at: NSPoint(x: gutter - 12 - numberSize.width, y: y + (height - numberSize.height) / 2))

            let isMatchLine = highlight?.hit.line == line && highlightedLine != nil
            let raw = (isMatchLine ? highlightedLine?.text : nil) ?? file.line(line, maxLength: maxLineLength)
            let text = raw.replacingOccurrences(of: "\t", with: "    ")
            let attributed = NSMutableAttributedString(string: text, attributes: textAttributes)
            if showsLevels, let found = LogLine.level(in: text), let colour = levelColours[found.level] {
                attributed.addAttribute(.foregroundColor, value: colour, range: NSRange(location: 0, length: attributed.length))
                attributed.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: found.range)
                if found.level >= .warning, !(selection?.contains(index) ?? false), highlight?.hit.line != line {
                    colour.withAlphaComponent(theme.isDark ? 0.10 : 0.07).setFill()
                    rowRect.fill()
                }
            }
            if isMatchLine, let range = highlightedLine?.range {
                let raw = raw as NSString
                let tabsBefore = raw.substring(to: min(range.location, raw.length)).filter { $0 == "\t" }.count
                let shifted = NSRange(location: range.location + tabsBefore * 3, length: range.length)
                if NSMaxRange(shifted) <= attributed.length {
                    attributed.addAttribute(.backgroundColor, value: theme.accent.withAlphaComponent(theme.isDark ? 0.45 : 0.3), range: shifted)
                }
            }
            let width = attributed.size().width + 20
            if width > widestDrawn { widestDrawn = width }
            NSGraphicsContext.current?.cgContext.saveGState()
            NSRect(x: gutter, y: y, width: bounds.width - gutter, height: height).clip()
            attributed.draw(at: NSPoint(x: gutter + 10 - xOffset, y: y + baselineOffset - 1))
            NSGraphicsContext.current?.cgContext.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        if widestDrawn > contentWidth {
            contentWidth = widestDrawn
            DispatchQueue.main.async { [weak self] in self?.onHorizontalChange?() }
        }
    }
    private var widestDrawn: CGFloat = 0

    // MARK: Input

    override func scrollWheel(with event: NSEvent) {
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : lineHeight
        scrollRemainder -= event.scrollingDeltaY * factor
        let lines = Int(scrollRemainder / lineHeight)
        if lines != 0 {
            scrollRemainder -= CGFloat(lines) * lineHeight
            scroll(toLine: topLine + lines)
        }
        let dx = event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : lineHeight)
        if dx != 0 { horizontalOffset = xOffset - dx }
    }

    /// The row under `point`.
    private func line(at point: NSPoint) -> Int {
        min(topLine + Int(point.y / lineHeight), max(rowCount - 1, 0))
    }

    static func levelColours(_ theme: Theme) -> [LogLine.Level: NSColor] {
        [.error: theme.isDark ? NSColor(red: 1, green: 0.45, blue: 0.42, alpha: 1) : NSColor(red: 0.78, green: 0.12, blue: 0.1, alpha: 1),
         .warning: theme.isDark ? NSColor(red: 0.98, green: 0.74, blue: 0.3, alpha: 1) : NSColor(red: 0.66, green: 0.4, blue: 0, alpha: 1),
         .debug: theme.gutterText, .trace: theme.gutterText]
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let clicked = line(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift), let current = selection {
            selection = min(current.lowerBound, clicked)...max(current.upperBound, clicked)
        } else {
            selection = clicked...clicked
        }
        highlight = nil
        onScroll?()
    }

    /// The right-click menu for a file line (set by the viewer).
    var contextMenuForLine: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard rowCount > 0 else { return nil }
        window?.makeFirstResponder(self)
        let row = line(at: convert(event.locationInWindow, from: nil))
        if !(selection?.contains(row) ?? false) { selection = row...row }
        guard let line = line(forRow: row) else { return nil }
        return contextMenuForLine?(line)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = selection?.lowerBound else { return }
        let point = convert(event.locationInWindow, from: nil)
        if point.y < 0 { scroll(toLine: topLine - 1) } else if point.y > bounds.height { scroll(toLine: topLine + 1) }
        let current = line(at: NSPoint(x: point.x, y: min(max(point.y, 0), bounds.height - 1)))
        selection = min(start, current)...max(start, current)
    }

    override func keyDown(with event: NSEvent) {
        let rows = visibleRows
        let command = event.modifierFlags.contains(.command)
        switch event.specialKey {
        case .upArrow?: command ? scroll(toLine: 0) : moveSelection(by: -1)
        case .downArrow?: command ? scroll(toLine: rowCount) : moveSelection(by: 1)
        case .pageUp?: scroll(toLine: topLine - rows)
        case .pageDown?: scroll(toLine: topLine + rows)
        case .home?: scroll(toLine: 0)
        case .end?: scroll(toLine: rowCount)
        default: super.keyDown(with: event)
        }
    }

    private func moveSelection(by delta: Int) {
        let current = selection?.lowerBound ?? topLine
        let next = min(max(0, current + delta), max(rowCount - 1, 0))
        selection = next...next
        if next < topLine { scroll(toLine: next) } else if next >= topLine + visibleRows - 1 { scroll(toLine: next - visibleRows + 2) }
        onScroll?()
    }

    /// ⌘C: copies the selected lines (up to 100,000 of them).
    @objc func copy(_ sender: Any?) {
        guard let selection else { NSSound.beep(); return }
        let upper = min(selection.upperBound, selection.lowerBound + 99_999)
        let text = (selection.lowerBound...upper).compactMap { line(forRow: $0) }.map { file.line($0, maxLength: .max) }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        guard rowCount > 0 else { return }
        selection = 0...(rowCount - 1)
    }
}
