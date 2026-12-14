import Foundation

/// The text logic behind multiple cursors: tidying cursor lists, where cursors end up after
/// an edit, and finding the next occurrence for ⌘D. All in UTF-16 offsets (NSString).
public enum MultiCursor {
    /// Sorted by location, overlapping or touching selections merged, duplicates removed.
    public static func normalize(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { ($0.location, $0.length) < ($1.location, $1.length) }) {
            if let last = result.last {
                let overlaps = range.location < NSMaxRange(last) ||
                    (range.location == NSMaxRange(last) && (range.length > 0 && last.length > 0))
                if range == last || (range.length == 0 && last.length == 0 && range.location == last.location) { continue }
                if overlaps {
                    result[result.count - 1] = NSUnionRange(last, range)
                    continue
                }
                // A caret inside or at the edge of a selection belongs to it.
                if range.length == 0 && range.location <= NSMaxRange(last) && last.length > 0 { continue }
                // Also when the caret sits at the selection's start (sorted before it).
                if last.length == 0 && range.length > 0 && last.location == range.location {
                    result[result.count - 1] = range
                    continue
                }
            }
            result.append(range)
        }
        return result
    }

    /// Where the carets go after replacing each of `ranges` (normalized, ascending) with
    /// text of the given UTF-16 lengths: right after each inserted piece.
    public static func caretsAfterReplacing(_ ranges: [NSRange], insertedLengths: [Int]) -> [NSRange] {
        var shift = 0
        var carets: [NSRange] = []
        for (range, length) in zip(ranges, insertedLengths) {
            carets.append(NSRange(location: range.location + shift + length, length: 0))
            shift += length - range.length
        }
        return carets
    }

    /// Applies replacements (one per range, ranges normalized and ascending) to `text` and
    /// returns the new text and carets. The app does the same edit through NSTextView (for
    /// undo); this is the reference the tests check it against.
    public static func replace(in text: String, ranges: [NSRange], with pieces: [String]) -> (text: String, carets: [NSRange]) {
        let output = NSMutableString(string: text)
        for (range, piece) in zip(ranges, pieces).reversed() {
            output.replaceCharacters(in: range, with: piece)
        }
        return (output as String, caretsAfterReplacing(ranges, insertedLengths: pieces.map { ($0 as NSString).length }))
    }

    /// For Backspace: each caret deletes the character before it (a whole emoji or
    /// accented letter); each selection deletes itself. Carets at the start stay put.
    public static func rangesToDeleteBackward(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        normalize(ranges.map { range in
            guard range.length == 0 else { return range }
            guard range.location > 0 else { return range }
            return text.rangeOfComposedCharacterSequence(at: range.location - 1)
        })
    }

    /// For Delete (fn-Backspace): each caret deletes the character after it.
    public static func rangesToDeleteForward(_ ranges: [NSRange], in text: NSString) -> [NSRange] {
        normalize(ranges.map { range in
            guard range.length == 0 else { return range }
            guard range.location < text.length else { return range }
            return text.rangeOfComposedCharacterSequence(at: range.location)
        })
    }

    /// The word around a caret (letters, digits, `_`), or nil when not on a word.
    public static func wordRange(at location: Int, in text: NSString) -> NSRange? {
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < text.length, let scalar = Unicode.Scalar(text.character(at: i)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        var start = location, end = location
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// ⌘D: the next occurrence of `needle` after `location`, wrapping around, that isn't
    /// already selected. Nil when there is none.
    public static func nextOccurrence(of needle: String, in text: NSString, after location: Int,
                                      excluding taken: [NSRange], caseSensitive: Bool = true) -> NSRange? {
        guard !needle.isEmpty else { return nil }
        let options: NSString.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        let searchAreas = [NSRange(location: location, length: text.length - location),
                           NSRange(location: 0, length: location)]
        for area in searchAreas where area.length > 0 {
            var from = area.location
            while from < NSMaxRange(area) {
                let found = text.range(of: needle, options: options,
                                       range: NSRange(location: from, length: NSMaxRange(area) - from))
                guard found.location != NSNotFound else { break }
                if !taken.contains(where: { NSIntersectionRange($0, found).length > 0 || $0 == found }) { return found }
                from = found.location + max(found.length, 1)
            }
        }
        return nil
    }

    /// Every occurrence of `needle` (for "Select All Occurrences").
    /// Stops after `limit` occurrences.
    public static func allOccurrences(of needle: String, in text: NSString, caseSensitive: Bool = true,
                                      limit: Int = .max) -> [NSRange] {
        guard !needle.isEmpty else { return [] }
        let options: NSString.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        var found: [NSRange] = []
        var from = 0
        while from < text.length {
            let range = text.range(of: needle, options: options, range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound else { break }
            found.append(range)
            if found.count >= limit { break }
            from = NSMaxRange(range)
        }
        return found
    }

    /// The same column on the line above/below each caret (for "Add Cursor Above/Below").
    /// Returns nil for a caret already on the first/last line.
    public static func caret(movedFrom location: Int, lines delta: Int, in text: NSString) -> Int? {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        let column = location - start
        if delta < 0 {
            guard start > 0 else { return nil }
            var s = 0, e = 0, ce = 0
            text.getLineStart(&s, end: &e, contentsEnd: &ce, for: NSRange(location: start - 1, length: 0))
            return min(s + column, ce)
        } else {
            if end >= text.length {
                guard contentsEnd < end else { return nil }   // the last line: nothing below
                return text.length                             // the empty line after a final line break
            }
            var s = 0, e = 0, ce = 0
            text.getLineStart(&s, end: &e, contentsEnd: &ce, for: NSRange(location: end, length: 0))
            return min(s + column, ce)
        }
    }
}

/// Edit ▸ Insert Number Sequence: one number per cursor (column editing).
public enum NumberSequence {
    /// `count` numbers from `start` by `step`, padded with zeros to `width` digits, in
    /// decimal or hexadecimal (uppercase).
    public static func make(count: Int, start: Int, step: Int, width: Int = 0, hex: Bool = false) -> [String] {
        (0..<max(0, count)).map { index in
            let (product, overflow1) = step.multipliedReportingOverflow(by: index)
            let (value, overflow2) = start.addingReportingOverflow(product)
            let number = overflow1 || overflow2 ? 0 : value
            let digits = hex ? String(abs(number), radix: 16, uppercase: true) : String(abs(number))
            let padded = String(repeating: "0", count: max(0, width - digits.count)) + digits
            return number < 0 ? "-" + padded : padded
        }
    }
}
