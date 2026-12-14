import Foundation
import Testing
@testable import NimoCore

@Suite("TextCodec — reading and writing encodings")
struct TextCodecTests {

    // T-F01: detection matches the expected encoding for each kind of file.
    @Test("Detects encodings from byte-order marks", arguments: [
        TextEncoding.utf8, .utf16LE, .utf16BE, .utf32LE, .utf32BE,
    ])
    func bomDetection(encoding: TextEncoding) throws {
        let text = "Hello Grüße 👋\nline 2"
        let data = try TextCodec.encode(text, as: encoding, includeBOM: true)
        let decoded = try TextCodec.decode(data)
        #expect(decoded == DecodedText(text: text, encoding: encoding, hasBOM: true))
    }

    @Test("Plain UTF-8 without BOM")
    func utf8() throws {
        let decoded = try TextCodec.decode(Data("café ☕️ 日本".utf8))
        #expect(decoded.encoding == .utf8)
        #expect(!decoded.hasBOM)
        #expect(decoded.text == "café ☕️ 日本")
    }

    @Test("Pure ASCII is UTF-8")
    func ascii() throws {
        #expect(try TextCodec.decode(Data("just ascii\n".utf8)).encoding == .utf8)
    }

    @Test("Empty file is UTF-8")
    func empty() throws {
        #expect(try TextCodec.decode(Data()) == DecodedText(text: "", encoding: .utf8, hasBOM: false))
    }

    @Test("UTF-16 without BOM is recognised by its zero bytes", arguments: [TextEncoding.utf16LE, .utf16BE])
    func utf16NoBOM(encoding: TextEncoding) throws {
        let text = "function main() {\n  return 42;\n}\n"
        let data = try TextCodec.encode(text, as: encoding, includeBOM: false)
        let decoded = try TextCodec.decode(data)
        #expect(decoded.encoding == encoding)
        #expect(decoded.text == text)
    }

    @Test("Windows-1252 text (é as a single byte) is not mistaken for UTF-8")
    func windows1252() throws {
        let data = try #require("Café crème — 20 €".data(using: .windowsCP1252))
        let decoded = try TextCodec.decode(data)
        #expect(decoded.text == "Café crème — 20 €")
        #expect([.windows1252, .isoLatin1, .macRoman].contains(decoded.encoding))
    }

    @Test("Shift JIS Japanese text is detected")
    func shiftJIS() throws {
        let text = "日本語のテキストファイルです。こんにちは、世界。"
        let data = try #require(text.data(using: .shiftJIS))
        let decoded = try TextCodec.decode(data)
        #expect(decoded.text == text)
    }

    // T-F06: broken bytes in a UTF-8 file → replacement characters + a flag, never silent.
    @Test("Mostly-UTF-8 file with a broken byte is flagged")
    func invalidUTF8() throws {
        var data = Data("Grüße aus München — schön!\n".utf8)
        data.append(0xFF)
        data.append(contentsOf: Data(" more ünïcödé".utf8))
        let decoded = try TextCodec.decode(data)
        #expect(decoded.encoding == .utf8)
        #expect(decoded.hadInvalidBytes)
        #expect(decoded.text.contains("\u{FFFD}"))
    }

    // T-F10: binary files are refused.
    @Test("Binary data is rejected")
    func binary() {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0xFF, 0xD8]
        #expect(throws: TextCodecError.binaryData) { try TextCodec.decode(Data(png)) }
    }

    // T-F02: saving without edits gives byte-identical files (BOM kept).
    @Test("Byte-for-byte round trip", arguments: TextEncoding.allCases)
    func roundTrip(encoding: TextEncoding) throws {
        let text = "Line one\r\nLine two\n"
        for bom in [false, true] where bom == false || encoding.isUnicode {
            let original = try TextCodec.encode(text, as: encoding, includeBOM: bom)
            let decoded = try TextCodec.decode(original, as: encoding)
            #expect(decoded.hasBOM == bom)
            let saved = try TextCodec.encode(decoded.text, as: encoding, includeBOM: decoded.hasBOM)
            #expect(saved == original)
        }
    }

    // T-F04: "Reopen with encoding" reinterprets the same bytes.
    @Test("Reopen with a chosen encoding")
    func reopenWith() throws {
        let data = Data([0x63, 0x61, 0x66, 0xE9]) // "café" in Latin-1
        #expect(try TextCodec.decode(data, as: .isoLatin1).text == "café")
        #expect(throws: TextCodecError.undecodable(.utf8)) { try TextCodec.decode(data, as: .utf8) }
    }

    // T-F05: converting refuses characters the target can't store.
    @Test("Encoding refuses unrepresentable characters")
    func unencodable() {
        #expect(throws: TextCodecError.unencodable(.isoLatin1)) {
            try TextCodec.encode("emoji 👋", as: .isoLatin1, includeBOM: false)
        }
        #expect(!TextCodec.canEncode("日本", as: .windows1252))
        #expect(TextCodec.canEncode("日本", as: .shiftJIS))
    }

    @Test("A stray NUL in a tiny file isn't taken for UTF-16; real UTF-16 without BOM still is")
    func nulIsNotUTF16() throws {
        #expect(try TextCodec.decode(Data("a\0b\n".utf8)).encoding == .utf8)
        let english = "Hello, world — plain text\n"
        #expect(try TextCodec.decode(english.data(using: .utf16LittleEndian)!).encoding == .utf16LE)
        #expect(try TextCodec.decode(english.data(using: .utf16BigEndian)!).encoding == .utf16BE)
        let german = "Grüße aus München, schöne Straße\n"
        #expect(try TextCodec.decode(german.data(using: .utf16LittleEndian)!).text == german)
    }

    @Test("UTF-8 with a BOM and a broken byte still opens (flagged, BOM kept)")
    func bomWithBrokenByte() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("hello caf".utf8) + Data([0xE9]) + Data(" world\n".utf8)
        let decoded = try TextCodec.decode(data)
        #expect(decoded.encoding == .utf8)
        #expect(decoded.hasBOM)
        #expect(decoded.hadInvalidBytes, "Save won't overwrite it until the encoding is sorted out")
        #expect(decoded.text.hasPrefix("hello caf") && decoded.text.hasSuffix(" world\n"))
    }

}
