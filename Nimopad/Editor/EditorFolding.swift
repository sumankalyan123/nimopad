import AppKit
import NimoCore

/// Code folding: collapse a block (braces, tags, a Markdown section, an indented block…)
/// to its first line and a ⋯ pill, from the arrows in the line-number column or View ▸
/// Code Folding. The text itself never changes; moving the cursor into a folded block (or
/// Find landing there) opens it.
extension EditorViewController {
    enum FoldMark { case none, open, folded }

    /// Finds the blocks again a moment after typing stops (off the main thread).
    func scheduleFoldScan(after delay: Duration = .milliseconds(400)) {
        guard let document = textDocument, document.isTextTab else { return }
        foldScanTask?.cancel()
        // An immutable copy: safe to read on another thread while typing goes on.
        nonisolated(unsafe) let copy = (textView.string as NSString).copy() as! NSString
        let language = document.language
        let version = textVersion
        foldScanTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let regions = await Task.detached(priority: .utility) {
                Folding.regions(in: copy, language: language, isCancelled: { Task.isCancelled })
            }.value
            guard !Task.isCancelled, let self, self.textVersion == version else { return }
            self.apply(regions, version: version)
        }
    }

    private func apply(_ regions: [FoldRegion], version: Int) {
        foldStarts = Dictionary(regions.map { ($0.startLine, $0) }, uniquingKeysWith: { a, b in a.endLine >= b.endLine ? a : b })
        foldScannedVersion = version
        gutter.needsDisplay = true
    }

    /// The blocks for the text as it is now (found right away if the last scan is stale).
    private var currentFoldStarts: [Int: FoldRegion] {
        if foldScannedVersion != textVersion, let document = textDocument {
            foldScanTask?.cancel()
            apply(Folding.regions(in: textView.string as NSString, language: document.language), version: textVersion)
        }
        return foldStarts
    }

    /// The characters a block hides: from the end of its first line to the end of its last.
    func foldRange(for region: FoldRegion) -> NSRange? {
        guard let document = textDocument else { return nil }
        let text = textView.string as NSString
        let lines = document.lineIndex
        guard region.startLine >= 1, region.endLine <= lines.lineCount, region.endLine > region.startLine else { return nil }
        let start = NSMaxRange(SyntaxStateCache.contentRange(ofLine: region.startLine - 1, text: text, lines: lines))
        let end = NSMaxRange(SyntaxStateCache.contentRange(ofLine: region.endLine - 1, text: text, lines: lines))
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    func isFolded(_ region: FoldRegion) -> Bool {
        foldRange(for: region).map { layoutManager.folds.contains($0) } ?? false
    }

    /// For the arrows in the line-number column.
    func foldMark(forLine line: Int) -> FoldMark {
        guard let region = foldStarts[line] else { return .none }
        return isFolded(region) ? .folded : .open
    }

    /// An arrow was clicked.
    func toggleFold(atLine line: Int) {
        guard let region = currentFoldStarts[line] else { return }
        if isFolded(region) { unfold(region) } else { fold(region) }
    }

    func fold(_ region: FoldRegion) {
        guard let range = foldRange(for: region) else { return }
        layoutManager.fold(range)
        // The cursor never stays inside hidden text: it goes to the end of the first line.
        let selection = textView.selectedRange()
        if selection.location > range.location, selection.location <= NSMaxRange(range) {
            textView.setSelectedRange(NSRange(location: range.location, length: 0))
        }
        gutter.needsDisplay = true
    }

    func unfold(_ region: FoldRegion) {
        guard let range = foldRange(for: region) else { return }
        layoutManager.unfold(range)
        gutter.needsDisplay = true
    }

    /// The innermost block holding the cursor's line (or starting on it).
    private func regionAtCursor() -> FoldRegion? {
        guard let document = textDocument else { return nil }
        let line = document.lineIndex.lineNumber(at: textView.selectedRange().location)
        let starts = currentFoldStarts
        if let own = starts[line], !isFolded(own) { return own }
        return starts.values.filter { $0.contains(line: line) && !isFolded($0) }.max { $0.startLine < $1.startLine }
    }

    /// View ▸ Code Folding ▸ Fold (⌥⌘[)
    @objc func foldAtCursor(_ sender: Any?) {
        guard let region = regionAtCursor() else { NSSound.beep(); return }
        fold(region)
    }

    /// View ▸ Code Folding ▸ Unfold (⌥⌘])
    @objc func unfoldAtCursor(_ sender: Any?) {
        guard let document = textDocument else { return }
        let location = textView.selectedRange().location
        let line = document.lineIndex.lineNumber(at: location)
        let folded = currentFoldStarts.values.filter { $0.contains(line: line) && isFolded($0) }
        guard !folded.isEmpty else { NSSound.beep(); return }
        for region in folded { unfold(region) }
    }

    /// View ▸ Code Folding ▸ Fold All (⌃⌥⌘[): every block, inner ones too (they stay folded
    /// when an outer one opens).
    @objc func foldAll(_ sender: Any?) {
        let regions = currentFoldStarts.values.sorted { $0.startLine > $1.startLine }
        guard !regions.isEmpty else { NSSound.beep(); return }
        for region in regions { if let range = foldRange(for: region) { layoutManager.fold(range) } }
        let selection = textView.selectedRange()
        if let hidden = layoutManager.hiddenRange(containing: selection.location), selection.location != hidden.location {
            textView.setSelectedRange(NSRange(location: hidden.location, length: 0))
        }
        gutter.needsDisplay = true
    }

    /// View ▸ Code Folding ▸ Unfold All (⌃⌥⌘])
    @objc func unfoldAll(_ sender: Any?) {
        layoutManager.unfoldAll()
        gutter.needsDisplay = true
    }

    /// The cursor moved into folded text (arrow keys, Go to Line, Find…): open it.
    func revealFoldedSelection() {
        guard !layoutManager.folds.isEmpty else { return }
        let selection = textView.selectedRange()
        var opened = false
        for location in [selection.location, NSMaxRange(selection)] {
            for fold in layoutManager.folds where location > fold.location && location <= NSMaxRange(fold) {
                layoutManager.unfold(fold)
                opened = true
            }
        }
        if opened {
            gutter.needsDisplay = true
            textView.scrollRangeToVisible(selection)
        }
    }
}
