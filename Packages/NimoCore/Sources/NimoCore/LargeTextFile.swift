import Foundation

public enum LargeFileError: Error, Equatable, Sendable {
    case binary
    /// Large-file mode reads byte-based encodings (UTF-8, Latin…); not UTF-16/32.
    case unsupportedEncoding(TextEncoding)
}

/// A huge text file shown without loading it: the file is memory-mapped (macOS pages in
/// only what is read), a background pass records where lines start, and only the lines on
/// screen are decoded. Read-only.
///
/// The line index is sparse — the start of every 64th line — so a 10-million-line file
/// needs ~1.2 MB of index instead of 80 MB.
public final class LargeTextFile: @unchecked Sendable {   // the index is guarded by `lock`
    public let url: URL
    public let data: Data
    public let encoding: TextEncoding
    /// Bytes of byte-order mark at the start (skipped).
    public let contentStart: Int
    public var byteCount: Int { data.count }

    static let stride = 64
    private let lock = NSLock()
    private var sparse: [Int] = []           // sparse[k] = byte offset of line k * stride
    private var countedLines = 0             // lines whose start is known
    private var indexedUpTo = 0              // bytes scanned so far
    private var finished = false

    public init(url: URL) throws {
        self.url = url
        let mapped = try Data(contentsOf: url, options: .alwaysMapped)
        let sample = mapped.prefix(256 * 1024)
        if sample.starts(with: [0xEF, 0xBB, 0xBF]) {
            encoding = .utf8; contentStart = 3
        } else {
            let decoded: DecodedText
            do { decoded = try TextCodec.decode(Data(sample)) } catch { throw LargeFileError.binary }
            guard !decoded.encoding.isMultiByteUnit else { throw LargeFileError.unsupportedEncoding(decoded.encoding) }
            encoding = decoded.encoding; contentStart = 0
        }
        data = mapped
        sparse = [contentStart]
        countedLines = data.count > contentStart ? 1 : 0
        indexedUpTo = contentStart
    }

    /// For tests and small inputs: index everything now.
    public convenience init(url: URL, indexNow: Bool) throws {
        try self.init(url: url)
        if indexNow { buildIndex() }
    }

    // MARK: Index

    public var isIndexed: Bool { lock.withLock { finished } }
    /// Lines known so far (all of them once `isIndexed`).
    public var lineCount: Int { lock.withLock { countedLines } }
    public var indexProgress: Double {
        lock.withLock { data.count == 0 ? 1 : Double(indexedUpTo) / Double(data.count) }
    }

    /// Scans the file for line breaks (call on a background thread). Progress is visible
    /// through `lineCount` / `indexProgress` while it runs.
    public func buildIndex(isCancelled: () -> Bool = { false }) {
        let total = data.count
        var offset = lock.withLock { indexedUpTo }
        var lines = lock.withLock { countedLines }
        let chunk = 8 * 1024 * 1024
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            while offset < total {
                if isCancelled() { return }
                let end = min(total, offset + chunk)
                var newStarts: [Int] = []
                var cursor = offset
                while cursor < end, let hit = memchr(base + cursor, 0x0A, end - cursor) {
                    let next = base.distance(to: hit) + 1
                    if next < total {
                        if lines % Self.stride == 0 { newStarts.append(next) }   // line `lines` starts at `next`
                        lines += 1
                    }
                    cursor = next
                }
                // Lines are counted on their start: line index `lines-1` started at the last break.
                offset = end
                let progressLines = lines
                lock.withLock {
                    sparse.append(contentsOf: newStarts)
                    countedLines = progressLines
                    indexedUpTo = offset
                }
            }
        }
        lock.withLock { finished = true }
    }

    // MARK: Reading lines

    /// The byte range of line `index` (without its line break), or nil past the end.
    public func byteRange(ofLine index: Int) -> Range<Int>? {
        let (start, known) = lock.withLock { () -> (Int?, Int) in
            let block = index / Self.stride
            return (block < sparse.count ? sparse[block] : nil, countedLines)
        }
        guard index >= 0, index < known, var position = start else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Range<Int>? in
            guard let base = raw.baseAddress else { return nil }
            let total = raw.count
            for _ in 0..<(index % Self.stride) {
                guard let hit = memchr(base + position, 0x0A, total - position) else { return nil }
                position = base.distance(to: hit) + 1
            }
            var end = total
            if position < total, let hit = memchr(base + position, 0x0A, total - position) { end = base.distance(to: hit) }
            if end > position, raw[end - 1] == 0x0D { end -= 1 }
            return position..<end
        }
    }

    /// Line `index` as text (very long lines cut at `maxLength` characters).
    public func line(_ index: Int, maxLength: Int = 20_000) -> String {
        guard let range = byteRange(ofLine: index) else { return "" }
        let cut = range.lowerBound..<min(range.upperBound, range.lowerBound + maxLength * 4)
        let text = decode(data[cut])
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
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            while position < offset, let hit = memchr(base + position, 0x0A, offset - position) {
                position = base.distance(to: hit) + 1
                if position <= offset { line += 1 }
            }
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
    /// Fast even in debug builds: candidates come from `memchr`/`memmem` (SIMD in libc) on
    /// the needle's rarest byte, and only those spots are compared.
    public func find(_ query: String, from byteOffset: Int, forward: Bool = true, caseSensitive: Bool = false,
                     isCancelled: () -> Bool = { false }) -> Hit? {
        let needle: [UInt8] = encoding == .utf8
            ? Array(query.utf8)
            : Array(query.data(using: encoding.stringEncoding, allowLossyConversion: true) ?? Data(query.utf8))
        guard !needle.isEmpty, needle.count <= data.count else { return nil }
        let total = data.count
        let start = min(max(byteOffset, contentStart), total)
        let hasLetters = needle.contains { Self.isASCIILetter($0) }
        let folding = !caseSensitive && hasLetters
        let anchor = folding ? rarestPosition(in: needle) : 0

        let found: Int? = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }

            func matches(at i: Int) -> Bool {
                guard i >= contentStart, i + needle.count <= total else { return false }
                if !folding { return memcmp(base + i, needle, needle.count) == 0 }
                for k in 0..<needle.count where Self.fold(base[i + k]) != Self.fold(needle[k]) { return false }
                return true
            }

            /// First match starting in [lower, upper).
            func first(in lower: Int, _ upper: Int) -> Int? {
                guard upper > lower else { return nil }
                if !folding {
                    let length = min(upper + needle.count - 1, total) - lower
                    guard length >= needle.count,
                          let hit = memmem(base + lower, length, needle, needle.count) else { return nil }
                    let offset = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
                    return offset < upper ? offset : nil
                }
                // Look for the anchor byte in both cases; check the needle around each hit.
                let byte = needle[anchor]
                let variants: [UInt8] = Self.isASCIILetter(byte) ? [Self.fold(byte), Self.fold(byte) - 32] : [byte]
                // Never past the end of the file: `upper` can be `total` (reading beyond the mapping crashed).
                let scanEnd = min(upper + anchor, total)
                var next = variants.map { v -> Int? in Self.memchrOffset(base, v, from: lower + anchor, to: scanEnd) }
                var checked = 0
                while true {
                    guard let (which, position) = next.enumerated().compactMap({ e in e.element.map { (e.offset, $0) } }).min(by: { $0.1 < $1.1 }) else { return nil }
                    let candidate = position - anchor
                    if candidate >= lower, candidate < upper, matches(at: candidate) { return candidate }
                    next[which] = Self.memchrOffset(base, variants[which], from: position + 1, to: scanEnd)
                    checked += 1
                    if checked & 0xFFFF == 0, isCancelled() { return nil }
                }
            }

            /// Last match starting in [lower, upper): scan chunks from the end.
            func last(in lower: Int, _ upper: Int) -> Int? {
                let chunk = 4 * 1024 * 1024
                var end = upper
                while end > lower {
                    if isCancelled() { return nil }
                    let begin = max(lower, end - chunk)
                    var position = begin
                    var best: Int?
                    while let hit = first(in: position, end) {
                        best = hit
                        position = hit + 1
                    }
                    if let best { return best }
                    end = begin
                }
                return nil
            }

            if forward {
                return first(in: start, total) ?? first(in: contentStart, start)
            } else {
                return last(in: contentStart, start) ?? last(in: start, total)
            }
        }
        guard let offset = found else { return nil }
        return Hit(line: lineIndex(forByteOffset: offset), byteOffset: offset, byteLength: needle.count)
    }

    // MARK: Search helpers

    private static func isASCIILetter(_ byte: UInt8) -> Bool { (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) }
    private static func fold(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte }

    /// The length in bytes of the longest line in `data` (a quick memchr scan).
    public static func longestLineLength(in data: Data) -> Int {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            var longest = 0, start = 0
            let total = raw.count
            while start < total {
                let end = memchr(base + start, 0x0A, total - start).map { UnsafeRawPointer(base).distance(to: UnsafeRawPointer($0)) } ?? total
                longest = max(longest, end - start)
                start = end + 1
            }
            return longest
        }
    }

    private static func memchrOffset(_ base: UnsafePointer<UInt8>, _ byte: UInt8, from: Int, to: Int) -> Int? {
        guard to > from, let hit = memchr(base + from, Int32(byte), to - from) else { return nil }
        return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
    }

    /// How often each byte occurs near the start of the file (to pick a rare anchor).
    private lazy var byteFrequency: [Int] = {
        var counts = [Int](repeating: 0, count: 256)
        for byte in data.prefix(256 * 1024) { counts[Int(Self.fold(byte))] += 1 }
        return counts
    }()

    /// The needle position whose byte (either case) is least common in the file.
    private func rarestPosition(in needle: [UInt8]) -> Int {
        let counts = lock.withLock { byteFrequency }
        var best = 0
        for k in needle.indices where counts[Int(Self.fold(needle[k]))] < counts[Int(Self.fold(needle[best]))] { best = k }
        return best
    }

    /// The UTF-16 column of a byte offset inside its line (for highlighting a hit).
    public func characterRange(of hit: Hit) -> NSRange? {
        guard let line = byteRange(ofLine: hit.line), hit.byteOffset >= line.lowerBound else { return nil }
        let before = decode(data[line.lowerBound..<hit.byteOffset])
        let matched = decode(data[hit.byteOffset..<min(hit.byteOffset + hit.byteLength, data.count)])
        return NSRange(location: (before as NSString).length, length: (matched as NSString).length)
    }
}

extension TextEncoding {
    /// UTF-16/32: a line break isn't a single 0x0A byte, so large-file mode can't index them.
    var isMultiByteUnit: Bool {
        switch self {
        case .utf16LE, .utf16BE, .utf32LE, .utf32BE: true
        default: false
        }
    }
}
