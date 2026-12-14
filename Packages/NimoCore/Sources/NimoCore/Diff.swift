import Foundation

/// One row of a side-by-side comparison. Rows line up: a line added on the right has an
/// empty left side, and so on.
public struct DiffRow: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case same
        /// Only on the left (deleted).
        case removed
        /// Only on the right (inserted).
        case added
        /// On both sides but different; `leftChanges`/`rightChanges` mark the words.
        case changed
    }

    public var kind: Kind
    /// 0-based line numbers (nil for the empty side of an added/removed row).
    public var left: Int?
    public var right: Int?
    /// UTF-16 ranges inside the line that differ (changed rows only).
    public var leftChanges: [NSRange]
    public var rightChanges: [NSRange]

    public init(kind: Kind, left: Int?, right: Int?, leftChanges: [NSRange] = [], rightChanges: [NSRange] = []) {
        self.kind = kind
        self.left = left
        self.right = right
        self.leftChanges = leftChanges
        self.rightChanges = rightChanges
    }
}

/// The result of comparing two texts line by line.
public struct DiffResult: Sendable, Equatable {
    public var leftLines: [String]
    public var rightLines: [String]
    public var rows: [DiffRow]
    /// Runs of rows that differ (each is one "change" for next/previous).
    public var hunks: [Range<Int>]

    public init(leftLines: [String], rightLines: [String], rows: [DiffRow], hunks: [Range<Int>]) {
        self.leftLines = leftLines
        self.rightLines = rightLines
        self.rows = rows
        self.hunks = hunks
    }

    /// Nothing compared yet.
    public static let empty = DiffResult(leftLines: [], rightLines: [], rows: [], hunks: [])

    public var isIdentical: Bool { hunks.isEmpty }
    public var addedCount: Int { rows.filter { $0.kind == .added }.count }
    public var removedCount: Int { rows.filter { $0.kind == .removed }.count }
    public var changedCount: Int { rows.filter { $0.kind == .changed }.count }
}

/// Line diff (Myers, via Swift's `CollectionDifference`) plus a word diff inside changed lines.
public enum LineDiff {
    public struct Options: Sendable, Equatable {
        /// Treat lines that differ only in spaces/tabs as equal.
        public var ignoreWhitespace: Bool
        public init(ignoreWhitespace: Bool = false) { self.ignoreWhitespace = ignoreWhitespace }
    }

    /// How much work a comparison may take, in steps of the diff (one step ≈ comparing two
    /// lines; about 175 million a second in a release build). At this limit it gives up after
    /// under 2 s, whatever the texts look like (unrelated, shuffled, reversed…). Meant for
    /// the background.
    public static let defaultWorkLimit = 300_000_000
    /// For a comparison done while you wait: under 0.1 s.
    public static let interactiveWorkLimit = 15_000_000

    public static func compare(_ left: String, _ right: String, options: Options = Options()) -> DiffResult {
        compare(left, right, options: options, workLimit: .max)!
    }

    /// Like `compare`, but returns nil instead of going past `workLimit` steps (texts too
    /// different to compare) or when `isCancelled` says so.
    public static func compare(_ left: String, _ right: String, options: Options = Options(),
                               workLimit: Int, isCancelled: @escaping () -> Bool = { false }) -> DiffResult? {
        let a = lines(of: left), b = lines(of: right)
        guard let (removed, inserted) = changedLines(a, b, options: options, workLimit: workLimit,
                                                     isCancelled: isCancelled) else { return nil }
        return result(a, b, removed: removed, inserted: inserted, isCancelled: isCancelled)
    }

    /// Which line numbers were removed from `a` and inserted in `b`.
    private static func changedLines(_ a: [String], _ b: [String], options: Options, workLimit: Int,
                                     isCancelled: @escaping () -> Bool) -> (Set<Int>, Set<Int>)? {
        // Lines become numbers (equal lines, equal numbers): comparing Ints is far quicker.
        var ids: [String: Int] = [:]
        func id(_ line: String) -> Int {
            let key = options.ignoreWhitespace ? squeezed(line) : line
            if let known = ids[key] { return known }
            ids[key] = ids.count
            return ids.count - 1
        }
        let x = a.map(id), y = b.map(id)

        // A quick "no": at least this many lines differ (those without a partner on the other
        // side), and the diff needs about half that number squared steps to find them.
        var balance: [Int: Int] = [:]
        for line in x { balance[line, default: 0] += 1 }
        for line in y { balance[line, default: 0] -= 1 }
        let unmatched = balance.values.reduce(0) { $0 + abs($1) }
        let (minimum, overflow) = unmatched.multipliedReportingOverflow(by: unmatched)
        if overflow || minimum / 2 > workLimit { return nil }

        guard let (removedFlags, insertedFlags) = try? MyersDiff.run(x, y, stepLimit: workLimit,
                                                                     isCancelled: isCancelled) else { return nil }
        var removed = Set<Int>(), inserted = Set<Int>()
        for (index, flag) in removedFlags.enumerated() where flag { removed.insert(index) }
        for (index, flag) in insertedFlags.enumerated() where flag { inserted.insert(index) }
        return (removed, inserted)
    }

    private static func result(_ a: [String], _ b: [String], removed: Set<Int>, inserted: Set<Int>,
                               isCancelled: @escaping () -> Bool) -> DiffResult {
        var wordBudget = wordDiffBudget   // shared by all changed lines

        var rows: [DiffRow] = []
        rows.reserveCapacity(max(a.count, b.count))
        var i = 0, j = 0
        while i < a.count || j < b.count {
            var gone: [Int] = [], new: [Int] = []
            while i < a.count, removed.contains(i) { gone.append(i); i += 1 }
            while j < b.count, inserted.contains(j) { new.append(j); j += 1 }
            if gone.isEmpty && new.isEmpty {
                if i < a.count, j < b.count {
                    rows.append(DiffRow(kind: .same, left: i, right: j))
                }
                i += 1; j += 1
                continue
            }
            // Pair removed and inserted lines as "changed" rows, the rest stay one-sided.
            let paired = min(gone.count, new.count)
            for k in 0..<paired {
                let (l, r) = wordChanges(a[gone[k]], b[new[k]], budget: &wordBudget, isCancelled: isCancelled)
                rows.append(DiffRow(kind: .changed, left: gone[k], right: new[k], leftChanges: l, rightChanges: r))
            }
            for k in paired..<gone.count { rows.append(DiffRow(kind: .removed, left: gone[k], right: nil)) }
            for k in paired..<new.count { rows.append(DiffRow(kind: .added, left: nil, right: new[k])) }
        }

        var hunks: [Range<Int>] = []
        var start: Int?
        for (index, row) in rows.enumerated() {
            if row.kind == .same {
                if let s = start { hunks.append(s..<index); start = nil }
            } else if start == nil {
                start = index
            }
        }
        if let s = start { hunks.append(s..<rows.count) }
        return DiffResult(leftLines: a, rightLines: b, rows: rows, hunks: hunks)
    }

    /// Splits text into lines (LF, CRLF or CR), without the line breaks. A final line
    /// break doesn't add an empty last line; empty text has no lines.
    public static func lines(of text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var result: [String] = []
        (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (text as NSString).length),
                                               options: [.byLines]) { line, _, _, _ in
            result.append(line ?? "")
        }
        return result
    }

    private static func squeezed(_ line: String) -> String {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    // MARK: Word diff

    /// Steps of word diff for all the changed lines of one comparison together (about 0.1 s).
    /// Past it — or for lines longer than `maxWordDiffLength` — a changed line is marked
    /// from its first to its last differing character instead (instant, but coarser).
    static let wordDiffBudget = 20_000_000
    static let maxWordDiffLength = 50_000

    /// The parts of two similar lines that differ, as UTF-16 ranges in each line.
    public static func wordChanges(_ left: String, _ right: String) -> (left: [NSRange], right: [NSRange]) {
        var budget = wordDiffBudget
        return wordChanges(left, right, budget: &budget, isCancelled: { false })
    }

    static func wordChanges(_ left: String, _ right: String, budget: inout Int,
                            isCancelled: @escaping () -> Bool) -> (left: [NSRange], right: [NSRange]) {
        let leftText = left as NSString, rightText = right as NSString
        if budget > 0, leftText.length <= maxWordDiffLength, rightText.length <= maxWordDiffLength {
            let a = tokens(left), b = tokens(right)
            var ids: [String: Int] = [:]
            func id(_ text: String) -> Int {
                if let known = ids[text] { return known }
                ids[text] = ids.count
                return ids.count - 1
            }
            let x = a.map { id($0.text) }, y = b.map { id($0.text) }
            var used = 0
            if let (removed, inserted) = try? MyersDiff.run(x, y, stepLimit: budget, stepsUsed: &used,
                                                            isCancelled: isCancelled) {
                budget -= used
                let l = removed.indices.filter { removed[$0] }.map { a[$0].range }
                let r = inserted.indices.filter { inserted[$0] }.map { b[$0].range }
                return (merge(l), merge(r))
            }
            budget = 0
        }
        return changedSpan(leftText, rightText)
    }

    /// What lies between the common start and the common end of two lines.
    static func changedSpan(_ left: NSString, _ right: NSString) -> (left: [NSRange], right: [NSRange]) {
        let shorter = min(left.length, right.length)
        var prefix = 0
        while prefix < shorter, left.character(at: prefix) == right.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              left.character(at: left.length - 1 - suffix) == right.character(at: right.length - 1 - suffix) { suffix += 1 }
        let l = NSRange(location: prefix, length: left.length - suffix - prefix)
        let r = NSRange(location: prefix, length: right.length - suffix - prefix)
        return (l.length > 0 ? [l] : [], r.length > 0 ? [r] : [])
    }

    struct Token { let text: String; let range: NSRange }

    /// Words, runs of spaces, and single other characters.
    static func tokens(_ line: String) -> [Token] {
        let string = line as NSString
        var result: [Token] = []
        var index = 0
        func kind(_ c: unichar) -> Int {
            if let scalar = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(scalar) || c == 0x5F { return 0 }
            if c == 0x20 || c == 0x09 { return 1 }
            return 2
        }
        while index < string.length {
            let start = index
            let k = kind(string.character(at: index))
            index += 1
            if k != 2 { while index < string.length, kind(string.character(at: index)) == k { index += 1 } }
            let range = NSRange(location: start, length: index - start)
            result.append(Token(text: string.substring(with: range), range: range))
        }
        return result
    }

    /// Joins touching/overlapping ranges.
    static func merge(_ ranges: [NSRange]) -> [NSRange] {
        var merged: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

extension DiffResult {
    /// The same comparison seen from the other side (left and right swapped).
    public var swapped: DiffResult {
        DiffResult(leftLines: rightLines, rightLines: leftLines,
                   rows: rows.map { row in
                       let kind: DiffRow.Kind = row.kind == .added ? .removed : row.kind == .removed ? .added : row.kind
                       return DiffRow(kind: kind, left: row.right, right: row.left, leftChanges: row.rightChanges, rightChanges: row.leftChanges)
                   },
                   hunks: hunks)
    }

    /// Takes one change back from the left side: the range of `rightText` that holds the
    /// change's right-hand lines, and the left-hand lines to put there (in the right text's
    /// line ending). Nil if `rightText` no longer has the lines this result was made from.
    public func replacement(forHunk index: Int, inRight rightText: String) -> (range: NSRange, text: String)? {
        guard hunks.indices.contains(index) else { return nil }
        let hunkRows = rows[hunks[index]]
        let leftNew = hunkRows.compactMap(\.left).map { leftLines[$0] }
        let rightIndexes = hunkRows.compactMap(\.right)
        let string = rightText as NSString
        var lines: [NSRange] = []          // each line with its line break
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length),
                                   options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            lines.append(enclosing)
        }
        guard lines.count == rightLines.count else { return nil }
        let eol = (LineEnding.detect(in: rightText) ?? .lf).characters
        let endsWithBreak = rightText.last.map { $0 == "\n" || $0 == "\r" || $0 == "\r\n" } ?? false
        if let first = rightIndexes.first, let last = rightIndexes.last {
            let start = lines[first].location
            let range = NSRange(location: start, length: NSMaxRange(lines[last]) - start)
            let lastHadBreak = last < lines.count - 1 || endsWithBreak
            var text = leftNew.joined(separator: eol)
            if !leftNew.isEmpty && lastHadBreak { text += eol }
            return (range, text)
        }
        // Lines only on the left: insert them before the next line the right side has.
        if let next = rows[hunks[index].upperBound...].first(where: { $0.right != nil })?.right {
            return (NSRange(location: lines[next].location, length: 0), leftNew.joined(separator: eol) + eol)
        }
        let prefix = string.length == 0 || endsWithBreak ? "" : eol
        return (NSRange(location: string.length, length: 0), prefix + leftNew.joined(separator: eol) + (endsWithBreak ? eol : ""))
    }
}
