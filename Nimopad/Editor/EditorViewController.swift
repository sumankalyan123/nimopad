import AppKit
import NimoCore

/// The editor for one document: text view + line-number gutter + syntax colouring.
/// It lives inside the workspace window; the workspace shows one editor at a time.
@MainActor
final class EditorViewController: NSViewController, NSTextViewDelegate, NSMenuItemValidation {
    let textView: EditorTextView
    let highlighter: SyntaxHighlighter
    let layoutManager = EditorLayoutManager()
    // Folding (EditorFolding.swift): the blocks found, by first line, and for which text.
    var foldStarts: [Int: FoldRegion] = [:]
    var foldScanTask: Task<Void, Never>?
    var textVersion = 0
    var foldScannedVersion = -1
    private let scrollView = NSScrollView()
    let gutter: LineNumberGutter
    /// Made the first time it's needed (most tabs never show a preview).
    private(set) lazy var preview = MarkdownPreviewView()
    private(set) weak var textDocument: TextDocument?
    /// The preview (Markdown, CSV table or JSON tree) is visible beside the text.
    private(set) var isShowingPreview = false
    private var panes: NSStackView?
    private var dataPreviewStorage: DataPreviewView?
    /// The table / tree preview for CSV and JSON, made the first time it's needed.
    var dataPreview: DataPreviewView {
        if let dataPreviewStorage { return dataPreviewStorage }
        let view = DataPreviewView()
        view.isHidden = true
        _ = self.view
        panes?.addArrangedSubview(view)
        dataPreviewStorage = view
        return view
    }

    private var picturePreviewStorage: PicturePreviewView?
    /// The drawn SVG, made the first time it's needed.
    var picturePreview: PicturePreviewView {
        if let picturePreviewStorage { return picturePreviewStorage }
        let view = PicturePreviewView()
        view.isHidden = true
        _ = self.view
        panes?.addArrangedSubview(view)
        picturePreviewStorage = view
        return view
    }

    enum PreviewKind { case markdown, table, tree, picture }
    /// What View ▸ Preview shows for this tab's language (nil: none).
    var previewKind: PreviewKind? {
        if isSVG { return .picture }
        return switch textDocument?.language.family {
        case .markdown?: .markdown
        case .csv?: .table
        case .json?: .tree
        default: nil
        }
    }
    /// An SVG file (by its name, or XML that starts as one): its preview is the picture.
    var isSVG: Bool {
        guard let document = textDocument else { return false }
        let name = document.fileURL?.lastPathComponent ?? document.restoredTitle ?? ""
        if name.lowercased().hasSuffix(".svg") { return true }
        return document.language.id == "xml" && document.textStorage.string.prefix(1_000).contains("<svg")
    }

    /// The status bar to keep up to date (set by the workspace for the active editor only).
    weak var statusBar: StatusBarView? { didSet { if statusBar != nil { configureStatusMenus(); updateStatus() } } }
    /// The tab (tests, and macros that run document commands).
    var textDocumentForTesting: TextDocument? { textDocument }
    var highlighterForTesting: SyntaxHighlighter { highlighter }
    /// Large-file mode: this viewer is shown instead of the text view.
    private(set) var largeViewer: LargeFileViewer?
    /// A picture: this viewer is shown instead of the text view.
    private(set) var imageViewer: ImageViewer?
    /// A read-only viewer (large file or picture) is shown instead of the text view.
    var isViewer: Bool { largeViewer != nil || imageViewer != nil }
    /// The view that should get the keyboard focus.
    var focusView: NSView { largeViewer?.textView ?? imageViewer ?? textView }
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
        if let file = textDocument?.image {
            let viewer = ImageViewer(file: file)
            viewer.onChange = { [weak self] in self?.updateStatus() }
            viewer.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(viewer)
            NSLayoutConstraint.activate([
                viewer.topAnchor.constraint(equalTo: container.topAnchor),
                viewer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                viewer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                viewer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            imageViewer = viewer
            view = container
            NotificationCenter.default.addObserver(self, selector: #selector(documentStateDidChange),
                                                   name: TextDocument.stateDidChange, object: textDocument)
            return
        }
        if let file = textDocument?.largeFile {
            let viewer = LargeFileViewer(file: file)
            viewer.longLine = textDocument?.openedForLongLine
            viewer.onChange = { [weak self] in self?.updateStatus() }
            viewer.onOpenAsText = { [weak self] in self?.openLargeFileAsText() }
            viewer.onReload = { [weak self] in self?.textDocument?.reopenTab() }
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
        self.panes = panes
        panes.orientation = .horizontal
        panes.distribution = .fillEqually
        panes.spacing = 0
        panes.translatesAutoresizingMaskIntoConstraints = false
        preview.isHidden = true
        // The find bar (made when first used) goes above the text, in this column.
        column.addArrangedSubview(panes)
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        panes.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        container.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: container.topAnchor),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor),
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
        gutter.foldMark = { [weak self] line in self?.foldMark(forLine: line) ?? .none }
        gutter.onToggleFold = { [weak self] line in self?.toggleFold(atLine: line) }
        layoutManager.onFoldsOpenedByEdit = { [weak self] in self?.gutter.needsDisplay = true }
        textView.onFoldsChanged = { [weak self] in self?.gutter.needsDisplay = true }
        gutter.onThicknessChange = { [weak self] old in
            guard let self else { return }
            self.fitTextBesideGutter(oldInset: self.scrollView.rulersVisible ? old : 0)
        }
        view = container

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settingsDidChange), name: EditorSettings.didChange, object: nil)
        if let document = textDocument {
            center.addObserver(self, selector: #selector(documentStateDidChange), name: TextDocument.stateDidChange, object: document)
        }
        center.addObserver(self, selector: #selector(scrollDidChange), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
        applySettings()
        scheduleSecretScan(after: .zero)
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
        // Nimopad's own find bar (with regular expressions), not Apple's.
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.onFindAction = { [weak self] action in self?.performFind(action) }
        textView.contextMenuItems = { [weak self] index in self?.contextMenuItems(at: index) ?? ([], []) }
        textView.offersSpelling = { [weak document] in [.plain, .markdown].contains(document?.language.family) }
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

    /// A hidden tab takes new settings when it's next shown: with hundreds of tabs, laying
    /// them all out again for one font-size change would freeze the window.
    @objc private func settingsDidChange() {
        if isViewLoaded, view.window != nil { applySettings() } else { needsSettings = true }
    }
    private var needsSettings = false
    /// Restored cursor to scroll to once the tab is shown (scrolling a hidden one lays it out).
    var pendingScrollToSelection = false

    private func applySettings() {
        let font = EditorSettings.editorFont
        textView.font = font
        textView.typingAttributes[.font] = font
        layoutManager.editorFont = font
        layoutManager.lineHeightMultiple = EditorSettings.lineHeight
        layoutManager.showsInvisibles = EditorSettings.showInvisibles
        textView.highlightsCurrentLine = EditorSettings.highlightCurrentLine
        textView.autoClosesBrackets = EditorSettings.autoCloseBrackets
        let oldInset = gutterInset
        scrollView.rulersVisible = EditorSettings.showLineNumbers
        gutter.setFontSize(font.pointSize)
        applyWrap(EditorSettings.wrapLines)
        fitTextBesideGutter(oldInset: oldInset)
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
        layoutManager.foldMarkerColor = theme.gutterCurrentText
        layoutManager.foldMarkerBackground = theme.isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.08)
        highlighter.theme = theme
        preview.apply(theme: theme)
        if isShowingPreview { renderPreview() }
    }

    /// Draws the preview that's showing again, from the current text.
    private func renderPreview() {
        switch previewKind ?? .markdown {
        case .markdown: preview.render(textView.string)
        case .table, .tree: dataPreview.render(textView.string)
        case .picture: picturePreview.render(textView.string)
        }
    }

    /// Room the line numbers take at the left of the scroll area.
    private var gutterInset: CGFloat { scrollView.rulersVisible ? gutter.ruleThickness : 0 }

    /// The line numbers changed width (or were shown or hidden): keep the text beside them,
    /// not under them, and as wide as the room left.
    private func fitTextBesideGutter(oldInset: CGFloat) {
        let clip = scrollView.contentView
        let inset = gutterInset
        // AppKit shifts the text right by the column's width; it doesn't redo that when the
        // width changes. (A position the user scrolled to sideways is left alone.)
        if abs(clip.bounds.origin.x + oldInset) < 0.5 || (EditorSettings.wrapLines && clip.bounds.origin.x != -inset) {
            clip.scroll(to: NSPoint(x: -inset, y: clip.bounds.origin.y))
            scrollView.reflectScrolledClipView(clip)
        }
        if EditorSettings.wrapLines {
            let width = scrollView.contentSize.width - inset
            if width > 0, abs(textView.frame.width - width) > 0.5 { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        }
    }

    private func applyWrap(_ wrap: Bool) {
        guard let container = textView.textContainer else { return }
        let huge = CGFloat.greatestFiniteMagnitude
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            // The line numbers float over the left of the scroll area: the text gets the rest
            // (as wide as the whole area, wrapped lines would run past the right edge).
            let width = scrollView.contentSize.width - gutterInset
            if width > 0 { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.size = NSSize(width: huge, height: huge)
        }
        // Changing scrollers can leave the text area under the line numbers until the next
        // resize: place them again now.
        scrollView.tile()
    }

    // MARK: Updates

    @objc private func scrollDidChange() {
        gutter.needsDisplay = true
        highlighter.setNeedsHighlight()
        if isShowingPreview, (previewKind ?? .markdown) == .markdown {
            let height = textView.frame.height - scrollView.contentSize.height
            if height > 0 { preview.scrollFraction = scrollView.contentView.bounds.origin.y / height }
        }
    }

    /// View ▸ Markdown Preview (⇧⌘M)
    @objc func toggleMarkdownPreview(_ sender: Any?) {
        guard !isViewer else { NSSound.beep(); return }   // read-only viewer: no preview
        setPreviewVisible(!isShowingPreview)
    }

    func setPreviewVisible(_ visible: Bool) {
        let kind = visible ? (previewKind ?? .markdown) : nil      // asked for directly: Markdown
        isShowingPreview = kind != nil
        if kind == .markdown { preview.showFadingIn() } else { preview.isHidden = true }
        if kind == .table || kind == .tree {
            dataPreview.setMode(kind == .table ? .table : .tree)
            dataPreview.showFadingIn()
        } else {
            dataPreviewStorage?.isHidden = true
        }
        if kind == .picture { picturePreview.showFadingIn() } else { picturePreviewStorage?.isHidden = true }
        WorkspaceWindowController.shared.content.toolStrip.refresh()
        if kind == .markdown { preview.apply(theme: theme) }
        if kind != nil { renderPreview() }
        if EditorSettings.wrapLines { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.applyWrap(true) } } }
    }

    @objc private func documentStateDidChange() {
        if let document = textDocument, highlighter.language != document.language {
            highlighter.language = document.language
            foldScannedVersion = -1
            scheduleFoldScan(after: .zero)
            // A preview only for Markdown, CSV and JSON (and the right one for the language).
            if isShowingPreview { setPreviewVisible(previewKind != nil) }
        }
        updateStatus()
    }

    /// Called by the document for every text edit.
    func textStorageDidEdit(at location: Int) {
        highlighter.textDidChange(at: location)
        textVersion += 1
        scheduleFoldScan()
    }

    func textDidChange(_ notification: Notification) {
        if isShowingPreview {
            switch previewKind ?? .markdown {
            case .markdown:
                preview.setNeedsRender { [weak self] in self?.textView.string ?? "" }
            case .picture:
                picturePreview.setNeedsRender { [weak self] in self?.textView.string ?? "" }
            case .table, .tree:
                dataPreview.setNeedsRender { [weak self] in self?.textView.string ?? "" }
            }
        }
        gutter.updateThickness()
        gutter.needsDisplay = true
        updateStatus()
        if let document = textDocument { WorkspaceWindowController.shared.documentDidEdit(document) }
        scheduleSecretScan()
    }

    // MARK: Passwords and keys

    private(set) var secretsNotice: NoticeBar?
    /// "Not Now" was chosen: don't ask again for this tab (until Nimopad restarts).
    private var secretsDismissed = false
    private var secretScan: Task<Void, Never>?

    /// Looks for passwords and keys a moment after typing stops (off the main thread), and
    /// offers to make the tab private.
    func scheduleSecretScan(after delay: Duration = .seconds(1)) {
        guard let document = textDocument, !document.isPrivate, document.isTextTab,
              !secretsDismissed, secretsNotice == nil else { return }
        secretScan?.cancel()
        secretScan = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let text = self?.textView.string, !text.isEmpty else { return }
            let found = await Task.detached(priority: .utility) { SecretScanner.containsSecrets(text) }.value
            guard !Task.isCancelled, found, let self, let document = self.textDocument, !document.isPrivate else { return }
            self.showSecretsNotice()
        }
    }

    /// For tests: scans now and waits.
    func checkForSecretsNow() async {
        scheduleSecretScan(after: .zero)
        await secretScan?.value
    }

    private func showSecretsNotice() {
        guard secretsNotice == nil else { return }
        let notice = NoticeBar(symbol: "key.fill",
                               title: String(localized: "This tab seems to contain a password or key."),
                               detail: String(localized: "Private tabs are never saved to disk or kept in version history."))
        notice.addButton(String(localized: "Make Private")) { [weak self] in
            self?.textDocument?.isPrivate = true
            self?.hideSecretsNotice()
        }
        notice.addButton(String(localized: "Not Now")) { [weak self] in
            self?.secretsDismissed = true
            self?.hideSecretsNotice()
        }
        notice.setContentHuggingPriority(.required, for: .vertical)
        notice.isHidden = true
        column.insertArrangedSubview(notice, at: 0)
        notice.leadingAnchor.constraint(equalTo: column.leadingAnchor).isActive = true
        notice.trailingAnchor.constraint(equalTo: column.trailingAnchor).isActive = true
        secretsNotice = notice
        notice.showFadingIn()
    }

    func hideSecretsNotice() {
        secretsNotice?.removeFromSuperview()
        secretsNotice = nil
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        revealFoldedSelection()
        gutter.needsDisplay = true
        updateStatus()
        SessionManager.shared.selectionDidChange()   // remember the cursor (a few seconds later)
    }

    /// The editor just became the visible one.
    func didBecomeActive() {
        guard !isViewer else { updateStatus(); return }
        if needsSettings {
            needsSettings = false
            applySettings()
        }
        if pendingScrollToSelection {
            pendingScrollToSelection = false
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        applyTheme()
        if EditorSettings.wrapLines { applyWrap(true) }
        gutter.updateThickness()
        highlighter.setNeedsHighlight()
        if foldScannedVersion != textVersion { scheduleFoldScan(after: .zero) }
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
        statusBar.showsTextControls = imageViewer == nil
        if let viewer = imageViewer {
            statusBar.privateLabel.isHidden = true
            statusBar.positionLabel.stringValue = String(localized: "\(viewer.file.dimensions) pixels")
            statusBar.selectionLabel.stringValue = String(localized: "Read-only")
            statusBar.linesLabel.stringValue = String(localized: "Zoom \(viewer.scrollView.zoomLabel)")
            return
        }
        if let viewer = largeViewer {
            statusBar.privateLabel.isHidden = true
            let line = viewer.textView.currentLine + 1
            statusBar.positionLabel.stringValue = String(localized: "Ln \(line.formatted())")
            statusBar.selectionLabel.stringValue = String(localized: "Read-only")
            let count = viewer.file.lineCount
            statusBar.linesLabel.stringValue = (viewer.file.isIndexed ? "" : "≥ ") + (count == 1 ? "1 line" : "\(count.formatted()) lines")
            statusBar.setTitle(document.indentation.label, for: statusBar.indentButton)
            statusBar.setTitle(document.encoding.label + (document.hasBOM ? " with BOM" : ""), for: statusBar.encodingButton)
            statusBar.setTitle(document.lineEnding.label, for: statusBar.lineEndingButton)
            statusBar.setTitle(document.language.name, for: statusBar.languageButton)
            return
        }
        statusBar.privateLabel.isHidden = !document.isPrivate
        let index = document.lineIndex
        let selection = textView.selectedRange()
        let line = index.lineNumber(at: selection.location)
        let column = selection.location - index.startOffset(ofLine: line) + 1
        statusBar.positionLabel.stringValue = String(localized: "Ln \(line), Col \(column)")
        if textView.hasMultipleCursors {
            statusBar.selectionLabel.stringValue = String(localized: "\(textView.allCursorRanges.count) cursors")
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
        guard let document = textDocument, !isViewer, LineEnding.allCases.indices.contains(sender.tag) else {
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
        alert.messageText = String(localized: "Discard your changes and reopen as \(encoding.label)?")
        alert.informativeText = String(localized: "Reopening reads the file again from disk.")
        alert.addButton(withTitle: String(localized: "Reopen"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { reopen() } }
        }
    }

    @objc func convertToEncoding(_ sender: NSMenuItem) {
        guard let document = textDocument, let window = view.window,
              let raw = sender.representedObject as? String, let encoding = TextEncoding(rawValue: raw) else { return }
        if !document.convert(to: encoding) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Some characters can't be stored as \(encoding.label).")
            alert.informativeText = String(localized: "The encoding was not changed. UTF-8 can store every character.")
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
        guard imageViewer == nil else { NSSound.beep(); return }
        performFind(.showFindInterface)
    }

    // MARK: Find bar

    private let column = NSStackView()
    private var findBarStorage: FindBar?
    /// The find bar, made the first time it's needed.
    var findBar: FindBar {
        if let findBarStorage { return findBarStorage }
        let bar = FindBar()
        bar.textView = textView
        bar.replaceAllText = { [weak self] text, name in self?.replaceAllText(with: text, actionName: name) }
        bar.onClose = { [weak self] in self?.closeFindBar() }
        bar.lineIndex = { [weak self] in self?.textDocument?.lineIndex }
        bar.isHidden = true
        bar.setContentHuggingPriority(.required, for: .vertical)
        _ = view
        column.insertArrangedSubview(bar, at: 0)
        findBarStorage = bar
        return bar
    }
    var isFindBarVisible: Bool { findBarStorage.map { !$0.isHidden } ?? false }

    /// Find menu commands (⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E) arrive here, from the text view or the bar.
    func performFind(_ action: NSTextFinder.Action) {
        guard imageViewer == nil else { NSSound.beep(); return }
        if let largeViewer {
            let item = NSMenuItem()
            item.tag = action.rawValue
            largeViewer.performTextFinderAction(item)
            return
        }
        let selection = (textView.string as NSString).substring(with: textView.selectedRange())
        switch action {
        case .showFindInterface, .showReplaceInterface:
            let bar = findBar
            let opening = bar.isHidden
            bar.showFadingIn()
            // ⌥⌘F always shows Replace; ⌘F opens the bar the way it was last used.
            if action == .showReplaceInterface {
                bar.showsReplace = true
                FindBar.prefersReplace = true
            } else if opening {
                bar.showsReplace = FindBar.prefersReplace
            }
            // The selection (a word or a short phrase) becomes the search, else the last one.
            if !selection.isEmpty, selection.count < 200, !selection.contains(where: \.isNewline) {
                bar.findField.stringValue = selection
                FindBar.sharedQuery = selection
            } else if bar.findField.stringValue.isEmpty {
                bar.findField.stringValue = FindBar.sharedQuery
            }
            view.window?.makeFirstResponder(bar.findField)
            bar.findField.currentEditor()?.selectAll(nil)
            bar.searchNow(select: false)
        case .nextMatch, .previousMatch:
            let bar = findBar
            if bar.findField.stringValue.isEmpty { bar.findField.stringValue = FindBar.sharedQuery }
            guard !bar.findField.stringValue.isEmpty else { performFind(.showFindInterface); return }
            bar.move(forward: action == .nextMatch)
        case .setSearchString:
            guard !selection.isEmpty else { NSSound.beep(); return }
            FindBar.sharedQuery = selection
            findBar.findField.stringValue = selection
            if isFindBarVisible { findBar.searchNow(select: false) }
        case .hideFindInterface:
            closeFindBar()
        case .replaceAll:
            findBar.replaceAll(nil)
        case .replace, .replaceAndFind:
            findBar.replaceCurrent(nil)
        default:
            NSSound.beep()
        }
    }

    /// From the bar's own fields (they're before the text view in the responder chain).
    @objc override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        performFind(NSTextFinder.Action(rawValue: tag) ?? .showFindInterface)
    }

    func closeFindBar() {
        guard let bar = findBarStorage, !bar.isHidden else { return }
        bar.stopSearching()
        bar.clearHighlights()
        bar.isHidden = true
        view.window?.makeFirstResponder(textView)
    }

    /// Runs a text tool on the selection — or the whole document when nothing is
    /// selected — as one undoable step. Errors (e.g. invalid JSON) are shown, text unchanged.
    func apply(_ tool: TextTool) {
        // A large-file tab is read-only: its hidden text view is empty, and changing it would
        // leave an "edited" tab whose session snapshot comes back on every launch.
        guard !isViewer else { NSSound.beep(); return }
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: text.length)
        var output: String
        do {
            output = try tool.transform(text.substring(with: range))
        } catch {
            guard let window = view.window else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "\(tool.name) didn't work")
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
        guard let window = view.window, let document = textDocument, imageViewer == nil else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Go to Line")
        let lineCount = largeViewer?.file.lineCount ?? document.lineIndex.lineCount
        alert.informativeText = String(localized: "Enter a line number (1–\(lineCount.formatted())), or line:column.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "e.g. 120 or 120:8")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Go"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let target = GoToLineInput.parse(field.stringValue) else { return }
                self?.jump(toLine: target.line, column: target.column)
            }
        }
    }

    func jump(toLine line: Int, column: Int?) {
        guard let document = textDocument, imageViewer == nil else { return }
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
    // In a picture tab, the same keys zoom the picture (⌘+, ⌘−, ⌘0).
    @objc func makeTextBigger(_ sender: Any?) {
        if let imageViewer { imageViewer.zoomIn(sender) } else { EditorSettings.fontSize += 1 }
    }
    @objc func makeTextSmaller(_ sender: Any?) {
        if let imageViewer { imageViewer.zoomOut(sender) } else { EditorSettings.fontSize -= 1 }
    }
    @objc func makeTextDefaultSize(_ sender: Any?) {
        if let imageViewer { imageViewer.actualSize(sender) } else { EditorSettings.fontSize = 14 }
    }

    // MARK: Macros and column editing

    /// Edit ▸ Macros ▸ Start / Stop Recording (⌃⇧R).
    @objc func toggleMacroRecording(_ sender: Any?) {
        let recorder = MacroRecorder.shared
        if recorder.isRecording { recorder.stopRecording() } else { recorder.startRecording(in: textView) }
    }

    /// Edit ▸ Macros ▸ Play Macro (⌃⇧P).
    @objc func playMacro(_ sender: Any?) {
        MacroRecorder.shared.play(in: textView)
    }

    /// Edit ▸ Macros ▸ a saved macro.
    @objc func playSavedMacro(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String,
              let macro = MacroRecorder.shared.saved.first(where: { $0.name == name }) else { NSSound.beep(); return }
        MacroRecorder.shared.play(macro, in: textView)
    }

    /// Edit ▸ Macros ▸ Run Macro Multiple Times…: a number of times, or to the end of the file.
    @objc func runMacroMultipleTimes(_ sender: Any?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Run Macro Multiple Times")
        alert.informativeText = String(localized: "How many times? Leave it empty to run until the end of the file.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.placeholderString = String(localized: "To the end")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Run"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                let count = Int(field.stringValue.trimmingCharacters(in: .whitespaces))
                MacroRecorder.shared.play(in: self.textView, times: count ?? 1, toEnd: count == nil)
            }
        }
    }

    /// Edit ▸ Macros ▸ Save Macro…
    @objc func saveMacro(_ sender: Any?) {
        guard let window = view.window, !MacroRecorder.shared.current.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Macro")
        alert.informativeText = String(localized: "Saved macros are in Edit ▸ Macros and the command palette.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Name")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                let name = field.stringValue.trimmingCharacters(in: .whitespaces)
                if response == .alertFirstButtonReturn, !name.isEmpty { MacroRecorder.shared.saveCurrent(as: name) }
            }
        }
    }

    /// Edit ▸ Multiple Cursors ▸ Insert Number Sequence…: 1, 2, 3… at every cursor.
    @objc func insertNumberSequence(_ sender: Any?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Insert Number Sequence")
        alert.informativeText = String(localized: "One number at each cursor, top to bottom. Tip: ⌥-drag down a column, or ⌥⌘↓, to make the cursors.")
        let start = NSTextField(string: "1"), step = NSTextField(string: "1"), width = NSTextField(string: "")
        width.placeholderString = String(localized: "none")
        let hex = NSButton(checkboxWithTitle: String(localized: "Hexadecimal"), target: nil, action: nil)
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Start:")), start],
            [NSTextField(labelWithString: String(localized: "Step:")), step],
            [NSTextField(labelWithString: String(localized: "Pad to digits:")), width],
            [NSView(), hex],
        ])
        grid.column(at: 1).width = 100
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        alert.accessoryView = grid
        alert.addButton(withTitle: String(localized: "Insert"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = start
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                self.insertNumbers(start: Int(start.stringValue) ?? 1, step: Int(step.stringValue) ?? 1,
                                   width: Int(width.stringValue) ?? 0, hex: hex.state == .on)
            }
        }
    }

    /// Replaces each cursor's selection with the next number (one undo step).
    func insertNumbers(start: Int, step: Int, width: Int = 0, hex: Bool = false) {
        let ranges = textView.allCursorRanges
        let numbers = NumberSequence.make(count: ranges.count, start: start, step: step, width: width, hex: hex)
        textView.replaceCursorRanges(ranges, with: numbers, actionName: String(localized: "Insert Number Sequence"))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let document = textDocument else { return false }
        if imageViewer != nil {
            // A picture: only zooming.
            switch item.action {
            case #selector(makeTextBigger(_:)): item.title = String(localized: "Zoom In"); return true
            case #selector(makeTextSmaller(_:)): item.title = String(localized: "Zoom Out"); return true
            case #selector(makeTextDefaultSize(_:)): return true
            default: return false
            }
        }
        switch item.action {
        case #selector(makeTextBigger(_:)): item.title = String(localized: "Bigger")
        case #selector(makeTextSmaller(_:)): item.title = String(localized: "Smaller")
        default: break
        }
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
        case #selector(toggleMacroRecording(_:)):
            item.title = MacroRecorder.shared.isRecording ? String(localized: "Stop Recording") : String(localized: "Start Recording")
        case #selector(playMacro(_:)), #selector(runMacroMultipleTimes(_:)), #selector(saveMacro(_:)):
            return !MacroRecorder.shared.current.isEmpty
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
            switch previewKind {
            case .table?: item.title = String(localized: "Table Preview")
            case .tree?: item.title = String(localized: "JSON Tree")
            case .picture?: item.title = String(localized: "SVG Preview")
            default: item.title = String(localized: "Markdown Preview")
            }
            return previewKind != nil || isShowingPreview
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
            alert.messageText = String(localized: "“\(url.lastPathComponent)” is too large to edit as text")
            alert.informativeText = String(localized: "At \(megabytes) MB it would need several times that in memory. It stays open read-only, where Find and Go to Line work on the whole file.")
            if let window = view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        case .confirm:
            let alert = NSAlert()
            alert.messageText = String(localized: "Open “\(url.lastPathComponent)” as text?")
            if let longLine = document.openedForLongLine {
                alert.informativeText = String(localized: "One of its lines is \(longLine.formatted()) characters long. The editor can take several seconds to open it, and may be slow while you edit.")
            } else {
                alert.informativeText = String(localized: "It's \(megabytes) MB. Loading it fully can take a while and use a lot of memory.")
            }
            alert.addButton(withTitle: String(localized: "Open as Text"))
            alert.addButton(withTitle: String(localized: "Cancel"))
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
        // Its own undo step: NSTextView would otherwise merge it with the edit before (like typing).
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: full, replacementString: text) else { return }
        textView.textStorage?.replaceCharacters(in: full, with: text)
        textView.didChangeText()
        textView.breakUndoCoalescing()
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
