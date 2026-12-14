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
    private let caseButton = NSButton()
    // Read by deinit, which may run on any thread; cancelling a task is safe from anywhere.
    nonisolated(unsafe) private var indexTask: Task<Void, Never>?
    nonisolated(unsafe) private var findTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    /// Called when the visible line or the index changes (status bar).
    var onChange: (() -> Void)?
    /// "Open as Text" was clicked (the document reopens fully in the normal editor).
    var onOpenAsText: (() -> Void)?

    /// Up to this size, the banner offers to open the file in the normal editor anyway.
    static let openAsTextLimit = 300 * 1024 * 1024

    init(file: LargeTextFile) {
        self.file = file
        textView = LargeFileTextView(file: file)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        build()
        startIndexing()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    deinit {
        // No main-actor work here: deinit may run on another thread. The refresh timer
        // stops itself once the viewer is gone.
        indexTask?.cancel()
        findTask?.cancel()
    }

    private func build() {
        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView(image: NSImage(systemSymbolName: "bolt.horizontal.circle", accessibilityDescription: nil) ?? NSImage())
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

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.onScroll = { [weak self] in self?.updateScroller(); self?.onChange?() }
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
            textView.topAnchor.constraint(equalTo: banner.bottomAnchor),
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
        textView.needsDisplay = true
        updateInfo()
        updateScroller()
        onChange?()
        if file.isIndexed {
            refreshTimer?.invalidate()
            refreshTimer = nil
        }
    }

    /// Waits until every line is indexed (tests).
    func waitUntilIndexed() async {
        await indexTask?.value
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
        if file.isIndexed {
            infoLabel.stringValue = String(localized: "Large file, read-only · \(size) · \(lines) lines")
        } else {
            infoLabel.stringValue = String(localized: "Large file, read-only · \(size) · counting lines \(Int(file.indexProgress * 100))%")
        }
        infoLabel.toolTip = String(localized: "Opened in large-file mode for speed: lines load as you scroll. \(file.encoding.label). Lines longer than 4,000 characters are shown cut short (…); Find and Copy use the whole line.")
    }

    // MARK: Scrolling

    private func updateScroller() {
        let total = max(file.lineCount, 1)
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
        textView.selection = target...target
        textView.highlight = nil
        textView.scroll(toLine: target - textView.visibleRows / 3)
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
            start = file.byteRange(ofLine: textView.selection?.lowerBound ?? textView.topLine)?.lowerBound ?? 0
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
                self.textView.selection = nil
                self.textView.highlight = (hit, file.characterRange(of: hit))
                if hit.line < self.textView.topLine || hit.line >= self.textView.topLine + self.textView.visibleRows - 1 {
                    self.textView.scroll(toLine: hit.line - self.textView.visibleRows / 3)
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
    /// Selected lines (0-based).
    var selection: ClosedRange<Int>? { didSet { needsDisplay = true } }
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
        let last = min(topLine + visibleRows, file.lineCount)
        guard topLine < last else { return "" }
        return (topLine..<last).map { file.line($0, maxLength: 1_000) }.joined(separator: "\n")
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
    var maxTopLine: Int { max(file.lineCount - visibleRows + 1, 0) }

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
        let count = file.lineCount
        let baselineOffset = (height - (font.ascender - font.descender)) / 2

        NSGraphicsContext.saveGraphicsState()
        for row in 0...visibleRows {
            let line = topLine + row
            guard line < count else { break }
            let y = CGFloat(row) * height
            let rowRect = NSRect(x: gutter, y: y, width: bounds.width - gutter, height: height)
            if let selection, selection.contains(line) {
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

    private func line(at point: NSPoint) -> Int {
        min(topLine + Int(point.y / lineHeight), max(file.lineCount - 1, 0))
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
        case .downArrow?: command ? scroll(toLine: file.lineCount) : moveSelection(by: 1)
        case .pageUp?: scroll(toLine: topLine - rows)
        case .pageDown?: scroll(toLine: topLine + rows)
        case .home?: scroll(toLine: 0)
        case .end?: scroll(toLine: file.lineCount)
        default: super.keyDown(with: event)
        }
    }

    private func moveSelection(by delta: Int) {
        let current = selection?.lowerBound ?? topLine
        let next = min(max(0, current + delta), max(file.lineCount - 1, 0))
        selection = next...next
        if next < topLine { scroll(toLine: next) } else if next >= topLine + visibleRows - 1 { scroll(toLine: next - visibleRows + 2) }
        onScroll?()
    }

    /// ⌘C: copies the selected lines (up to 100,000 of them).
    @objc func copy(_ sender: Any?) {
        guard let selection else { NSSound.beep(); return }
        let upper = min(selection.upperBound, selection.lowerBound + 99_999)
        let text = (selection.lowerBound...upper).map { file.line($0, maxLength: .max) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        guard file.lineCount > 0 else { return }
        selection = 0...(file.lineCount - 1)
    }
}
