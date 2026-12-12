import AppKit
import NimoCore

/// The text view: plain NSTextView plus code-editor habits —
/// current-line highlight, auto-indent, Tab/Shift-Tab indenting, auto-closing brackets.
@MainActor
final class EditorTextView: NSTextView {
    /// Line ending and indentation of the document (set by the window controller).
    var lineEnding: () -> LineEnding = { .lf }
    var indentation: () -> Indentation = { Indentation(usesTabs: false, width: 4) }

    var highlightsCurrentLine = true { didSet { needsDisplay = true } }
    var currentLineColor: NSColor = Theme.paper.currentLine { didSet { needsDisplay = true } }
    /// The document's undo manager, so edits are undoable even when this view isn't in a window.
    var documentUndoManager: () -> UndoManager? = { nil }

    override var undoManager: UndoManager? { documentUndoManager() ?? super.undoManager }
    var autoClosesBrackets = true

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    private static let closers: Set<Character> = [")", "]", "}"]

    // MARK: Current line highlight

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard highlightsCurrentLine, let lineRect = currentLineRect() else { return }
        currentLineColor.setFill()
        lineRect.intersection(rect).fill()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if highlightsCurrentLine { needsDisplay = true }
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

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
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
