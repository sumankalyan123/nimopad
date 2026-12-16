import AppKit
import NimoCore

/// File ▸ Version History… (⌥⌘Y): the kept versions of the active tab, newest first, with
/// a preview. Compare one with the current text (and take single changes back there),
/// restore it whole (undoable), or open it as a new tab.
@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = HistoryWindowController()

    private(set) weak var target: TextDocument?
    private(set) var key: String?
    /// Newest first.
    private(set) var versions: [HistoryVersion] = []

    let tableView = NSTableView()
    let previewView = NSTextView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let compareButton = NSButton(title: String(localized: "Compare with Current"), target: nil, action: nil)
    let restoreButton = NSButton(title: String(localized: "Restore This Version"), target: nil, action: nil)
    let openButton = NSButton(title: String(localized: "Open as Tab"), target: nil, action: nil)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.title = String(localized: "Version History")
        window.minSize = NSSize(width: 560, height: 320)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NimopadHistory")
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(historyDidRecord(_:)), name: HistoryManager.didRecord, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    // MARK: Showing

    /// Shows the versions of `document` (the active tab when nil).
    func show(for document: TextDocument? = nil) {
        guard let document = document ?? WorkspaceWindowController.shared.activeDocument else { NSSound.beep(); return }
        self.target = document
        key = HistoryManager.shared.key(for: document)
        HistoryManager.shared.flush()     // include a version that is being written
        reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func reload() {
        let name = target?.displayName ?? String(localized: "Untitled")
        window?.title = String(localized: "Version History — \(name)")
        let selectedID = selectedVersion?.id
        versions = key.map { HistoryManager.shared.versions(key: $0).reversed() } ?? []
        tableView.reloadData()
        let row = selectedID.flatMap { id in versions.firstIndex { $0.id == id } } ?? (versions.isEmpty ? nil : 0)
        if let row { tableView.selectRowIndexes([row], byExtendingSelection: false) } else { showPreview() }
        updateEmptyState()
    }

    private func updateEmptyState() {
        let reason: String?
        if let document = target, key == nil {
            if document.isPrivate {
                reason = String(localized: "This tab is private: Nimopad doesn't keep versions of it.")
            } else if document.isImage {
                reason = String(localized: "Pictures open read-only, so they have no versions to keep.")
            } else if document.isLargeFile {
                reason = String(localized: "Large files open read-only, so they have no versions to keep.")
            } else if !HistoryManager.isOn {
                reason = String(localized: "Version history is turned off in Settings.")
            } else {
                reason = String(localized: "Files like this usually hold passwords or keys, so Nimopad doesn't copy them into the history.")
            }
        } else if versions.isEmpty {
            reason = String(localized: "No versions yet. Nimopad keeps one when a file is opened, each time you save, and every few minutes while you edit.")
        } else {
            reason = nil
        }
        emptyLabel.stringValue = reason ?? ""
        emptyLabel.isHidden = reason == nil
        tableView.enclosingScrollView?.isHidden = reason != nil
    }

    @objc private func historyDidRecord(_ notification: Notification) {
        guard window?.isVisible == true, let key, notification.object as? String == key else { return }
        reload()
    }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }
        let column = NSTableColumn(identifier: .init("version"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowHeight = 38
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(String(localized: "Versions"))
        let listScroll = NSScrollView()
        listScroll.documentView = tableView
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false

        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.isHidden = true
        let left = NSView()
        for view in [listScroll, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            left.addSubview(view)
        }

        previewView.isEditable = false
        previewView.isRichText = false
        previewView.textContainerInset = NSSize(width: 8, height: 8)
        previewView.isVerticallyResizable = true
        previewView.autoresizingMask = [.width]
        previewView.textContainer?.widthTracksTextView = true
        previewView.setAccessibilityLabel(String(localized: "Version text"))
        let previewScroll = NSScrollView()
        previewScroll.documentView = previewView
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(previewScroll)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(split)

        for (button, action) in [(compareButton, #selector(compareWithCurrent(_:))), (restoreButton, #selector(restore(_:))),
                                 (openButton, #selector(openAsTab(_:)))] {
            button.target = self
            button.action = action
            button.bezelStyle = .push
        }
        restoreButton.keyEquivalent = "\r"
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.maximumNumberOfLines = 1
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView(views: [messageLabel, NSView(), openButton, compareButton, restoreButton])
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bottom)

        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            left.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            listScroll.topAnchor.constraint(equalTo: left.topAnchor),
            listScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: left.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -16),
        ])
        split.setPosition(260, ofDividerAt: 0)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { versions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let version = versions[row]
        let cell = tableView.makeView(withIdentifier: VersionCell.identifier, owner: nil) as? VersionCell ?? VersionCell()
        cell.titleField.stringValue = Self.dateText(version.date)
        cell.detailField.stringValue = Self.kindText(version.kind) + " · " + String(localized: "\(version.length.formatted()) characters")
        cell.setAccessibilityLabel(cell.titleField.stringValue + ", " + cell.detailField.stringValue)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showPreview() }

    var selectedVersion: HistoryVersion? {
        versions.indices.contains(tableView.selectedRow) ? versions[tableView.selectedRow] : nil
    }

    private func showPreview() {
        let font = EditorSettings.editorFont
        previewView.font = font
        applyWrap()
        if let version = selectedVersion, let key {
            let text = HistoryManager.shared.text(of: version, key: key)
            previewView.string = text ?? String(localized: "This version can't be read.")
            messageLabel.stringValue = Self.summary(of: version, text: text, current: target?.textStorage.string)
        } else {
            previewView.string = ""
            messageLabel.stringValue = ""
        }
        let usable = selectedVersion != nil && target?.editor != nil
        compareButton.isEnabled = usable
        restoreButton.isEnabled = usable
        openButton.isEnabled = selectedVersion != nil
    }

    /// Long lines wrap only if they do in the editor (View ▸ Word Wrap).
    private func applyWrap() {
        guard let container = previewView.textContainer, let scroll = previewView.enclosingScrollView else { return }
        let wrap = EditorSettings.wrapLines
        scroll.hasHorizontalScroller = !wrap
        previewView.isHorizontallyResizable = !wrap
        container.widthTracksTextView = wrap
        container.containerSize = NSSize(width: wrap ? scroll.contentSize.width : CGFloat.greatestFiniteMagnitude,
                                         height: CGFloat.greatestFiniteMagnitude)
        if wrap { previewView.frame.size.width = scroll.contentSize.width }
    }

    /// The line under the list: how old the selected version is, and whether it differs from
    /// the tab's text now.
    static func summary(of version: HistoryVersion, text: String?, current: String?, now: Date = Date()) -> String {
        let age = now.timeIntervalSince(version.date) < 60
            ? String(localized: "From a moment ago")
            : String(localized: "From \(version.date.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
        guard let text, let current else { return age }
        return text == current
            ? age + " · " + String(localized: "Same as the tab now")
            : age + " · " + String(localized: "Different from the tab now")
    }

    static func dateText(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return String(localized: "Today, \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday, \(time)") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func kindText(_ kind: HistoryVersion.Kind) -> String {
        switch kind {
        case .opened: String(localized: "Opened")
        case .saved: String(localized: "Saved")
        case .snapshot: String(localized: "While editing")
        case .beforeRestore: String(localized: "Before a restore")
        }
    }

    // MARK: Actions

    @objc func compareWithCurrent(_ sender: Any?) {
        guard let version = selectedVersion, let key, let document = target else { return }
        let title = (document.displayName ?? "Untitled") + " (" + Self.dateText(version.date) + ")"
        CompareWindowController.shared.compare(.history(key: key, versionID: version.id, title: title), with: .tab(document.sessionID))
    }

    @objc func restore(_ sender: Any?) {
        guard let version = selectedVersion, let key, let document = target, let editor = document.editor,
              let text = HistoryManager.shared.text(of: version, key: key) else { NSSound.beep(); return }
        HistoryManager.shared.willRestore(document)
        editor.replaceAllText(with: text, actionName: String(localized: "Restore Version"))
        document.workspace?.activate(document)
        messageLabel.stringValue = String(localized: "Restored. Edit ▸ Undo (⌘Z) in the tab brings the text back.")
    }

    @objc func openAsTab(_ sender: Any?) {
        guard let version = selectedVersion, let key, let text = HistoryManager.shared.text(of: version, key: key) else { return }
        let copy = TextDocument()
        copy.restoredTitle = (target?.displayName ?? "Untitled") + " (" + Self.dateText(version.date) + ")"
        NSDocumentController.shared.addDocument(copy)
        // Next to the tab it came from.
        WorkspaceWindowController.opening(into: target?.workspace ?? WorkspaceWindowController.shared) {
            copy.makeWindowControllers()
            copy.showWindows()
        }
        copy.setText(text)
        copy.updateChangeCount(.changeDone)      // an unsaved tab, kept like any other
        copy.workspace?.activate(copy)
    }

    func windowWillClose(_ notification: Notification) {
        previewView.string = ""
    }
}

/// One row of the version list: the date, then the kind and size.
private final class VersionCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("VersionCell")
    let titleField = NSTextField(labelWithString: "")
    let detailField = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        detailField.font = .systemFont(ofSize: 11)
        detailField.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [titleField, detailField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
}
