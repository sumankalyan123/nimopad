import Foundation

public enum LargeFileError: Error, Equatable, Sendable {
    case binary
    /// Large-file mode reads byte-based encodings (UTF-8, Latin…); not UTF-16/32.
    case unsupportedEncoding(TextEncoding)
}

/// A huge text file shown without loading it: bytes are read from the file as needed
/// (`pread`), a background pass records where lines start, and only the lines on screen are
/// decoded. Read-only.
///
/// Not memory-mapped on purpose: if another program shortens a mapped file (log rotation,
/// `> app.log`), touching the lost pages kills the app (SIGBUS). A read past the new end
/// just returns fewer bytes. The file stays open, so a deleted file still reads.
///
/// The line index is sparse — the start of every 64th line — so a 10-million-line file
/// needs ~1.2 MB of index instead of 80 MB.
public final class LargeTextFile: @unchecked Sendable {   // the index and caches are guarded by `lock`
    public let url: URL
    /// The file's size: when it was opened, or after `extend()` saw it grow (logs).
    public var byteCount: Int { lock.withLock { size } }
    private var size: Int
    public let encoding: TextEncoding
    /// Bytes of byte-order mark at the start (skipped).
    public let contentStart: Int

    static let stride = 64
    private let descriptor: Int32
    private let lock = NSLock()
    private var sparse: [Int] = []           // sparse[k] = byte offset of line k * stride
    private var countedLines = 0             // lines whose start is known
    private var indexedUpTo = 0              // bytes scanned so far
    private var finished = false
    /// Recently read blocks of the file, and line starts found between sparse entries.
    private static let blockSize = 256 * 1024
    private var blocks: [Int: Data] = [:]
    private var blockOrder: [Int] = []
    private var knownStarts: [Int: Int] = [:]

    public init(url: URL) throws {
        self.url = url
        descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url]) }
        var info = stat()
        let byteCount = fstat(descriptor, &info) == 0 ? Int(info.st_size) : 0
        size = byteCount
        let head = Self.read(descriptor, 0..<min(byteCount, 256 * 1024))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) {
            encoding = .utf8; contentStart = 3
        } else {
            // A character cut in half at the end of the sample isn't a sign of another encoding.
            let sample = head.count < byteCount ? TextCodec.droppingIncompleteUTF8Tail(head) : head
            let decoded: DecodedText
            do { decoded = try TextCodec.decode(sample) } catch { close(descriptor); throw LargeFileError.binary }
            guard !decoded.encoding.isMultiByteUnit else {
                close(descriptor)
                throw LargeFileError.unsupportedEncoding(decoded.encoding)
            }
            encoding = decoded.encoding; contentStart = 0
        }
        sparse = [contentStart]
        countedLines = byteCount > contentStart ? 1 : 0
        indexedUpTo = contentStart
    }

    deinit { close(descriptor) }

    /// For tests and small inputs: index everything now.
    public convenience init(url: URL, indexNow: Bool) throws {
        try self.init(url: url)
        if indexNow { buildIndex() }
    }

    // MARK: Reading bytes

    /// Bytes in `range` — fewer if the file has shrunk since it was opened.
    public func bytes(in range: Range<Int>) -> Data { Self.read(descriptor, range) }

    private static func read(_ descriptor: Int32, _ range: Range<Int>) -> Data {
        guard !range.isEmpty else { return Data() }
        var data = Data(count: range.count)
        let got = data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var done = 0
            while done < range.count {
                let count = pread(descriptor, base + done, range.count - done, off_t(range.lowerBound + done))
                if count > 0 { done += count } else if count < 0 && errno == EINTR { continue } else { break }
            }
            return done
        }
        if got < range.count { data.count = got }
        return data
    }

    /// A cached block of the file (lines are read many times while scrolling).
    private func block(_ number: Int) -> Data {
        if let cached = lock.withLock({ blocks[number] }) { return cached }
        let start = number * Self.blockSize
        let data = bytes(in: start..<min(start + Self.blockSize, byteCount))
        lock.withLock {
            blocks[number] = data
            blockOrder.append(number)
            if blockOrder.count > 16 { blocks[blockOrder.removeFirst()] = nil }
        }
        return data
    }

    private func byte(at offset: Int) -> UInt8? {
        let data = block(offset / Self.blockSize)
        let index = offset % Self.blockSize
        return index < data.count ? data[data.startIndex + index] : nil
    }

    /// The offset of the first line feed in [from, end), or nil.
    private func firstLineFeed(from: Int, before end: Int) -> Int? {
        var position = from
        while position < end {
            let number = position / Self.blockSize
            let data = block(number)
            let blockStart = number * Self.blockSize
            let scanEnd = min(end, blockStart + data.count)
            guard scanEnd > position else { return nil }   // the file is shorter now
            let hit: Int? = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
                guard let base = raw.baseAddress,
                      let found = memchr(base + (position - blockStart), 0x0A, scanEnd - position) else { return nil }
                return blockStart + base.distance(to: found)
            }
            if let hit { return hit }
            position = scanEnd
        }
        return nil
    }

    // MARK: Index

    public var isIndexed: Bool { lock.withLock { finished } }
    /// Lines known so far (all of them once `isIndexed`).
    public var lineCount: Int { lock.withLock { countedLines } }
    public var indexProgress: Double {
        lock.withLock { size == 0 ? 1 : Double(indexedUpTo) / Double(size) }
    }

    /// Scans the file for line breaks (call on a background thread). Progress is visible
    /// through `lineCount` / `indexProgress` while it runs.
    public func buildIndex(isCancelled: () -> Bool = { false }) {
        let total = byteCount
        var offset = lock.withLock { indexedUpTo }
        var lines = lock.withLock { countedLines }
        let chunk = 8 * 1024 * 1024
        while offset < total {
            if isCancelled() { return }
            let end = min(total, offset + chunk)
            let data = bytes(in: offset..<end)
            var newStarts: [Int] = []
            let chunkStart = offset
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                var cursor = 0
                while cursor < raw.count, let hit = memchr(base + cursor, 0x0A, raw.count - cursor) {
                    cursor = base.distance(to: hit) + 1
                    let next = chunkStart + cursor
                    if next < total {
                        if lines % Self.stride == 0 { newStarts.append(next) }   // line `lines` starts at `next`
                        lines += 1
                    }
                }
            }
            let shrunk = data.count < end - offset   // cut short by another program: stop here
            offset = shrunk ? total : end
            let progressLines = lines
            lock.withLock {
                sparse.append(contentsOf: newStarts)
                countedLines = progressLines
                indexedUpTo = offset
            }
            if shrunk { break }
        }
        lock.withLock { finished = true }
    }

    // MARK: Growing (logs)

    public enum SizeChange: Sendable, Equatable {
        case unchanged
        /// New bytes were added at the end: call `buildIndex()` to count their lines.
        case grew(from: Int)
        /// The file got shorter, or another file took its place (a log was rotated or
        /// emptied, a file saved by replacing it): open it again.
        case shrank
    }

    /// Looks at the file's size on disk again. Appended text becomes readable; the index
    /// continues from where it stopped (call `buildIndex()` after `.grew`).
    public func extend() -> SizeChange {
        var info = stat(), onDisk = stat()
        guard fstat(descriptor, &info) == 0 else { return .unchanged }
        // Renamed away or replaced: what's at the path now is another file.
        if stat(url.path, &onDisk) != 0 || onDisk.st_ino != info.st_ino || onDisk.st_dev != info.st_dev { return .shrank }
        let newSize = Int(info.st_size)
        let old = byteCount
        if newSize == old { return .unchanged }
        if newSize < old { return .shrank }
        let endedWithLineFeed = old > contentStart && byte(at: old - 1) == 0x0A
        lock.withLock {
            size = newSize
            finished = false
            // The last block may have been read while the file was shorter.
            let last = max(old - 1, 0) / Self.blockSize
            blocks[last] = nil
            blockOrder.removeAll { $0 == last }
            if countedLines == 0 {
                countedLines = 1            // the file was empty: line 0 starts now
            } else if endedWithLineFeed, indexedUpTo >= old {
                // The scan stopped at a line feed at the very end: the next line starts here.
                if countedLines % Self.stride == 0 { sparse.append(old) }
                countedLines += 1
            }
        }
        return .grew(from: old)
    }

    // MARK: Filtering

    /// Lines (0-based, ascending) that contain `query` (or match it as a regular expression),
    /// from line `firstLine` on, at most `limit`. Needs the index up to where it looks;
    /// returns nil if cancelled.
    public func lines(matching query: String, options: SearchOptions, from firstLine: Int = 0, limit: Int = 5_000_000,
                      isCancelled: () -> Bool = { false }) -> [Int]? {
        guard !query.isEmpty else { return [] }
        var result: [Int] = []
        let count = lineCount
        if options.regex || options.wholeWord {
            guard let search = try? TextSearch(query: query, options: options) else { return [] }
            var line = firstLine
            while line < count, result.count < limit {
                if line % 4096 == 0, isCancelled() { return nil }
                if !search.ranges(in: self.line(line, maxLength: 4_000), limit: 1).isEmpty { result.append(line) }
                line += 1
            }
            return result
        }
        guard var offset = firstLine < count ? byteRange(ofLine: firstLine)?.lowerBound : nil else { return [] }
        while result.count < limit {
            if isCancelled() { return nil }
            guard let hit = find(query, from: offset, forward: true, caseSensitive: options.caseSensitive, isCancelled: isCancelled),
                  hit.byteOffset >= offset else { break }          // wrapped around: done
            if result.last != hit.line { result.append(hit.line) }
            // On to the next line (always past this match, so the loop ends).
            let lineEnd = byteRange(ofLine: hit.line)?.upperBound ?? hit.byteOffset
            let next = max(lineEnd + 1, hit.byteOffset + max(hit.byteLength, 1))
            guard next > offset, next < byteCount else { break }
            offset = next
        }
        return result
    }

    // MARK: Reading lines

    /// Where line `index` starts, or nil past the end.
    private func lineStart(_ index: Int) -> Int? {
        let (start, known, remembered) = lock.withLock { () -> (Int?, Int, Int?) in
            let block = index / Self.stride
            return (block < sparse.count ? sparse[block] : nil, countedLines, knownStarts[index])
        }
        guard index >= 0, index < known, var position = start else { return nil }
        if let remembered { return remembered }
        var found: [Int: Int] = [:]
        for line in (index - index % Self.stride + 1)...max(index, index - index % Self.stride + 1) where line <= index {
            if let cached = lock.withLock({ knownStarts[line] }) { position = cached; continue }
            guard let feed = firstLineFeed(from: position, before: byteCount) else { return nil }
            position = feed + 1
            found[line] = position
        }
        lock.withLock {
            if knownStarts.count > 200_000 { knownStarts.removeAll() }
            knownStarts.merge(found) { a, _ in a }
        }
        return position
    }

    /// The byte range of line `index` (without its line break), or nil past the end.
    public func byteRange(ofLine index: Int) -> Range<Int>? {
        guard let start = lineStart(index) else { return nil }
        var end = firstLineFeed(from: start, before: byteCount) ?? byteCount
        if end > start, byte(at: end - 1) == 0x0D { end -= 1 }
        return start..<end
    }

    /// Line `index` as text (very long lines cut at `maxLength` characters; `.max` for all).
    public func line(_ index: Int, maxLength: Int = 20_000) -> String {
        guard let start = lineStart(index) else { return "" }
        // At most 4 bytes a character: no need to look further for the end of the line.
        let (budget, overflow) = maxLength.multipliedReportingOverflow(by: 4)
        let limit = overflow || budget >= byteCount - start ? byteCount : start + budget
        var end = firstLineFeed(from: start, before: limit) ?? limit
        if end > start, end < limit || limit == byteCount, byte(at: end - 1) == 0x0D { end -= 1 }
        let text = decode(bytes(in: start..<end))
        return text.count > maxLength ? String(text.prefix(maxLength)) + " …" : text
    }

    private func decode(_ bytes: Data) -> String {
        if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
        return String(data: bytes, encoding: encoding.stringEncoding) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// Which line a byte offset is on (0-based).
    public func lineIndex(forByteOffset offset: Int) -> Int {
        let (starts, known) = lock.withLock { (sparse, countedLines) }
        guard !starts.isEmpty else { return 0 }
        // Last sparse entry at or before offset.
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        var line = low * Self.stride
        var position = starts[low]
        while position < offset, let feed = firstLineFeed(from: position, before: offset) {
            position = feed + 1
            if position <= offset { line += 1 }
        }
        return min(line, max(known - 1, 0))
    }

    // MARK: Search

    public struct Hit: Sendable, Equatable {
        public var line: Int        // 0-based
        public var byteOffset: Int
        public var byteLength: Int
    }

    /// Finds `query` starting at `byteOffset` (forward) or before it (backward), wrapping
    /// around once. Case-insensitive matching folds ASCII letters only.
    ///
    /// Fast even in debug builds: the file is read in 4 MB windows, candidates come from
    /// `memchr`/`memmem` (SIMD in libc) on the needle's rarest byte, and only those spots
    /// are compared.
    public func find(_ query: String, from byteOffset: Int, forward: Bool = true, caseSensitive: Bool = false,
                     isCancelled: () -> Bool = { false }) -> Hit? {
        let needle: [UInt8] = encoding == .utf8
            ? Array(query.utf8)
            : Array(query.data(using: encoding.stringEncoding, allowLossyConversion: true) ?? Data(query.utf8))
        guard !needle.isEmpty, needle.count <= byteCount else { return nil }
        let total = byteCount
        let start = min(max(byteOffset, contentStart), total)
        let hasLetters = needle.contains { Self.isASCIILetter($0) }
        let folding = !caseSensitive && hasLetters
        let anchor = folding ? rarestPosition(in: needle) : 0
        let chunk = 4 * 1024 * 1024

        /// The first (or last) match starting in [lower, upper), from one window read from disk.
        func search(_ lower: Int, _ upper: Int, last: Bool) -> Int? {
            guard upper > lower else { return nil }
            let window = bytes(in: lower..<min(upper + needle.count - 1, total))
            return window.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let candidates = min(upper - lower, raw.count)
                var from = 0
                var best: Int?
                while let hit = Self.firstMatch(in: base, count: raw.count, needle: needle, folding: folding,
                                                anchor: anchor, from: from, upper: candidates, isCancelled: isCancelled) {
                    if !last { return lower + hit }
                    best = lower + hit
                    from = hit + 1
                }
                return best
            }
        }
        func first(in lower: Int, _ upper: Int) -> Int? {
            var position = lower
            while position < upper {
                if isCancelled() { return nil }
                let end = min(upper, position + chunk)
                if let hit = search(position, end, last: false) { return hit }
                position = end
            }
            return nil
        }
        func last(in lower: Int, _ upper: Int) -> Int? {
            var end = upper
            while end > lower {
                if isCancelled() { return nil }
                let begin = max(lower, end - chunk)
                if let hit = search(begin, end, last: true) { return hit }
                end = begin
            }
            return nil
        }

        let found = forward
            ? first(in: start, total) ?? first(in: contentStart, start)
            : last(in: contentStart, start) ?? last(in: start, total)
        guard let offset = found else { return nil }
        return Hit(line: lineIndex(forByteOffset: offset), byteOffset: offset, byteLength: needle.count)
    }

    /// The first match starting in [lower, upper) of a buffer of `count` bytes (the whole
    /// match must lie inside the buffer).
    private static func firstMatch(in base: UnsafePointer<UInt8>, count: Int, needle: [UInt8], folding: Bool,
                                   anchor: Int, from lower: Int, upper: Int, isCancelled: () -> Bool) -> Int? {
        guard upper > lower else { return nil }
        if !folding {
            let length = min(upper + needle.count - 1, count) - lower
            guard length >= needle.count,
                  let hit = memmem(base + lower, length, needle, needle.count) else { return nil }
            let offset = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
            return offset < upper ? offset : nil
        }
        func matches(at i: Int) -> Bool {
            guard i + needle.count <= count else { return false }
            for k in 0..<needle.count where fold(base[i + k]) != fold(needle[k]) { return false }
            return true
        }
        // Look for the anchor byte in both cases; check the needle around each hit.
        let byte = needle[anchor]
        let variants: [UInt8] = isASCIILetter(byte) ? [fold(byte), fold(byte) - 32] : [byte]
        let scanEnd = min(upper + anchor, count)
        var next = variants.map { v -> Int? in memchrOffset(base, v, from: lower + anchor, to: scanEnd) }
        var checked = 0
        while true {
            guard let (which, position) = next.enumerated().compactMap({ e in e.element.map { (e.offset, $0) } })
                .min(by: { $0.1 < $1.1 }) else { return nil }
            let candidate = position - anchor
            if candidate >= lower, candidate < upper, matches(at: candidate) { return candidate }
            next[which] = memchrOffset(base, variants[which], from: position + 1, to: scanEnd)
            checked += 1
            if checked & 0xFFFF == 0, isCancelled() { return nil }
        }
    }

    // MARK: Search helpers

    private static func isASCIILetter(_ byte: UInt8) -> Bool { (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) }
    private static func fold(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte }

    /// The length in bytes of the longest line in `data` (LF, CRLF and CR end a line).
    public static func longestLineLength(in data: Data) -> Int {
        var scanner = LongestLineScanner()
        scanner.scan(data)
        return scanner.longest
    }

    /// The same for a file, read in chunks (nil if it can't be read).
    public static func longestLineLength(ofFileAt url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var scanner = LongestLineScanner()
        while let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty { scanner.scan(chunk) }
        return scanner.longest
    }

    private struct LongestLineScanner {
        var longest = 0
        var current = 0
        mutating func scan(_ data: Data) {
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var start = 0
                while start < raw.count {
                    // The next line break: LF, or CR (classic Mac files have no LF at all).
                    let lf = memchr(base + start, 0x0A, raw.count - start).map { UnsafeRawPointer(base).distance(to: UnsafeRawPointer($0)) }
                    let crLimit = lf ?? raw.count
                    let cr = memchr(base + start, 0x0D, crLimit - start).map { UnsafeRawPointer(base).distance(to: UnsafeRawPointer($0)) }
                    guard let end = cr ?? lf else {
                        current += raw.count - start
                        break
                    }
                    current += end - start
                    longest = max(longest, current)
                    current = 0
                    start = end + 1
                }
                longest = max(longest, current)
            }
        }
    }

    private static func memchrOffset(_ base: UnsafePointer<UInt8>, _ byte: UInt8, from: Int, to: Int) -> Int? {
        guard to > from, let hit = memchr(base + from, Int32(byte), to - from) else { return nil }
        return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
    }

    /// How often each byte occurs near the start of the file (to pick a rare anchor).
    private lazy var byteFrequency: [Int] = {
        var counts = [Int](repeating: 0, count: 256)
        // Read while `lock` is held (by rarestPosition): use `size`, not `byteCount`.
        for byte in bytes(in: 0..<min(size, 256 * 1024)) { counts[Int(Self.fold(byte))] += 1 }
        return counts
    }()

    /// The needle position whose byte (either case) is least common in the file.
    private func rarestPosition(in needle: [UInt8]) -> Int {
        let counts = lock.withLock { byteFrequency }
        var best = 0
        for k in needle.indices where counts[Int(Self.fold(needle[k]))] < counts[Int(Self.fold(needle[best]))] { best = k }
        return best
    }

    /// Part of a hit's line, from about `contextBefore` bytes before the match (at a
    /// character boundary), up to `maxLength` characters — to show a match far along a very
    /// long line. `match` is the hit's UTF-16 range in `text`.
    public func text(around hit: Hit, contextBefore: Int, maxLength: Int) -> (text: String, match: NSRange)? {
        guard let lineStart = lineStart(hit.line), hit.byteOffset >= lineStart else { return nil }
        var start = max(lineStart, hit.byteOffset - contextBefore)
        if encoding == .utf8 {   // not in the middle of a character
            while start < hit.byteOffset, let byte = byte(at: start), byte & 0xC0 == 0x80 { start += 1 }
        }
        let (budget, overflow) = maxLength.multipliedReportingOverflow(by: 4)
        let limit = overflow || budget >= byteCount - start ? byteCount : start + budget
        var end = firstLineFeed(from: start, before: limit) ?? limit
        if end > start, byte(at: end - 1) == 0x0D { end -= 1 }
        guard end >= hit.byteOffset else { return nil }
        let before = decode(bytes(in: start..<hit.byteOffset))
        let matched = decode(bytes(in: hit.byteOffset..<min(hit.byteOffset + hit.byteLength, end)))
        var text = decode(bytes(in: start..<end))
        if text.count > maxLength { text = String(text.prefix(maxLength)) }
        return (text, NSRange(location: (before as NSString).length, length: (matched as NSString).length))
    }

    /// The UTF-16 column of a byte offset inside its line (for highlighting a hit).
    public func characterRange(of hit: Hit) -> NSRange? {
        guard let line = byteRange(ofLine: hit.line), hit.byteOffset >= line.lowerBound else { return nil }
        let before = decode(bytes(in: line.lowerBound..<hit.byteOffset))
        let matched = decode(bytes(in: hit.byteOffset..<min(hit.byteOffset + hit.byteLength, byteCount)))
        return NSRange(location: (before as NSString).length, length: (matched as NSString).length)
    }
}

extension TextEncoding {
    /// UTF-16/32: a line break isn't a single 0x0A byte, so large-file mode can't index them.
    public var isMultiByteUnit: Bool {
        switch self {
        case .utf16LE, .utf16BE, .utf32LE, .utf32BE: true
        default: false
        }
    }
}
