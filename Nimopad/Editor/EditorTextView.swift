import AppKit
import NimoCore

/// The text view: plain NSTextView plus code-editor habits —
/// current-line highlight, auto-indent, Tab/Shift-Tab indenting, auto-closing brackets.
@MainActor
final class EditorTextView: NSTextView {
    /// Line ending and indentation of the document (set by the window controller).
    var lineEnding: () -> LineEnding = { .lf }
    /// The file came with mixed line endings and keeps them (no conversion on paste or save).
    var keepsMixedLineEndings: () -> Bool = { false }
    /// Find menu commands go to the editor's own find bar.
    var onFindAction: ((NSTextFinder.Action) -> Void)?

    override func performTextFinderAction(_ sender: Any?) {
        guard let onFindAction else { super.performTextFinderAction(sender); return }
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        onFindAction(NSTextFinder.Action(rawValue: tag) ?? .showFindInterface)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)), onFindAction != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Right-click menu

    /// Nimopad's own items for the right-click menu at a text offset (set by the editor):
    /// `top` goes first (open the link or file clicked), `bottom` after Cut/Copy/Paste.
    var contextMenuItems: ((_ index: Int) -> (top: [NSMenuItem], bottom: [NSMenuItem]))?
    /// Spelling and grammar belong with prose (Markdown, plain text), not code.
    var offersSpelling: () -> Bool = { true }

    /// AppKit's menu items that don't suit a code editor (by an action in the item or its submenu).
    private static let unwantedMenuActions: Set<String> = [
        "orderFrontFontPanel:", "changeLayoutOrientation:", "startSpeaking:", "orderFrontSubstitutionsPanel:",
        "uppercaseWord:", "toggleAutomaticQuoteSubstitution:",
        "pasteAsPlainText:",          // "Paste and Match Style": the same as Paste in plain text
    ]
    private static let spellingMenuActions: Set<String> = ["showGuessPanel:", "checkSpelling:", "toggleContinuousSpellChecking:"]

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        return arrangeContextMenu(super.menu(for: event) ?? NSMenu(), at: index)
    }

    /// The text menu AppKit made, tidied up, with Nimopad's commands added.
    func arrangeContextMenu(_ menu: NSMenu, at index: Int) -> NSMenu {
        var unwanted = Self.unwantedMenuActions
        if !offersSpelling() { unwanted.formUnion(Self.spellingMenuActions) }
        for item in menu.items.reversed() {
            let actions = ([item] + (item.submenu?.items ?? [])).compactMap { $0.action.map(NSStringFromSelector) }
            if actions.contains(where: unwanted.contains) { menu.removeItem(item) }
        }
        if let (top, bottom) = contextMenuItems?(index) {
            let pasteIndex = menu.items.lastIndex { [#selector(paste(_:)), #selector(pasteAsPlainText(_:))].contains($0.action) }
            var position = pasteIndex.map { $0 + 1 } ?? menu.items.count
            for item in bottom { menu.insertItem(item, at: position); position += 1 }
            if !top.isEmpty {
                menu.insertItem(.separator(), at: 0)
                for item in top.reversed() { menu.insertItem(item, at: 0) }
            }
        }
        Self.tidySeparators(menu)
        return menu
    }

    /// No separator first, last or twice in a row.
    static func tidySeparators(_ menu: NSMenu) {
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem && previousWasSeparator { menu.removeItem(item) } else { previousWasSeparator = item.isSeparatorItem }
        }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(menu.items.last!) }
    }
    /// More cursors than this (Select All Occurrences) would make every keystroke crawl.
    static let maxCursors = 10_000
    var indentation: () -> Indentation = { Indentation(usesTabs: false, width: 4) }

    var highlightsCurrentLine = true { didSet { needsDisplay = true } }
    var currentLineColor: NSColor = Theme.paper.currentLine { didSet { needsDisplay = true } }
    /// The document's undo manager, so edits are undoable even when this view isn't in a window.
    var documentUndoManager: () -> UndoManager? = { nil }

    override var undoManager: UndoManager? { documentUndoManager() ?? super.undoManager }
    var autoClosesBrackets = true

    // MARK: Multiple cursors state

    /// Cursors/selections besides the main selection (UTF-16 ranges). Zero-length ranges
    /// are carets; NSTextView itself can't hold those, so they live here.
    private(set) var extraCursors: [NSRange] = []
    /// We're changing the selection ourselves (don't drop the extra cursors).
    private var isSettingCursors = false
    /// Called when the number of cursors changes (status bar).
    var onCursorsChange: (() -> Void)?

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    private static let closers: Set<Character> = [")", "]", "}"]

    // MARK: Current line highlight

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if highlightsCurrentLine, extraCursors.isEmpty, let lineRect = currentLineRect() {
            currentLineColor.setFill()
            lineRect.intersection(rect).fill()
        }
        // Extra selections, under the text like the real selection.
        if let layoutManager, let textContainer, !extraCursors.isEmpty {
            (selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor).setFill()
            for range in extraCursors where range.length > 0 {
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                      in: textContainer) { box, _ in
                    box.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y).intersection(rect).fill()
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Extra carets (solid, so they're easy to see).
        guard !extraCursors.isEmpty else { return }
        insertionPointColor.setFill()
        // Only carets in the redrawn area ask for layout (there can be 10,000 of them).
        let visible = visibleCharacters(in: dirtyRect)
        for range in extraCursors where range.length == 0 && range.location >= visible.lowerBound && range.location <= visible.upperBound {
            if let caret = caretRect(at: range.location), caret.intersects(dirtyRect) { caret.fill() }
        }
    }

    /// Characters laid out in `rect` (with the one after, where a caret can stand).
    private func visibleCharacters(in rect: NSRect) -> ClosedRange<Int> {
        let length = (string as NSString).length
        guard let layoutManager, let textContainer else { return 0...length }
        let box = rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: box, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return characters.location...min(length, NSMaxRange(characters) + 1)
    }

    /// Where a caret at `location` is drawn.
    func caretRect(at location: Int) -> NSRect? {
        guard let layoutManager, layoutManager.numberOfGlyphs >= 0 else { return nil }
        let length = (string as NSString).length
        let origin = textContainerOrigin
        if location >= length {
            let text = string as NSString
            if length == 0 || [0x0A, 0x0D].contains(text.character(at: length - 1)) {
                let extra = (layoutManager as? EditorLayoutManager)?.emptyLastLineRect() ?? layoutManager.extraLineFragmentRect
                return NSRect(x: origin.x + extra.minX + (textContainer?.lineFragmentPadding ?? 0), y: origin.y + extra.minY,
                              width: 2, height: max(extra.height, font?.boundingRectForFont.height ?? 16))
            }
            let last = layoutManager.glyphIndexForCharacter(at: length - 1)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
            let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: textContainer!)
            return NSRect(x: origin.x + box.maxX, y: origin.y + fragment.minY, width: 2, height: fragment.height)
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: location)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let point = layoutManager.location(forGlyphAt: glyph)
        return NSRect(x: origin.x + fragment.minX + point.x, y: origin.y + fragment.minY, width: 2, height: fragment.height)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Any selection change we didn't make (a click, undo, Find…) ends multi-cursor editing.
        if !isSettingCursors && !extraCursors.isEmpty {
            extraCursors = []
            onCursorsChange?()
        }
        if highlightsCurrentLine || !extraCursors.isEmpty { needsDisplay = true }
    }

    // MARK: Multiple cursors

    /// More than one cursor or selection (extra carets, or a column selection).
    var hasMultipleCursors: Bool { !extraCursors.isEmpty || selectedRanges.count > 1 }

    /// Every cursor/selection, the main one included, sorted.
    var allCursorRanges: [NSRange] {
        MultiCursor.normalize(selectedRanges.map(\.rangeValue) + extraCursors)
    }

    /// Makes `ranges` the cursors; `primary` (default: the last) becomes the real selection.
    func setCursors(_ ranges: [NSRange], primary: NSRange? = nil) {
        let all = MultiCursor.normalize(ranges)
        guard let main = primary.flatMap({ p in all.first { $0 == p || NSLocationInRange(p.location, $0) || $0.location == p.location } }) ?? all.last else { return }
        isSettingCursors = true
        setSelectedRange(main)
        extraCursors = all.filter { $0 != main }
        isSettingCursors = false
        needsDisplay = true
        onCursorsChange?()
    }

    /// Back to the single main cursor.
    func clearExtraCursors() {
        guard hasMultipleCursors else { return }
        let main = selectedRanges.last?.rangeValue ?? selectedRange()
        isSettingCursors = true
        setSelectedRange(main)
        extraCursors = []
        isSettingCursors = false
        needsDisplay = true
        onCursorsChange?()
    }

    /// Replaces every cursor range with its piece, as one undoable step; carets end up
    /// after each inserted piece.
    func replaceCursorRanges(_ ranges: [NSRange], with pieces: [String], actionName: String? = nil) {
        guard let storage = textStorage, ranges.count == pieces.count, !ranges.isEmpty else { return }
        guard shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: pieces) else { return }
        storage.beginEditing()
        for (range, piece) in zip(ranges, pieces).reversed() {
            storage.replaceCharacters(in: range, with: NSAttributedString(string: piece, attributes: typingAttributes))
        }
        storage.endEditing()
        didChangeText()
        if let actionName { undoManager?.setActionName(actionName) }
        let carets = MultiCursor.caretsAfterReplacing(ranges, insertedLengths: pieces.map { ($0 as NSString).length })
        setCursors(carets, primary: carets.last)
    }

    private func typeAtAllCursors(_ text: String) {
        let ranges = allCursorRanges
        replaceCursorRanges(ranges, with: Array(repeating: text, count: ranges.count))
    }

    /// Moves every cursor; `transform` gives the new caret location for each range.
    private func moveCursors(_ transform: (NSRange, NSString) -> Int) {
        let text = string as NSString
        let moved = allCursorRanges.map { NSRange(location: min(max(0, transform($0, text)), text.length), length: 0) }
        setCursors(moved, primary: moved.last)
    }

    // ⌘D
    @objc func selectNextOccurrence(_ sender: Any?) {
        let text = string as NSString
        let main = selectedRange()
        if main.length == 0 {
            // First press: select the word under the cursor.
            if let word = MultiCursor.wordRange(at: main.location, in: text) {
                setCursors(extraCursors + [word], primary: word)
                scrollRangeToVisible(word)
            }
            return
        }
        let needle = text.substring(with: main)
        guard let next = MultiCursor.nextOccurrence(of: needle, in: text, after: NSMaxRange(main), excluding: allCursorRanges) else {
            NSSound.beep()
            return
        }
        setCursors(allCursorRanges + [next], primary: next)
        scrollRangeToVisible(next)
        showFindIndicator(for: next)
    }

    // ⇧⌘L
    @objc func selectAllOccurrences(_ sender: Any?) {
        let text = string as NSString
        var main = selectedRange()
        if main.length == 0, let word = MultiCursor.wordRange(at: main.location, in: text) { main = word }
        guard main.length > 0 else { NSSound.beep(); return }
        // Tens of thousands of cursors would make every keystroke crawl.
        let all = MultiCursor.allOccurrences(of: text.substring(with: main), in: text, limit: Self.maxCursors + 1)
        guard all.count <= Self.maxCursors else { NSSound.beep(); return }
        setCursors(all, primary: main)
    }

    // ⌥⌘↑ / ⌥⌘↓
    @objc func addCursorAbove(_ sender: Any?) { addCursor(lines: -1) }
    @objc func addCursorBelow(_ sender: Any?) { addCursor(lines: 1) }

    private func addCursor(lines delta: Int) {
        let ranges = allCursorRanges
        guard let anchor = delta < 0 ? ranges.first : ranges.last else { return }
        let main = selectedRange()
        // Keep the column of the main cursor.
        let text = string as NSString
        let column = main.location - text.lineRange(for: NSRange(location: main.location, length: 0)).location
        guard let moved = MultiCursor.caret(movedFrom: anchor.location, lines: delta, in: text) else { NSSound.beep(); return }
        let lineStart = text.lineRange(for: NSRange(location: moved, length: 0)).location
        var lineEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: moved, length: 0))
        let caret = NSRange(location: min(lineStart + column, lineEnd), length: 0)
        setCursors(ranges + [caret], primary: caret)
        scrollRangeToVisible(caret)
    }

    // MARK: Multi-cursor editing and movement

    /// Esc: back to one cursor (otherwise Esc goes on to whoever handles it, e.g. a panel).
    override func cancelOperation(_ sender: Any?) {
        if hasMultipleCursors {
            clearExtraCursors()
        } else {
            nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: sender)
        }
    }

    /// A fold's ⋯ pill was clicked open.
    var onFoldsChanged: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        // A click on a fold's ⋯ pill opens it.
        if let layout = layoutManager as? EditorLayoutManager {
            let point = convert(event.locationInWindow, from: nil)
            let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            if let fold = layout.fold(atMarker: inContainer) {
                layout.unfoldOutermost(in: fold)
                onFoldsChanged?()
                return
            }
        }
        let flags = event.modifierFlags
        guard flags.contains(.option), !flags.contains(.command), !flags.contains(.shift), event.clickCount == 1 else {
            super.mouseDown(with: event)
            return
        }
        // ⌥-click adds a cursor; ⌥-drag makes a column selection (NSTextView's own).
        let before = allCursorRanges
        isSettingCursors = true
        super.mouseDown(with: event)          // returns when the mouse goes up
        isSettingCursors = false
        let after = selectedRanges.map(\.rangeValue)
        if after.count == 1, after[0].length == 0 {
            let click = after[0]
            if before.count > 1, let existing = before.firstIndex(where: { $0.length == 0 && $0.location == click.location }) {
                var remaining = before
                remaining.remove(at: existing)       // ⌥-click on a cursor removes it
                setCursors(remaining, primary: remaining.last)
            } else {
                setCursors(before + [click], primary: click)
            }
        } else {
            extraCursors = []
            onCursorsChange?()
        }
    }

    override func moveLeft(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveLeft(sender); return }
        moveCursors { range, text in
            range.length > 0 ? range.location : (range.location > 0 ? text.rangeOfComposedCharacterSequence(at: range.location - 1).location : 0)
        }
    }

    override func moveRight(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveRight(sender); return }
        moveCursors { range, text in
            range.length > 0 ? NSMaxRange(range) : (range.location < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: range.location)) : range.location)
        }
    }

    override func moveUp(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveUp(sender); return }
        moveCursors { range, text in MultiCursor.caret(movedFrom: range.location, lines: -1, in: text) ?? range.location }
    }

    override func moveDown(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveDown(sender); return }
        moveCursors { range, text in MultiCursor.caret(movedFrom: NSMaxRange(range), lines: 1, in: text) ?? NSMaxRange(range) }
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveToBeginningOfLine(sender); return }
        moveCursors { range, text in text.lineRange(for: NSRange(location: range.location, length: 0)).location }
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveToLeftEndOfLine(sender); return }
        moveToBeginningOfLine(sender)
    }

    override func moveToEndOfLine(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveToEndOfLine(sender); return }
        moveCursors { range, text in
            var end = 0
            text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: NSMaxRange(range), length: 0))
            return end
        }
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        guard hasMultipleCursors else { super.moveToRightEndOfLine(sender); return }
        moveToEndOfLine(sender)
    }

    override func deleteForward(_ sender: Any?) {
        guard hasMultipleCursors else { super.deleteForward(sender); return }
        let ranges = MultiCursor.rangesToDeleteForward(allCursorRanges, in: string as NSString)
        replaceCursorRanges(ranges, with: Array(repeating: "", count: ranges.count))
    }

    override func copy(_ sender: Any?) {
        guard hasMultipleCursors else { super.copy(sender); return }
        let text = string as NSString
        let pieces = allCursorRanges.filter { $0.length > 0 }.map { text.substring(with: $0) }
        guard !pieces.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pieces.joined(separator: "\n"), forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard hasMultipleCursors else { super.cut(sender); return }
        copy(sender)
        let ranges = allCursorRanges.filter { $0.length > 0 }
        guard !ranges.isEmpty else { return }
        replaceCursorRanges(ranges, with: Array(repeating: "", count: ranges.count), actionName: "Cut")
    }

    // MARK: Dropping files

    /// Files dropped from Finder open as tabs (folders in the sidebar). Hold ⌥ to insert
    /// their paths as text instead (the old behaviour).
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(in: sender.draggingPasteboard)
        guard !urls.isEmpty, !NSEvent.modifierFlags.contains(.option) else { return super.performDragOperation(sender) }
        for url in urls { WorkspaceWindowController.shared.open(url) }
        return true
    }

    static func fileURLs(in pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func paste(_ sender: Any?) {
        guard hasMultipleCursors, let clip = NSPasteboard.general.string(forType: .string) else { super.paste(sender); return }
        let ranges = allCursorRanges
        // One line per cursor when the counts match (e.g. copied from as many cursors).
        var lines = LineEnding.lf.normalize(clip).components(separatedBy: "\n")   // Windows text too
        if lines.count == ranges.count + 1, lines.last == "" { lines.removeLast() }
        let whole = keepsMixedLineEndings() ? clip : lineEnding().normalize(clip)
        let pieces = lines.count == ranges.count ? lines : Array(repeating: whole, count: ranges.count)
        replaceCursorRanges(ranges, with: pieces, actionName: "Paste")
    }

    /// Paste and text drops: line breaks become the document's own (CRLF text pasted into an
    /// LF file, or the reverse), so the text never holds a mix until Save cleans it up.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, !keepsMixedLineEndings(), let text = pboard.string(forType: .string) else {
            return super.readSelection(from: pboard, type: type)
        }
        let normalized = lineEnding().normalize(text)
        guard normalized != text else { return super.readSelection(from: pboard, type: type) }
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, shouldChangeText(in: range, replacementString: normalized) else { return false }
        textStorage?.replaceCharacters(in: range, with: normalized)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + (normalized as NSString).length, length: 0))
        return true
    }

    /// The full-width rectangle of the line the cursor is on (all wrapped parts), or nil
    /// when text is selected.
    private func currentLineRect() -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        let text = string as NSString

        var rect = NSRect.null
        let atEndAfterBreak = selection.location >= text.length &&
            (text.length == 0 || [0x0A, 0x0D].contains(text.character(at: text.length - 1)))
        if atEndAfterBreak {
            rect = (layoutManager as? EditorLayoutManager)?.emptyLastLineRect() ?? layoutManager.extraLineFragmentRect
        } else {
            let line = text.lineRange(for: NSRange(location: min(selection.location, text.length - 1), length: 0))
            let glyphs = layoutManager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
                rect = rect.union(fragment)
            }
        }
        guard !rect.isNull, rect.height > 0 else { return nil }
        _ = textContainer
        return NSRect(x: 0, y: rect.minY + textContainerOrigin.y, width: bounds.width, height: rect.height)
    }

    // MARK: Auto-indent

    override func insertNewline(_ sender: Any?) {
        if hasMultipleCursors {
            let text = string as NSString
            let ranges = allCursorRanges
            let pieces = ranges.map { range -> String in
                let start = text.lineRange(for: NSRange(location: range.location, length: 0)).location
                let before = text.substring(with: NSRange(location: start, length: range.location - start))
                return lineEnding().characters + String(Indentation.leadingWhitespace(of: Substring(before)))
            }
            replaceCursorRanges(ranges, with: pieces)
            return
        }
        let text = string as NSString
        let selection = selectedRange()
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        let indent = String(Indentation.leadingWhitespace(of: Substring(before)))
        let eol = lineEnding().characters

        // Between a pair like {|} → put the cursor on its own indented line.
        if let previous = character(at: selection.location - 1), let close = Self.pairs[previous],
           character(at: NSMaxRange(selection)) == close {
            let first = eol + indent + indentation().unit
            insertText(first + eol + indent, replacementRange: selection)
            setSelectedRange(NSRange(location: selection.location + (first as NSString).length, length: 0))
            return
        }
        insertText(eol + indent, replacementRange: selection)
    }

    // MARK: Tab / Shift-Tab

    override func insertTab(_ sender: Any?) {
        if hasMultipleCursors { typeAtAllCursors(indentation().unit); return }
        let selection = selectedRange()
        let selected = (string as NSString).substring(with: selection)
        if selected.contains(where: \.isNewline) {
            shiftRight(sender)
        } else {
            insertText(indentation().unit, replacementRange: selection)
        }
    }

    override func insertBacktab(_ sender: Any?) { shiftLeft(sender) }

    /// Format ▸ Shift Right (⌘]): indent every selected line.
    @objc func shiftRight(_ sender: Any?) {
        let unit = indentation().unit
        transformSelectedLines { $0.isEmpty ? $0 : unit + $0 }
    }

    /// Format ▸ Shift Left (⌘[): remove one level of indent from every selected line.
    @objc func shiftLeft(_ sender: Any?) {
        let width = indentation().width
        transformSelectedLines { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix(while: { $0 == " " }).count
            return String(line.dropFirst(min(spaces, width)))
        }
    }

    private func transformSelectedLines(_ transform: (String) -> String) {
        let text = string as NSString
        let range = text.lineRange(for: selectedRange())
        // Collect (line, terminator) pairs first: the enumeration closure may not capture `transform`.
        var lines: [(content: NSRange, enclosing: NSRange)] = []
        text.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) { _, lineRange, enclosingRange, _ in
            lines.append((lineRange, enclosingRange))
        }
        var output = ""
        for (content, enclosing) in lines {
            let terminator = NSRange(location: NSMaxRange(content), length: NSMaxRange(enclosing) - NSMaxRange(content))
            output += transform(text.substring(with: content)) + text.substring(with: terminator)
        }
        guard output != text.substring(with: range), shouldChangeText(in: range, replacementString: output) else { return }
        replaceCharacters(in: range, with: output)
        didChangeText()
        // Keep the whole block selected (without its final line break) so Tab can repeat.
        var length = (output as NSString).length
        if output.hasSuffix("\r\n") { length -= 2 } else if output.last?.isNewline == true { length -= 1 }
        setSelectedRange(NSRange(location: range.location, length: max(0, length)))
    }

    // MARK: Brackets

    /// Keyboard commands (arrows, delete, Return…): recorded while a macro is recorded.
    override func doCommand(by selector: Selector) {
        MacroRecorder.shared.recordCommand(selector, in: self)
        super.doCommand(by: selector)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound || replacementRange == selectedRange() {
            MacroRecorder.shared.recordInsert((insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? "", in: self)
        }
        if hasMultipleCursors, replacementRange.location == NSNotFound || replacementRange == selectedRange() {
            let typed = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
            typeAtAllCursors(typed)
            return
        }
        guard autoClosesBrackets, let typed = insertString as? String, typed.count == 1, let char = typed.first else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let selection = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        let next = character(at: NSMaxRange(selection))

        if let close = Self.pairs[char] {
            if selection.length > 0 {
                // Wrap the selection: (selected text)
                let inner = (string as NSString).substring(with: selection)
                super.insertText(String(char) + inner + String(close), replacementRange: selection)
                setSelectedRange(NSRange(location: selection.location + 1, length: (inner as NSString).length))
                return
            }
            if next == nil || next!.isWhitespace || Self.closers.contains(next!) {
                super.insertText(String(char) + String(close), replacementRange: selection)
                setSelectedRange(NSRange(location: selection.location + 1, length: 0))
                return
            }
        } else if Self.closers.contains(char), selection.length == 0, next == char {
            // Typing ")" right before an existing ")" just steps over it.
            setSelectedRange(NSRange(location: selection.location + 1, length: 0))
            flashMatchingBracket(at: selection.location)
            return
        }

        super.insertText(insertString, replacementRange: replacementRange)
        if Self.closers.contains(char) { flashMatchingBracket(at: selectedRange().location - 1) }
    }

    override func deleteBackward(_ sender: Any?) {
        if hasMultipleCursors {
            let ranges = MultiCursor.rangesToDeleteBackward(allCursorRanges, in: string as NSString)
            replaceCursorRanges(ranges, with: Array(repeating: "", count: ranges.count))
            return
        }
        let selection = selectedRange()
        // Backspace inside an empty pair "(|)" removes both.
        if autoClosesBrackets, selection.length == 0,
           let previous = character(at: selection.location - 1), let close = Self.pairs[previous],
           character(at: selection.location) == close {
            let pair = NSRange(location: selection.location - 1, length: 2)
            if shouldChangeText(in: pair, replacementString: "") {
                replaceCharacters(in: pair, with: "")
                didChangeText()
            }
            return
        }
        super.deleteBackward(sender)
    }

    private func flashMatchingBracket(at offset: Int) {
        guard let match = BracketMatcher.matchingOffset(in: string as NSString, bracketAt: offset) else { return }
        showFindIndicator(for: NSRange(location: match, length: 1))
    }

    /// The character at a UTF-16 offset (nil when out of range).
    private func character(at offset: Int) -> Character? {
        let text = string as NSString
        guard offset >= 0, offset < text.length else { return nil }
        return text.substring(with: text.rangeOfComposedCharacterSequence(at: offset)).first
    }
}
