import Foundation

/// Knows where every line starts, so "which line is character N on?" and "where does
/// line N start?" are instant even in huge files. Offsets are UTF-16 code units, the
/// unit NSString / NSTextView use. Line breaks: LF, CRLF and CR. Lines are 1-based.
public struct LineIndex: Sendable, Equatable {
    // Line starts are kept in blocks of about `blockSize` lines, each stored relative to the
    // block's base offset. An edit rewrites the starts of one block (or the few it spans)
    // and moves every later line by changing one base per block — so a keystroke costs the
    // same near the top of a million-line file as at the end (a flat array meant shifting
    // every later line start on each keystroke).
    static let blockSize = 1_024
    private var bases: [Int] = [0]
    private var blocks: [[Int]] = [[0]]
    /// 0-based number of the first line in each block.
    private var firstLines: [Int] = [0]

    public init() {}

    public init(_ text: NSString) {
        self.init(starts: [0] + Self.scan(text, from: 0, to: text.length))
    }

    public init(_ text: String) { self.init(text as NSString) }

    private init(starts: [Int]) {
        (bases, blocks) = Self.chunked(starts)
        recountFirstLines()
    }

    /// UTF-16 offset where each line starts (all of them: for tests and small texts).
    public var lineStarts: [Int] {
        zip(bases, blocks).flatMap { base, block in block.map { $0 + base } }
    }

    public static func == (a: LineIndex, b: LineIndex) -> Bool { a.lineStarts == b.lineStarts }

    public var lineCount: Int { firstLines[firstLines.count - 1] + blocks[blocks.count - 1].count }

    /// 1-based line number containing `offset`. Offsets past the end give the last line.
    public func lineNumber(at offset: Int) -> Int {
        // The last block starting at or before offset, then the last start in it.
        var low = 0, high = blocks.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if bases[mid] + blocks[mid][0] <= offset { low = mid } else { high = mid - 1 }
        }
        let block = blocks[low], relative = offset - bases[low]
        var first = 0, last = block.count - 1
        while first < last {
            let mid = (first + last + 1) / 2
            if block[mid] <= relative { first = mid } else { last = mid - 1 }
        }
        return firstLines[low] + first + 1
    }

    /// UTF-16 offset where 1-based `line` starts. Clamped to valid lines.
    public func startOffset(ofLine line: Int) -> Int {
        let index = min(max(line, 1), lineCount) - 1
        let (block, position) = locate(index)
        return bases[block] + blocks[block][position]
    }

    /// Updates the index after an edit, without rescanning the whole text.
    ///
    /// - Parameters:
    ///   - text: the text AFTER the edit.
    ///   - editedRange: the range in the NEW text that was inserted/replaced.
    ///   - changeInLength: new length minus old length.
    public mutating func update(_ text: NSString, editedRange: NSRange, changeInLength delta: Int) {
        let location = editedRange.location
        let oldEditEnd = location + editedRange.length - delta
        let newEditEnd = location + editedRange.length

        // Line starts that might change: (location ... oldEditEnd + 1) in old offsets.
        // A start at p means character p-1 is a line break, so starts before `location`
        // are untouched; one at oldEditEnd + 1 can change if a CR/LF pair formed or broke.
        // (Line 0 always starts at 0 and is never replaced.)
        let firstAffected = firstIndex(atLeast: max(location, 1))
        let firstUnaffected = max(firstAffected, firstIndex(atLeast: oldEditEnd + 2))
        let rescanned = Self.scan(text, from: max(0, location - 1), to: min(text.length, newEditEnd + 1))
            .filter { $0 >= location && $0 <= newEditEnd + 1 }

        // The blocks that hold the replaced starts: rebuild them from absolute offsets.
        let (startBlock, startPosition) = locate(firstAffected)
        let (endBlock, endPosition) = locate(firstUnaffected)
        let before = blocks[startBlock][..<startPosition].map { $0 + bases[startBlock] }
        let after = blocks[endBlock][endPosition...].map { $0 + bases[endBlock] + delta }
        let (newBases, newBlocks) = Self.chunked(before + rescanned + after)
        // Every later block moves by `delta`.
        for block in (endBlock + 1)..<blocks.count { bases[block] += delta }
        bases.replaceSubrange(startBlock...endBlock, with: newBases)
        blocks.replaceSubrange(startBlock...endBlock, with: newBlocks)
        if blocks.isEmpty { bases = [0]; blocks = [[0]] }
        recountFirstLines()
    }

    // MARK: Blocks

    /// Block and position of 0-based line `index` (`lineCount` gives the end of the last block).
    private func locate(_ index: Int) -> (block: Int, position: Int) {
        var low = 0, high = firstLines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if firstLines[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return (low, min(index - firstLines[low], blocks[low].count))
    }

    /// 0-based index of the first line starting at or after `offset` (`lineCount` if none).
    private func firstIndex(atLeast offset: Int) -> Int {
        // The first block whose last start reaches offset.
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if bases[mid] + blocks[mid][blocks[mid].count - 1] >= offset { high = mid } else { low = mid + 1 }
        }
        guard low < blocks.count else { return lineCount }
        let block = blocks[low], relative = offset - bases[low]
        var first = 0, last = block.count
        while first < last {
            let mid = (first + last) / 2
            if block[mid] >= relative { last = mid } else { first = mid + 1 }
        }
        return firstLines[low] + first
    }

    private mutating func recountFirstLines() {
        firstLines.removeAll(keepingCapacity: true)
        var line = 0
        for block in blocks {
            firstLines.append(line)
            line += block.count
        }
    }

    /// Absolute starts cut into blocks (relative to each block's first start).
    private static func chunked(_ starts: [Int]) -> (bases: [Int], blocks: [[Int]]) {
        var bases: [Int] = [], blocks: [[Int]] = []
        var index = 0
        while index < starts.count {
            let end = min(index + blockSize, starts.count)
            let base = starts[index]
            bases.append(base)
            blocks.append(starts[index..<end].map { $0 - base })
            index = end
        }
        return (bases, blocks)
    }

    /// Line starts produced by line breaks whose first character lies in `from ..< to`.
    static func scan(_ text: NSString, from: Int, to: Int) -> [Int] {
        guard from < to else { return [] }
        var starts: [Int] = []
        let length = text.length
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: chunk + 1)
        var position = from
        while position < to {
            // Read one extra character so a CR at the chunk edge can see a following LF.
            let count = min(chunk, to - position)
            let readCount = min(count + 1, length - position)
            buffer.withUnsafeMutableBufferPointer { pointer in
                text.getCharacters(pointer.baseAddress!, range: NSRange(location: position, length: readCount))
            }
            for i in 0..<count {
                let c = buffer[i]
                if c == 0x0A { // LF
                    starts.append(position + i + 1)
                } else if c == 0x0D { // CR: a line break unless followed by LF
                    let next: unichar? = i + 1 < readCount ? buffer[i + 1] : nil
                    if next != 0x0A { starts.append(position + i + 1) }
                }
            }
            position += count
        }
        return starts
    }
}
