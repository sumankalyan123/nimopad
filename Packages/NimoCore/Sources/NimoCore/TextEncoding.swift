import Foundation

/// The text encodings Nimopad can read and write.
public enum TextEncoding: String, Sendable, Codable, CaseIterable, Identifiable {
    case utf8
    case utf16LE
    case utf16BE
    case utf32LE
    case utf32BE
    case windows1252
    case isoLatin1
    case macRoman
    case shiftJIS
    case eucJP
    case gb18030
    case big5
    case eucKR
    case windows1251

    public var id: String { rawValue }

    /// Name shown in menus and the status bar.
    public var label: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .utf32LE: "UTF-32 LE"
        case .utf32BE: "UTF-32 BE"
        case .windows1252: "Western (Windows 1252)"
        case .isoLatin1: "Western (ISO Latin 1)"
        case .macRoman: "Western (Mac OS Roman)"
        case .shiftJIS: "Japanese (Shift JIS)"
        case .eucJP: "Japanese (EUC)"
        case .gb18030: "Chinese Simplified (GB 18030)"
        case .big5: "Chinese Traditional (Big 5)"
        case .eucKR: "Korean (EUC)"
        case .windows1251: "Cyrillic (Windows 1251)"
        }
    }

    /// Foundation's encoding value.
    public var stringEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .utf16LE: .utf16LittleEndian
        case .utf16BE: .utf16BigEndian
        case .utf32LE: .utf32LittleEndian
        case .utf32BE: .utf32BigEndian
        case .windows1252: .windowsCP1252
        case .isoLatin1: .isoLatin1
        case .macRoman: .macOSRoman
        case .shiftJIS: .shiftJIS
        case .eucJP: .japaneseEUC
        case .gb18030: Self.cf(.GB_18030_2000)
        case .big5: Self.cf(.big5)
        case .eucKR: Self.cf(.EUC_KR)
        case .windows1251: .windowsCP1251
        }
    }

    /// The byte-order mark written at the start of a file, if this encoding has one.
    public var byteOrderMark: [UInt8] {
        switch self {
        case .utf8: [0xEF, 0xBB, 0xBF]
        case .utf16LE: [0xFF, 0xFE]
        case .utf16BE: [0xFE, 0xFF]
        case .utf32LE: [0xFF, 0xFE, 0x00, 0x00]
        case .utf32BE: [0x00, 0x00, 0xFE, 0xFF]
        default: []
        }
    }

    public var isUnicode: Bool { !byteOrderMark.isEmpty }

    private static func cf(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }
}
