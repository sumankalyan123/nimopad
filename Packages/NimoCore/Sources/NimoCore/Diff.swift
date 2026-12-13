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

    /// How much work a comparison may take. The diff's time grows with the square of the
    /// number of differing lines (measured: 20k vs 20k unrelated lines ≈ 5.5 s; 3,000 scattered
    /// changes in 150k lines ≈ 0.4 s). At this limit it's about 3–4 s; beyond, minutes.
    public static let defaultWorkLimit = 1_000_000_000

    public static func compare(_ left: String, _ right: String, options: Options = Options()) -> DiffResult {
        compare(left, right, options: options, workLimit: .max)!
    }

    /// Like `compare`, but returns nil instead of starting a comparison that would take
    /// minutes (two long texts that are mostly different).
    public static func compare(_ left: String, _ right: String, options: Options = Options(),
                               workLimit: Int) -> DiffResult? {
        let a = lines(of: left), b = lines(of: right)
        guard let (removed, inserted) = changedLines(a, b, options: options, workLimit: workLimit) else { return nil }
        return result(a, b, removed: removed, inserted: inserted)
    }

    /// Which line numbers were removed from `a` and inserted in `b`.
    private static func changedLines(_ a: [String], _ b: [String], options: Options,
                                     workLimit: Int) -> (Set<Int>, Set<Int>)? {
        // Lines become numbers (equal lines, equal numbers): comparing Ints is far quicker.
        var ids: [String: Int] = [:]
        func id(_ line: String) -> Int {
            let key = options.ignoreWhitespace ? squeezed(line) : line
            if let known = ids[key] { return known }
            ids[key] = ids.count
            return ids.count - 1
        }
        let x = a.map(id), y = b.map(id)
        // Lines that match at the start and the end aren't part of the problem.
        var prefix = 0
        while prefix < x.count, prefix < y.count, x[prefix] == y[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < x.count - prefix, suffix < y.count - prefix,
              x[x.count - 1 - suffix] == y[y.count - 1 - suffix] { suffix += 1 }
        let middleA = Array(x[prefix..<(x.count - suffix)]), middleB = Array(y[prefix..<(y.count - suffix)])

        // At least this many lines differ: those without a partner on the other side.
        var balance: [Int: Int] = [:]
        for line in middleA { balance[line, default: 0] += 1 }
        for line in middleB { balance[line, default: 0] -= 1 }
        let differing = balance.values.reduce(0) { $0 + abs($1) }
        let (work, overflow) = differing.multipliedReportingOverflow(by: differing)
        if overflow || work > workLimit { return nil }

        var removed = Set<Int>(), inserted = Set<Int>()
        for change in middleB.difference(from: middleA) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset + prefix)
            case .insert(let offset, _, _): inserted.insert(offset + prefix)
            }
        }
        return (removed, inserted)
    }

    private static func result(_ a: [String], _ b: [String], removed: Set<Int>, inserted: Set<Int>) -> DiffResult {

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
                let (l, r) = wordChanges(a[gone[k]], b[new[k]])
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

    /// The parts of two similar lines that differ, as UTF-16 ranges in each line.
    public static func wordChanges(_ left: String, _ right: String) -> (left: [NSRange], right: [NSRange]) {
        let a = tokens(left), b = tokens(right)
        let difference = b.map(\.text).difference(from: a.map(\.text))
        var l: [NSRange] = [], r: [NSRange] = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _): l.append(a[offset].range)
            case .insert(let offset, _, _): r.append(b[offset].range)
            }
        }
        return (merge(l), merge(r))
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
