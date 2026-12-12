import Foundation

/// Knows where every line starts, so "which line is character N on?" and "where does
/// line N start?" are instant even in huge files. Offsets are UTF-16 code units, the
/// unit NSString / NSTextView use. Line breaks: LF, CRLF and CR. Lines are 1-based.
public struct LineIndex: Sendable, Equatable {
    /// UTF-16 offset where each line starts. Always begins with 0.
    public private(set) var lineStarts: [Int] = [0]

    public init() {}

    public init(_ text: NSString) {
        lineStarts = Self.scan(text, from: 0, to: text.length)
        lineStarts.insert(0, at: 0)
    }

    public init(_ text: String) { self.init(text as NSString) }

    public var lineCount: Int { lineStarts.count }

    /// 1-based line number containing `offset`. Offsets past the end give the last line.
    public func lineNumber(at offset: Int) -> Int {
        // Binary search: last start that is <= offset.
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    /// UTF-16 offset where 1-based `line` starts. Clamped to valid lines.
    public func startOffset(ofLine line: Int) -> Int {
        lineStarts[min(max(line, 1), lineStarts.count) - 1]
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
        let firstAffected = lineStarts.firstIndex(where: { $0 >= location && $0 != 0 }) ?? lineStarts.count
        let firstUnaffected = lineStarts[firstAffected...].firstIndex(where: { $0 > oldEditEnd + 1 }) ?? lineStarts.count

        let rescanned = Self.scan(text, from: max(0, location - 1), to: min(text.length, newEditEnd + 1))
            .filter { $0 >= location && $0 <= newEditEnd + 1 }
        let shifted = lineStarts[firstUnaffected...].map { $0 + delta }

        lineStarts.replaceSubrange(firstAffected..., with: rescanned + shifted)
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
