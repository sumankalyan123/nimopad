import Foundation

/// The result of reading a file's bytes as text.
public struct DecodedText: Sendable, Equatable {
    public var text: String
    public var encoding: TextEncoding
    /// The file started with a byte-order mark (kept when saving).
    public var hasBOM: Bool
    /// Some bytes were not valid in `encoding` and were replaced with U+FFFD.
    /// Saving such a document would change the file, so the app must warn first.
    public var hadInvalidBytes: Bool

    public init(text: String, encoding: TextEncoding, hasBOM: Bool, hadInvalidBytes: Bool = false) {
        self.text = text
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.hadInvalidBytes = hadInvalidBytes
    }
}

public enum TextCodecError: Error, Equatable, Sendable {
    /// The data looks like a binary file (image, archive, executable…), not text.
    case binaryData
    /// The data cannot be read in the requested encoding.
    case undecodable(TextEncoding)
    /// The text contains characters the target encoding cannot store.
    case unencodable(TextEncoding)
}

/// Turns file bytes into text and back. Pure logic, no UI: fully unit-tested.
public enum TextCodec {

    // MARK: Decoding

    /// `data` without a UTF-8 character cut off at its end (for samples taken from the start
    /// of a big file: a half character there isn't a sign that the file isn't UTF-8).
    public static func droppingIncompleteUTF8Tail(_ data: Data) -> Data {
        // Walk back over continuation bytes (10xxxxxx) to the lead byte of the last character.
        var index = data.endIndex
        var continuation = 0
        while index > data.startIndex, continuation < 3, data[index - 1] & 0xC0 == 0x80 {
            index -= 1; continuation += 1
        }
        guard index > data.startIndex else { return data }
        let lead = data[index - 1]
        let needed = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0
        return needed > continuation && lead >= 0xC0 ? Data(data[data.startIndex..<(index - 1)]) : data
    }

    /// Detects the encoding of `data` and decodes it.
    ///
    /// Order: byte-order mark → UTF-16 without BOM → strict UTF-8 → mostly-UTF-8 with a few
    /// bad bytes (decoded with replacement characters) → binary check → legacy encodings.
    public static func decode(_ data: Data) throws -> DecodedText {
        if data.isEmpty { return DecodedText(text: "", encoding: .utf8, hasBOM: false) }

        if let bomEncoding = encodingFromBOM(data) {
            let body = data.dropFirst(bomEncoding.byteOrderMark.count)
            if let text = String(data: Data(body), encoding: bomEncoding.stringEncoding) {
                return DecodedText(text: text, encoding: bomEncoding, hasBOM: true)
            }
            // UTF-8 with a BOM and a few broken bytes: open it like UTF-8 without a BOM does
            // (broken bytes shown as �, and Save refuses to overwrite until it's sorted out).
            guard bomEncoding == .utf8 else { throw TextCodecError.undecodable(bomEncoding) }
            return DecodedText(text: String(decoding: body, as: UTF8.self), encoding: .utf8, hasBOM: true,
                               hadInvalidBytes: true)
        }

        if let utf16 = guessUTF16WithoutBOM(data),
           let text = String(data: data, encoding: utf16.stringEncoding) {
            return DecodedText(text: text, encoding: utf16, hasBOM: false)
        }

        if let text = String(data: data, encoding: .utf8) {
            return DecodedText(text: text, encoding: .utf8, hasBOM: false)
        }

        if looksBinary(data) { throw TextCodecError.binaryData }

        let scan = scanUTF8(data)
        if scan.validMultibyte > 0 && scan.invalid * 4 <= scan.validMultibyte {
            // Clearly UTF-8 with a few broken bytes: keep UTF-8, flag it.
            return DecodedText(text: String(decoding: data, as: UTF8.self),
                               encoding: .utf8, hasBOM: false, hadInvalidBytes: true)
        }

        if let legacy = detectLegacy(data) { return legacy }

        // ISO Latin 1 maps every byte to a character, so this never fails.
        let text = String(data: data, encoding: .isoLatin1) ?? ""
        return DecodedText(text: text, encoding: .isoLatin1, hasBOM: false)
    }

    /// Decodes `data` with an encoding the user chose ("Reopen with Encoding").
    /// A matching byte-order mark is skipped.
    public static func decode(_ data: Data, as encoding: TextEncoding) throws -> DecodedText {
        var body = data
        var hasBOM = false
        let bom = encoding.byteOrderMark
        if !bom.isEmpty, data.starts(with: bom) {
            body = data.dropFirst(bom.count)
            hasBOM = true
        }
        guard let text = String(data: Data(body), encoding: encoding.stringEncoding) else {
            throw TextCodecError.undecodable(encoding)
        }
        return DecodedText(text: text, encoding: encoding, hasBOM: hasBOM)
    }

    // MARK: Encoding

    /// Turns text into bytes. Throws instead of silently dropping characters.
    public static func encode(_ text: String, as encoding: TextEncoding, includeBOM: Bool) throws -> Data {
        guard let body = text.data(using: encoding.stringEncoding, allowLossyConversion: false) else {
            throw TextCodecError.unencodable(encoding)
        }
        guard includeBOM, !encoding.byteOrderMark.isEmpty else { return body }
        return Data(encoding.byteOrderMark) + body
    }

    /// Whether every character of `text` can be stored in `encoding`.
    public static func canEncode(_ text: String, as encoding: TextEncoding) -> Bool {
        text.data(using: encoding.stringEncoding, allowLossyConversion: false) != nil
    }

    // MARK: Detection helpers

    public static func encodingFromBOM(_ data: Data) -> TextEncoding? {
        // UTF-32 LE must be checked before UTF-16 LE (same first two bytes).
        for encoding in [TextEncoding.utf32LE, .utf32BE, .utf8, .utf16LE, .utf16BE]
        where data.starts(with: encoding.byteOrderMark) {
            return encoding
        }
        return nil
    }

    /// ASCII-heavy UTF-16 has a zero in every other byte.
    static func guessUTF16WithoutBOM(_ data: Data) -> TextEncoding? {
        let sample = data.prefix(4096)
        guard sample.count >= 4, sample.count.isMultiple(of: 2) || data.count > 4096 else { return nil }
        // Text in UTF-16 is mostly units with one zero byte and one non-zero byte (Latin
        // letters, digits, spaces): low byte first in little-endian, high byte first in big.
        // Most units must look like that — a stray NUL in a tiny file ("a\0b\n") isn't UTF-16.
        let bytes = Array(sample)
        var littleEndian = 0, bigEndian = 0
        var unit = 0
        while unit + 1 < bytes.count {
            let first = bytes[unit], second = bytes[unit + 1]
            if first != 0 && second == 0 { littleEndian += 1 }
            if first == 0 && second != 0 { bigEndian += 1 }
            unit += 2
        }
        let units = bytes.count / 2
        if littleEndian * 10 >= units * 6 && bigEndian * 20 <= units { return .utf16LE }
        if bigEndian * 10 >= units * 6 && littleEndian * 20 <= units { return .utf16BE }
        return nil
    }

    /// Text files almost never contain NUL bytes; binary files nearly always do.
    static func looksBinary(_ data: Data) -> Bool {
        data.prefix(8192).contains(0)
    }

    /// Counts valid multi-byte UTF-8 sequences and invalid bytes.
    static func scanUTF8(_ data: Data) -> (validMultibyte: Int, invalid: Int) {
        var valid = 0, invalid = 0
        var index = data.startIndex
        while index < data.endIndex {
            let byte = data[index]
            let length: Int
            switch byte {
            case 0x00...0x7F: index += 1; continue
            case 0xC2...0xDF: length = 2
            case 0xE0...0xEF: length = 3
            case 0xF0...0xF4: length = 4
            default: invalid += 1; index += 1; continue
            }
            let end = index + length
            if end <= data.endIndex, data[(index + 1)..<end].allSatisfy({ $0 & 0xC0 == 0x80 }) {
                valid += 1
                index = end
            } else {
                invalid += 1
                index += 1
            }
        }
        return (valid, invalid)
    }

    /// Asks Foundation's detector to choose among common legacy encodings.
    static func detectLegacy(_ data: Data) -> DecodedText? {
        let candidates: [TextEncoding] = [.shiftJIS, .eucJP, .gb18030, .big5, .eucKR, .windows1251, .windows1252, .macRoman]
        var converted: NSString?
        var lossy: ObjCBool = false
        let raw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { $0.stringEncoding.rawValue },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        guard raw != 0, let text = converted as String?,
              let encoding = candidates.first(where: { $0.stringEncoding.rawValue == raw }) else { return nil }
        return DecodedText(text: text, encoding: encoding, hasBOM: false)
    }
}
