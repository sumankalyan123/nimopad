import AppKit
import NimoCore

/// Find bar ▸ Preview…: every replacement before it's made — the line before and after —
/// with a checkbox each. Replace Checked makes the ticked ones, as one undo step.
@MainActor
final class ReplacePreviewSheet: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    struct Change {
        var range: NSRange
        var replacement: String
        var line: Int
        var before: NSAttributedString
        var after: NSAttributedString
        var isChecked = true
    }

    private(set) var changes: [Change] = []
    let tableView = NSTableView()
    let summaryLabel = NSTextField(labelWithString: "")
    /// "Replace 3 matches of “item(\d)” with “entry_$1”"
    let headingLabel = NSTextField(labelWithString: "")
    let replaceButton = NSButton(title: String(localized: "Replace Checked"), target: nil, action: nil)
    private weak var textView: NSTextView?
    /// Called after replacing (the find bar searches again).
    var onReplaced: ((Int) -> Void)?

    /// Prepares the changes for `matches` of `search` in `textView` (nil when there are none).
    init?(textView: NSTextView, search: TextSearch, matches: [NSRange], template: String, lineIndex: LineIndex) {
        guard !matches.isEmpty else { return nil }
        self.textView = textView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.title = String(localized: "Preview Replacements")
        window.minSize = NSSize(width: 480, height: 260)
        super.init(window: window)
        let what = template.isEmpty ? String(localized: "nothing (delete them)") : "“\(template)”"
        headingLabel.stringValue = matches.count == 1
            ? String(localized: "Replace 1 match of “\(search.query)” with \(what)")
            : String(localized: "Replace \(matches.count.formatted()) matches of “\(search.query)” with \(what)")
        let text = textView.string
        let string = text as NSString
        let theme = Theme.current(for: textView.effectiveAppearance)
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        for range in matches {
            let replacement = search.replacement(for: range, in: text, template: template)
            let lineRange = string.lineRange(for: range)
            let lineContent = Self.trimmedLine(string, lineRange)
            let offset = range.location - lineContent.location
            let line = string.substring(with: lineContent)
            let removed = NSRange(location: offset, length: min(range.length, (line as NSString).length - offset))
            let before = NSMutableAttributedString(string: line, attributes: [.font: font, .foregroundColor: theme.text])
            before.addAttributes([.backgroundColor: NSColor.systemRed.withAlphaComponent(0.22), .strikethroughStyle: 1], range: removed)
            let afterLine = (line as NSString).replacingCharacters(in: removed, with: replacement)
            let after = NSMutableAttributedString(string: afterLine, attributes: [.font: font, .foregroundColor: theme.text])
            after.addAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.25),
                               range: NSRange(location: offset, length: (replacement as NSString).length))
            changes.append(Change(range: range, replacement: replacement, line: lineIndex.lineNumber(at: range.location),
                                  before: before, after: after))
        }
        build()
        updateSummary()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private static func trimmedLine(_ string: NSString, _ lineRange: NSRange) -> NSRange {
        var end = NSMaxRange(lineRange)
        while end > lineRange.location, [0x0A, 0x0D].contains(string.character(at: end - 1)) { end -= 1 }
        return NSRange(location: lineRange.location, length: end - lineRange.location)
    }

    private func build() {
        guard let content = window?.contentView else { return }
        for (id, title, width) in [("check", "", 34.0), ("line", String(localized: "Line"), 48.0),
                                   ("change", String(localized: "Before → after"), 640.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            if id != "change" { column.resizingMask = [] }
            tableView.addTableColumn(column)
        }
        tableView.rowHeight = 42
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(String(localized: "Replacements"))
        headingLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headingLabel.lineBreakMode = .byTruncatingMiddle
        headingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let explanation = NSTextField(labelWithString: String(localized: "Untick the ones to leave as they are. All the ticked ones are replaced together, as one undo step."))
        explanation.font = .systemFont(ofSize: 11.5)
        explanation.textColor = .secondaryLabelColor
        let header = NSStackView(views: [headingLabel, explanation])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 3
        header.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        let all = NSButton(title: String(localized: "Check All"), target: self, action: #selector(checkAll(_:)))
        let none = NSButton(title: String(localized: "Uncheck All"), target: self, action: #selector(uncheckAll(_:)))
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        replaceButton.target = self
        replaceButton.action = #selector(replaceChecked(_:))
        replaceButton.keyEquivalent = "\r"
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.font = .systemFont(ofSize: 12)
        let bottom = NSStackView(views: [all, none, summaryLabel, NSView(), cancel, replaceButton])
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bottom)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    private func updateSummary() {
        let checked = changes.filter(\.isChecked).count
        summaryLabel.stringValue = String(localized: "\(checked.formatted()) of \(changes.count.formatted()) checked")
        replaceButton.isEnabled = checked > 0
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { changes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let change = changes[row]
        switch tableColumn?.identifier.rawValue {
        case "check":
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
            box.state = change.isChecked ? .on : .off
            box.tag = row
            box.setAccessibilityLabel(String(localized: "Replace on line \(change.line)"))
            return verticallyCentered(box, leading: 10)
        case "line":
            let field = NSTextField(labelWithString: change.line.formatted())
            field.alignment = .right
            field.textColor = .secondaryLabelColor
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            let cell = verticallyCentered(field, leading: 0, trailing: 6)
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6).isActive = true
            return cell
        default:
            let before = NSTextField(labelWithAttributedString: change.before)
            let after = NSTextField(labelWithAttributedString: change.after)
            for field in [before, after] { field.lineBreakMode = .byTruncatingTail; field.maximumNumberOfLines = 1 }
            let stack = NSStackView(views: [before, after])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            return verticallyCentered(stack, leading: 2)
        }
    }

    @objc private func toggled(_ sender: NSButton) {
        guard changes.indices.contains(sender.tag) else { return }
        changes[sender.tag].isChecked = sender.state == .on
        updateSummary()
    }

    func setChecked(_ checked: Bool, at row: Int) {
        changes[row].isChecked = checked
        tableView.reloadData()
        updateSummary()
    }

    @objc func checkAll(_ sender: Any?) { for i in changes.indices { changes[i].isChecked = true }; tableView.reloadData(); updateSummary() }
    @objc func uncheckAll(_ sender: Any?) { for i in changes.indices { changes[i].isChecked = false }; tableView.reloadData(); updateSummary() }

    // MARK: Ending

    @objc func cancel(_ sender: Any?) { finish() }

    @objc func replaceChecked(_ sender: Any?) {
        let picked = changes.filter(\.isChecked)
        guard let textView, let storage = textView.textStorage, !picked.isEmpty else { finish(); return }
        let ranges = picked.map(\.range), pieces = picked.map(\.replacement)
        guard textView.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: pieces) else { finish(); return }
        textView.breakUndoCoalescing()
        storage.beginEditing()
        for (range, piece) in zip(ranges, pieces).reversed() { storage.replaceCharacters(in: range, with: piece) }
        storage.endEditing()
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.undoManager?.setActionName(String(localized: "Replace"))
        textView.setSelectedRange(NSRange(location: ranges[0].location, length: (pieces[0] as NSString).length))
        textView.scrollRangeToVisible(textView.selectedRange())
        onReplaced?(picked.count)
        finish()
    }

    private func finish() {
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
    }
}
