import AppKit
import NimoCore

/// The window for one document: text view + line-number gutter + status bar.
/// New documents open as tabs in the same window.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSMenuItemValidation {
    let textView: EditorTextView
    private let layoutManager = EditorLayoutManager()
    private let scrollView = NSScrollView()
    private let gutter: LineNumberGutter
    private let statusBar = StatusBarView()
    private weak var textDocument: TextDocument?
    var textDocumentForTesting: TextDocument? { textDocument }

    init(document: TextDocument) {
        // Build the text system by hand so we get TextKit 1 (faster and more predictable
        // for big files and line-number gutters than TextKit 2).
        document.textStorage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        textView = EditorTextView(frame: .zero, textContainer: container)
        gutter = LineNumberGutter(scrollView: scrollView, textView: textView,
                                  lineIndex: { [weak document] in document?.lineIndex ?? LineIndex() })

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 420, height: 260)
        window.tabbingMode = .preferred            // new documents become tabs
        window.tabbingIdentifier = "NimopadEditor"
        window.isRestorable = false                // Nimopad restores tabs itself (Part C)

        super.init(window: window)
        textDocument = document
        window.delegate = self
        shouldCascadeWindows = true

        configureTextView(document: document)
        configureLayout(in: window)
        applySettings()
        observeChanges(document: document)
        updateStatus()
        window.center()
        window.makeFirstResponder(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    // MARK: Setup

    private func configureTextView(document: TextDocument) {
        textView.delegate = self
        textView.lineEnding = { [weak document] in document?.lineEnding ?? .lf }
        textView.indentation = { [weak document] in document?.indentation ?? EditorSettings.defaultIndentation }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = EditorColors.caret
        // A text/code editor must never "fix" what you type.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    private func configureLayout(in window: NSWindow) {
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

        let content = NSView()
        for view in [scrollView, statusBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26),
        ])
        window.contentView = content

        statusBar.setMenu(FormatMenus.indentationItems(), for: statusBar.indentButton)
        statusBar.setMenu(FormatMenus.encodingMenuItems(), for: statusBar.encodingButton)
        statusBar.setMenu(FormatMenus.lineEndingItems(), for: statusBar.lineEndingButton)
    }

    private func observeChanges(document: TextDocument) {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settingsDidChange), name: EditorSettings.didChange, object: nil)
        center.addObserver(self, selector: #selector(documentStateDidChange), name: TextDocument.stateDidChange, object: document)
        center.addObserver(self, selector: #selector(scrollDidChange), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
    }

    // MARK: Settings

    @objc private func settingsDidChange() { applySettings() }

    private func applySettings() {
        let font = EditorSettings.editorFont
        textView.font = font
        textView.typingAttributes[.font] = font
        layoutManager.editorFont = font
        layoutManager.lineHeightMultiple = EditorSettings.lineHeight
        layoutManager.showsInvisibles = EditorSettings.showInvisibles
        layoutManager.invisiblesColor = EditorColors.invisibles
        textView.highlightsCurrentLine = EditorSettings.highlightCurrentLine
        textView.autoClosesBrackets = EditorSettings.autoCloseBrackets
        scrollView.rulersVisible = EditorSettings.showLineNumbers
        gutter.setFontSize(font.pointSize)
        applyWrap(EditorSettings.wrapLines)
    }

    private func applyWrap(_ wrap: Bool) {
        guard let container = textView.textContainer else { return }
        let huge = CGFloat.greatestFiniteMagnitude
        if wrap {
            scrollView.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            container.widthTracksTextView = true
            textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height))
        } else {
            scrollView.hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.size = NSSize(width: huge, height: huge)
        }
    }

    // MARK: Updates

    @objc private func scrollDidChange() { gutter.needsDisplay = true }

    @objc private func documentStateDidChange() { updateStatus() }

    func textDidChange(_ notification: Notification) {
        gutter.updateThickness()
        gutter.needsDisplay = true
        updateStatus()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
        updateStatus()
        SessionManager.shared.stateDidChange()   // remember the cursor
    }

    /// Use the document's undo manager so edits mark the tab as "edited".
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        textDocument?.undoManager
    }

    private func updateStatus() {
        guard let document = textDocument else { return }
        let index = document.lineIndex
        let selection = textView.selectedRange()
        let line = index.lineNumber(at: selection.location)
        let column = selection.location - index.startOffset(ofLine: line) + 1
        statusBar.positionLabel.stringValue = "Ln \(line), Col \(column)"

        if selection.length > 0 {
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
    }

    // MARK: Format menu actions

    @objc func setLineEnding(_ sender: NSMenuItem) {
        guard let document = textDocument else { return }
        let target = LineEnding.allCases[sender.tag]
        document.lineEnding = target
        let converted = target.normalize(textView.string)
        if converted != textView.string { replaceAllText(with: converted, actionName: "Convert Line Endings") }
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard let document = textDocument, let window,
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
        guard let document = textDocument, let window,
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

    /// Format ▸ Go to Line… (⌘L)
    @objc func goToLine(_ sender: Any?) {
        guard let window, let document = textDocument else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        alert.informativeText = "Enter a line number (1–\(document.lineIndex.lineCount.formatted())), or line:column."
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

    private func jump(toLine line: Int, column: Int?) {
        guard let document = textDocument else { return }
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
        window?.makeFirstResponder(textView)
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

    // MARK: Helpers

    /// Replaces the whole text as one undoable step.
    private func replaceAllText(with text: String, actionName: String) {
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        let selection = textView.selectedRange()
        guard textView.shouldChangeText(in: full, replacementString: text) else { return }
        textView.textStorage?.replaceCharacters(in: full, with: text)
        textView.didChangeText()
        textView.undoManager?.setActionName(actionName)
        textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }
}
