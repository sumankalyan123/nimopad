import AppKit
import NimoCore

/// The editor for one document: text view + line-number gutter + syntax colouring.
/// It lives inside the workspace window; the workspace shows one editor at a time.
@MainActor
final class EditorViewController: NSViewController, NSTextViewDelegate, NSMenuItemValidation {
    let textView: EditorTextView
    let highlighter: SyntaxHighlighter
    private let layoutManager = EditorLayoutManager()
    private let scrollView = NSScrollView()
    private let gutter: LineNumberGutter
    let preview = MarkdownPreviewView()
    private weak var textDocument: TextDocument?
    /// The Markdown preview is visible beside the text.
    private(set) var isShowingPreview = false
    /// The status bar to keep up to date (set by the workspace for the active editor only).
    weak var statusBar: StatusBarView? { didSet { if statusBar != nil { configureStatusMenus(); updateStatus() } } }
    var textDocumentForTesting: TextDocument? { textDocument }
    /// Large-file mode: this viewer is shown instead of the text view.
    private(set) var largeViewer: LargeFileViewer?
    /// The view that should get the keyboard focus.
    var focusView: NSView { largeViewer?.textView ?? textView }
    private(set) var theme: Theme = .paper

    init(document: TextDocument) {
        // TextKit 1, built by hand: faster and more predictable than TextKit 2 for big
        // files and line-number gutters.
        document.textStorage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        gutter = LineNumberGutter(scrollView: scrollView, textView: textView,
                                  lineIndex: { [weak document] in document?.lineIndex ?? LineIndex() })
        highlighter = SyntaxHighlighter(textView: textView, language: document.language,
                                        lineIndex: { [weak document] in document?.lineIndex ?? LineIndex() })
        textDocument = document
        super.init(nibName: nil, bundle: nil)
        configureTextView(document: document)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func loadView() {
        let container = AppearanceObservingView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        container.onAppearanceChange = { [weak self] in self?.applyTheme() }
        if let file = textDocument?.largeFile {
            let viewer = LargeFileViewer(file: file)
            viewer.longLine = textDocument?.openedForLongLine
            viewer.onChange = { [weak self] in self?.updateStatus() }
            viewer.onOpenAsText = { [weak self] in self?.openLargeFileAsText() }
            viewer.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(viewer)
            NSLayoutConstraint.activate([
                viewer.topAnchor.constraint(equalTo: container.topAnchor),
                viewer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                viewer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                viewer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            largeViewer = viewer
            view = container
            NotificationCenter.default.addObserver(self, selector: #selector(documentStateDidChange),
                                                   name: TextDocument.stateDidChange, object: textDocument)
            return
        }
        // Editor on the left, optional Markdown preview on the right (hidden views take no space).
        let panes = NSStackView(views: [scrollView, preview])
        panes.orientation = .horizontal
        panes.distribution = .fillEqually
        panes.spacing = 0
        panes.translatesAutoresizingMaskIntoConstraints = false
        preview.isHidden = true
        container.addSubview(panes)
        NSLayoutConstraint.activate([
            panes.topAnchor.constraint(equalTo: container.topAnchor),
            panes.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panes.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            panes.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // No scroll-view background: on recent macOS it becomes a glass layer that is drawn
        // ON TOP of the text and gutter, hiding them. The text view paints its own background.
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        gutter.clientView = textView
        view = container

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settingsDidChange), name: EditorSettings.didChange, object: nil)
        if let document = textDocument {
            center.addObserver(self, selector: #selector(documentStateDidChange), name: TextDocument.stateDidChange, object: document)
        }
        center.addObserver(self, selector: #selector(scrollDidChange), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
        applySettings()
    }

    // MARK: Setup

    private func configureTextView(document: TextDocument) {
        textView.delegate = self
        textView.lineEnding = { [weak document] in document?.lineEnding ?? .lf }
        textView.keepsMixedLineEndings = { [weak document] in document?.keepsMixedLineEndings ?? false }
        textView.indentation = { [weak document] in document?.indentation ?? EditorSettings.defaultIndentation }
        textView.documentUndoManager = { [weak document] in document?.undoManager }
        textView.onCursorsChange = { [weak self] in self?.updateStatus() }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.drawsBackground = true
        // A text/code editor must never "fix" what you type.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        // A code editor: no grey word predictions, completion pop-ups or Writing Tools rewrites.
        textView.isAutomaticTextCompletionEnabled = false
        textView.inlinePredictionType = .no
        if #available(macOS 15.1, *) { textView.writingToolsBehavior = .none }
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
    }

    // MARK: Settings & theme

    @objc private func settingsDidChange() { applySettings() }

    private func applySettings() {
        let font = EditorSettings.editorFont
        textView.font = font
        textView.typingAttributes[.font] = font
        layoutManager.editorFont = font
        layoutManager.lineHeightMultiple = EditorSettings.lineHeight
        layoutManager.showsInvisibles = EditorSettings.showInvisibles
        textView.highlightsCurrentLine = EditorSettings.highlightCurrentLine
        textView.autoClosesBrackets = EditorSettings.autoCloseBrackets
        scrollView.rulersVisible = EditorSettings.showLineNumbers
        gutter.setFontSize(font.pointSize)
        applyWrap(EditorSettings.wrapLines)
        applyTheme()
    }

    func applyTheme() {
        theme = Theme.current(for: view.effectiveAppearance)
        textView.backgroundColor = theme.background
        textView.textColor = theme.text
        textView.typingAttributes[.foregroundColor] = theme.text
        textView.insertionPointColor = theme.caret
        textView.selectedTextAttributes = [.backgroundColor: theme.selection]
        textView.currentLineColor = theme.currentLine
        layoutManager.invisiblesColor = theme.invisibles
        gutter.theme = theme
        highlighter.theme = theme
        preview.apply(theme: theme)
        if isShowingPreview { preview.render(textView.string) }
    }

    private func applyWrap(_ wrap: Bool) {
        guard let container = textView.textContainer else { return }
        let huge = CGFloat.greatestFiniteMagnitude
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            let width = scrollView.contentSize.width
            if width > 0 { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.size = NSSize(width: huge, height: huge)
        }
    }

    // MARK: Updates

    @objc private func scrollDidChange() {
        gutter.needsDisplay = true
        highlighter.setNeedsHighlight()
        if isShowingPreview {
            let height = textView.frame.height - scrollView.contentSize.height
            if height > 0 { preview.scrollFraction = scrollView.contentView.bounds.origin.y / height }
        }
    }

    /// View ▸ Markdown Preview (⇧⌘M)
    @objc func toggleMarkdownPreview(_ sender: Any?) {
        guard largeViewer == nil else { NSSound.beep(); return }   // read-only viewer: no preview
        setPreviewVisible(!isShowingPreview)
    }

    func setPreviewVisible(_ visible: Bool) {
        isShowingPreview = visible
        preview.isHidden = !visible
        WorkspaceWindowController.shared.content.toolStrip.refresh()
        if visible {
            preview.apply(theme: theme)
            preview.render(textView.string)
        }
        if EditorSettings.wrapLines { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.applyWrap(true) } } }
    }

    @objc private func documentStateDidChange() {
        if let document = textDocument, highlighter.language != document.language {
            highlighter.language = document.language
            // The preview only makes sense for Markdown.
            if isShowingPreview && document.language.family != .markdown { setPreviewVisible(false) }
        }
        updateStatus()
    }

    /// Called by the document for every text edit.
    func textStorageDidEdit(at location: Int) {
        highlighter.textDidChange(at: location)
    }

    func textDidChange(_ notification: Notification) {
        if isShowingPreview { preview.setNeedsRender { [weak self] in self?.textView.string ?? "" } }
        gutter.updateThickness()
        gutter.needsDisplay = true
        updateStatus()
        if let document = textDocument { WorkspaceWindowController.shared.documentDidEdit(document) }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
        updateStatus()
        SessionManager.shared.stateDidChange()   // remember the cursor
    }

    /// The editor just became the visible one.
    func didBecomeActive() {
        guard largeViewer == nil else { updateStatus(); return }
        applyTheme()
        if EditorSettings.wrapLines { applyWrap(true) }
        gutter.updateThickness()
        highlighter.setNeedsHighlight()
    }

    private func configureStatusMenus() {
        guard let statusBar else { return }
        statusBar.setMenu(FormatMenus.indentationItems(), for: statusBar.indentButton)
        statusBar.setMenu(FormatMenus.encodingMenuItems(), for: statusBar.encodingButton)
        statusBar.setMenu(FormatMenus.lineEndingItems(), for: statusBar.lineEndingButton)
        statusBar.setMenu(FormatMenus.languageItems(), for: statusBar.languageButton)
    }

    func updateStatus() {
        guard let document = textDocument, let statusBar else { return }
        if let viewer = largeViewer {
            let line = (viewer.textView.selection?.lowerBound ?? viewer.textView.topLine) + 1
            statusBar.positionLabel.stringValue = "Ln \(line.formatted())"
            statusBar.selectionLabel.stringValue = "Read-only"
            let count = viewer.file.lineCount
            statusBar.linesLabel.stringValue = (viewer.file.isIndexed ? "" : "≥ ") + (count == 1 ? "1 line" : "\(count.formatted()) lines")
            statusBar.setTitle(document.indentation.label, for: statusBar.indentButton)
            statusBar.setTitle(document.encoding.label + (document.hasBOM ? " with BOM" : ""), for: statusBar.encodingButton)
            statusBar.setTitle(document.lineEnding.label, for: statusBar.lineEndingButton)
            statusBar.setTitle(document.language.name, for: statusBar.languageButton)
            return
        }
        let index = document.lineIndex
        let selection = textView.selectedRange()
        let line = index.lineNumber(at: selection.location)
        let column = selection.location - index.startOffset(ofLine: line) + 1
        statusBar.positionLabel.stringValue = "Ln \(line), Col \(column)"
        if textView.hasMultipleCursors {
            statusBar.selectionLabel.stringValue = "\(textView.allCursorRanges.count) cursors"
        } else if selection.length > 0 {
            let lastLine = index.lineNumber(at: max(selection.location, NSMaxRange(selection) - 1))
            let lines = lastLine - line + 1
            statusBar.selectionLabel.stringValue = lines > 1 ? "\(selection.length) selected · \(lines) lines" : "\(selection.length) selected"
        } else {
            statusBar.selectionLabel.stringValue = ""
        }
        statusBar.linesLabel.stringValue = index.lineCount == 1 ? "1 line" : "\(index.lineCount.formatted()) lines"
        statusBar.setTitle(document.indentation.label, for: statusBar.indentButton)
        statusBar.setTitle(document.encoding.label + (document.hasBOM ? " with BOM" : ""), for: statusBar.encodingButton)
        statusBar.setTitle(document.lineEnding.label, for: statusBar.lineEndingButton)
        statusBar.setTitle(document.language.name, for: statusBar.languageButton)
    }

    // MARK: Format menu actions

    @objc func setLineEnding(_ sender: NSMenuItem) {
        guard let document = textDocument, largeViewer == nil, LineEnding.allCases.indices.contains(sender.tag) else {
            NSSound.beep(); return
        }
        let target = LineEnding.allCases[sender.tag]
        let converted = target.normalize(textView.string)
        // One undo step for the text and the setting: ⌘Z puts both back (and the status bar).
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        applyLineEnding(target, keepsMixed: false, to: document)
        if converted != textView.string { replaceAllText(with: converted, actionName: "Convert Line Endings") }
        undo?.setActionName("Convert Line Endings")
        undo?.endUndoGrouping()
    }

    private func applyLineEnding(_ ending: LineEnding, keepsMixed: Bool, to document: TextDocument) {
        let oldEnding = document.lineEnding, oldMixed = document.keepsMixedLineEndings
        document.lineEnding = ending
        document.keepsMixedLineEndings = keepsMixed
        textView.undoManager?.registerUndo(withTarget: document) { [weak self] document in
            MainActor.assumeIsolated { self?.applyLineEnding(oldEnding, keepsMixed: oldMixed, to: document) }
        }
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard let document = textDocument, let window = view.window,
              let raw = sender.representedObject as? String, let encoding = TextEncoding(rawValue: raw) else { return }
        let reopen = {
            do { try document.reopen(with: encoding) } catch { document.presentError(error) }
        }
        guard document.isDocumentEdited else { reopen(); return }
        let alert = NSAlert()
        alert.messageText = "Discard your changes and reopen as \(encoding.label)?"
        alert.informativeText = "Reopening reads the file again from disk."
        alert.addButton(withTitle: "Reopen")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { reopen() } }
        }
    }

    @objc func convertToEncoding(_ sender: NSMenuItem) {
        guard let document = textDocument, let window = view.window,
              let raw = sender.representedObject as? String, let encoding = TextEncoding(rawValue: raw) else { return }
        if !document.convert(to: encoding) {
            let alert = NSAlert()
            alert.messageText = "Some characters can't be stored as \(encoding.label)."
            alert.informativeText = "The encoding was not changed. UTF-8 can store every character."
            alert.beginSheetModal(for: window)
        }
    }

    @objc func toggleByteOrderMark(_ sender: Any?) {
        guard let document = textDocument else { return }
        document.setByteOrderMark(!document.hasBOM)
    }

    @objc func setIndentStyle(_ sender: NSMenuItem) {
        guard let document = textDocument else { return }
        document.indentation = Indentation(usesTabs: sender.tag == 1, width: document.indentation.width)
    }

    @objc func setIndentWidth(_ sender: NSMenuItem) {
        guard let document = textDocument else { return }
        document.indentation = Indentation(usesTabs: document.indentation.usesTabs, width: sender.tag)
    }

    @objc func convertIndentation(_ sender: Any?) {
        guard let document = textDocument else { return }
        let converted = Indentation.convertLeadingWhitespace(in: textView.string, to: document.indentation)
        if converted != textView.string { replaceAllText(with: converted, actionName: "Convert Indentation") }
    }

    /// Status bar / Format ▸ Language. Tag -1 = detect automatically.
    @objc func setLanguage(_ sender: NSMenuItem) {
        guard let document = textDocument else { return }
        if sender.tag < 0 {
            document.setLanguage(nil)
        } else if Language.all.indices.contains(sender.tag) {
            document.setLanguage(Language.all[sender.tag])
        }
    }

    // MARK: Text tools (Tools menu, command palette)

    /// Tools menu item: representedObject is the tool id.
    /// Tools menu item (representedObject is the tool id) or toolbar button ("tool.<id>").
    @objc func applyTextTool(_ sender: Any?) {
        let id = (sender as? NSMenuItem)?.representedObject as? String
            ?? (sender as? NSToolbarItem).map { String($0.itemIdentifier.rawValue.dropFirst("tool.".count)) }
        guard let id, let tool = TextTool.with(id: id) else { return }
        apply(tool)
    }

    /// Toolbar ▸ Find: opens the find bar even when the sidebar has the keyboard focus.
    @objc func showFindBar(_ sender: Any?) {
        if let largeViewer { largeViewer.focusFind(); return }
        view.window?.makeFirstResponder(textView)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performTextFinderAction(item)
    }

    /// Runs a text tool on the selection — or the whole document when nothing is
    /// selected — as one undoable step. Errors (e.g. invalid JSON) are shown, text unchanged.
    func apply(_ tool: TextTool) {
        // A large-file tab is read-only: its hidden text view is empty, and changing it would
        // leave an "edited" tab whose session snapshot comes back on every launch.
        guard largeViewer == nil else { NSSound.beep(); return }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: text.length)
        var output: String
        do {
            output = try tool.transform(text.substring(with: range))
        } catch {
            guard let window = view.window else { return }
            let alert = NSAlert()
            alert.messageText = "\(tool.name) didn't work"
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
            return
        }
        // Tools write "\n": use the document's line ending (unless it keeps mixed ones).
        if let document = textDocument, !document.keepsMixedLineEndings, document.lineEnding != .lf {
            output = document.lineEnding.normalize(output)
        }
        guard output != text.substring(with: range), textView.shouldChangeText(in: range, replacementString: output) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: output)
        textView.didChangeText()
        textView.undoManager?.setActionName(tool.name)
        let length = (output as NSString).length
        textView.setSelectedRange(selection.length > 0 ? NSRange(location: range.location, length: length)
                                                       : NSRange(location: min(selection.location, length), length: 0))
    }

    /// Format ▸ Go to Line… (⌘L)
    @objc func goToLine(_ sender: Any?) {
        guard let window = view.window, let document = textDocument else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        let lineCount = largeViewer?.file.lineCount ?? document.lineIndex.lineCount
        alert.informativeText = "Enter a line number (1–\(lineCount.formatted())), or line:column."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "e.g. 120 or 120:8"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let target = GoToLineInput.parse(field.stringValue) else { return }
                self?.jump(toLine: target.line, column: target.column)
            }
        }
    }

    func jump(toLine line: Int, column: Int?) {
        guard let document = textDocument else { return }
        if let largeViewer { largeViewer.goTo(line: line - 1); return }
        let text = textView.string as NSString
        let start = document.lineIndex.startOffset(ofLine: line)
        let lineRange = text.lineRange(for: NSRange(location: min(start, text.length), length: 0))
        var contentLength = lineRange.length
        while contentLength > 0, [0x0A, 0x0D].contains(text.character(at: lineRange.location + contentLength - 1)) {
            contentLength -= 1
        }
        let offset = min((column ?? 1) - 1, contentLength)
        textView.setSelectedRange(NSRange(location: lineRange.location + offset, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        if contentLength > 0 { textView.showFindIndicator(for: NSRange(location: lineRange.location, length: contentLength)) }
        view.window?.makeFirstResponder(textView)
    }

    // MARK: View menu actions (app-wide settings)

    @objc func toggleWordWrap(_ sender: Any?) { EditorSettings.wrapLines.toggle() }
    @objc func toggleInvisibles(_ sender: Any?) { EditorSettings.showInvisibles.toggle() }
    @objc func toggleLineNumbers(_ sender: Any?) { EditorSettings.showLineNumbers.toggle() }
    @objc func toggleCurrentLineHighlight(_ sender: Any?) { EditorSettings.highlightCurrentLine.toggle() }
    @objc func makeTextBigger(_ sender: Any?) { EditorSettings.fontSize += 1 }
    @objc func makeTextSmaller(_ sender: Any?) { EditorSettings.fontSize -= 1 }
    @objc func makeTextDefaultSize(_ sender: Any?) { EditorSettings.fontSize = 14 }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let document = textDocument else { return false }
        if largeViewer != nil {
            // Read-only: only moving around and the app-wide view settings make sense.
            switch item.action {
            case #selector(goToLine(_:)), #selector(toggleWordWrap(_:)), #selector(toggleInvisibles(_:)),
                 #selector(toggleLineNumbers(_:)), #selector(toggleCurrentLineHighlight(_:)), #selector(makeTextBigger(_:)),
                 #selector(makeTextSmaller(_:)), #selector(makeTextDefaultSize(_:)): return true
            default: return false
            }
        }
        switch item.action {
        case #selector(setLineEnding(_:)):
            item.state = LineEnding.allCases[item.tag] == document.lineEnding ? .on : .off
        case #selector(convertToEncoding(_:)):
            item.state = item.representedObject as? String == document.encoding.rawValue ? .on : .off
        case #selector(reopenWithEncoding(_:)):
            item.state = .off
            return document.fileURL != nil
        case #selector(toggleByteOrderMark(_:)):
            item.state = document.hasBOM ? .on : .off
            return document.encoding.isUnicode
        case #selector(setIndentStyle(_:)):
            item.state = (item.tag == 1) == document.indentation.usesTabs ? .on : .off
        case #selector(setIndentWidth(_:)):
            item.state = item.tag == document.indentation.width ? .on : .off
        case #selector(setLanguage(_:)):
            if item.tag < 0 { item.state = document.languageIsManual ? .off : .on }
            else { item.state = document.languageIsManual && Language.all[item.tag] == document.language ? .on : .off }
        case #selector(toggleMarkdownPreview(_:)):
            item.state = isShowingPreview ? .on : .off
            return document.language.family == .markdown || isShowingPreview
        case #selector(toggleWordWrap(_:)):
            item.state = EditorSettings.wrapLines ? .on : .off
        case #selector(toggleInvisibles(_:)):
            item.state = EditorSettings.showInvisibles ? .on : .off
        case #selector(toggleLineNumbers(_:)):
            item.state = EditorSettings.showLineNumbers ? .on : .off
        case #selector(toggleCurrentLineHighlight(_:)):
            item.state = EditorSettings.highlightCurrentLine ? .on : .off
        default:
            break
        }
        return true
    }

    /// Above this, "Open as Text" asks first.
    static let openAsTextWarningSize = 100_000_000   // as Finder counts MB
    /// Above this it refuses: the text takes several times its file size in memory.
    static var openAsTextLimit: Int {
        let memoryShare = Int(ProcessInfo.processInfo.physicalMemory / 32)
        return min(max(memoryShare, openAsTextWarningSize), 1024 * 1024 * 1024)
    }

    /// What "Open as Text" will do with a file of `size` bytes.
    enum OpenAsTextDecision: Equatable { case open, confirm, refuse }

    static func openAsTextDecision(forSize size: Int) -> OpenAsTextDecision {
        size > openAsTextLimit ? .refuse : size > openAsTextWarningSize ? .confirm : .open
    }

    /// "Open as Text" in the large-file banner: reopen the file fully in the normal editor
    /// (asking first when it's big, refusing when it wouldn't fit in memory).
    func openLargeFileAsText() {
        guard let document = textDocument, let url = document.fileURL else { return }
        let size = document.largeFile?.byteCount ?? 0
        let megabytes = (Double(size) / 1_000_000).formatted(.number.precision(.fractionLength(0)))
        var decision = Self.openAsTextDecision(forSize: size)
        if decision == .open, document.openedForLongLine != nil { decision = .confirm }   // slow to lay out
        switch decision {
        case .open:
            reopenAsText(document, url: url)
        case .refuse:
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” is too large to edit as text"
            alert.informativeText = "At \(megabytes) MB it would need several times that in memory. It stays open read-only, where Find and Go to Line work on the whole file."
            if let window = view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        case .confirm:
            let alert = NSAlert()
            alert.messageText = "Open “\(url.lastPathComponent)” as text?"
            if let longLine = document.openedForLongLine {
                alert.informativeText = "One of its lines is \(longLine.formatted()) characters long. The editor can take several seconds to open it, and may be slow while you edit."
            } else {
                alert.informativeText = "It's \(megabytes) MB. Loading it fully can take a while and use a lot of memory."
            }
            alert.addButton(withTitle: "Open as Text")
            alert.addButton(withTitle: "Cancel")
            let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                if response == .alertFirstButtonReturn { self?.reopenAsText(document, url: url) }
            }
            if let window = view.window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
        }
    }

    private func reopenAsText(_ document: TextDocument, url: URL) {
        document.reopenTabNow(asText: true, reportErrors: true)
    }

    // MARK: Helpers

    /// Replaces the whole text as one undoable step.
    func replaceAllText(with text: String, actionName: String) {
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        let selection = textView.selectedRange()
        // Called outside a key/mouse event (Replace All across files, Compare, tests) no undo
        // group is open; open our own so the change is one undo step and the tab shows as edited.
        let undo = textView.undoManager
        let ownGroup = undo.map { $0.groupingLevel == 0 } ?? false
        if ownGroup { undo?.beginUndoGrouping() }
        defer { if ownGroup { undo?.endUndoGrouping() } }
        guard textView.shouldChangeText(in: full, replacementString: text) else { return }
        textView.textStorage?.replaceCharacters(in: full, with: text)
        textView.didChangeText()
        undo?.setActionName(actionName)
        textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }
}

/// A view that reports Light/Dark appearance changes (to re-theme the editor).
final class AppearanceObservingView: NSView {
    var onAppearanceChange: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
