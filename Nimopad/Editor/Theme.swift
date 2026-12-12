import AppKit
import NimoCore

/// Editor colours. Nimopad ships two themes from the design: **Paper** (light) and
/// **Ink** (dark). "Automatic" follows the Mac's Light/Dark setting.
struct Theme {
    let id: String
    let name: String
    let isDark: Bool
    let background: NSColor
    let text: NSColor
    let gutterBackground: NSColor
    let gutterText: NSColor
    let gutterCurrentText: NSColor
    let separator: NSColor
    let currentLine: NSColor
    let selection: NSColor
    let caret: NSColor
    let invisibles: NSColor
    let tabBarBackground: NSColor
    let activeTabBackground: NSColor
    let accent: NSColor
    let tokens: [TokenKind: NSColor]

    func color(for kind: TokenKind) -> NSColor { tokens[kind] ?? text }

    static let paper = Theme(
        id: "paper", name: "Paper", isDark: false,
        background: NSColor(srgbHex: 0xFFFFFF), text: NSColor(srgbHex: 0x16181D),
        gutterBackground: NSColor(srgbHex: 0xFFFFFF), gutterText: NSColor(srgbHex: 0xA3A9B4),
        gutterCurrentText: NSColor(srgbHex: 0x16181D), separator: NSColor(srgbHex: 0xE3E6EB),
        currentLine: NSColor(srgbHex: 0xF1F7F5), selection: NSColor(srgbHex: 0xCDEFE6),
        caret: NSColor(srgbHex: 0x0B7D69), invisibles: NSColor(srgbHex: 0xC3C8D0),
        tabBarBackground: NSColor(srgbHex: 0xF6F7F9), activeTabBackground: NSColor(srgbHex: 0xFFFFFF),
        accent: NSColor(srgbHex: 0x0B7D69),
        tokens: [
            .comment: NSColor(srgbHex: 0x8A919D), .string: NSColor(srgbHex: 0x0B7D69), .number: NSColor(srgbHex: 0xB5491F),
            .keyword: NSColor(srgbHex: 0x6B3FD4), .type: NSColor(srgbHex: 0x1A6FB0), .constant: NSColor(srgbHex: 0xB5491F),
            .function: NSColor(srgbHex: 0x2952A3), .property: NSColor(srgbHex: 0x9C2F7A), .attribute: NSColor(srgbHex: 0x8A5A00),
            .variable: NSColor(srgbHex: 0x9C2F7A), .tag: NSColor(srgbHex: 0x1A6FB0), .heading: NSColor(srgbHex: 0x6B3FD4),
            .emphasis: NSColor(srgbHex: 0x5B6270), .strong: NSColor(srgbHex: 0x16181D), .link: NSColor(srgbHex: 0x0B7D69),
            .code: NSColor(srgbHex: 0xB5491F), .punctuation: NSColor(srgbHex: 0x5B6270), .meta: NSColor(srgbHex: 0x8A919D),
            .error: NSColor(srgbHex: 0xC62828), .warning: NSColor(srgbHex: 0xB26A00), .info: NSColor(srgbHex: 0x1A6FB0),
            .debug: NSColor(srgbHex: 0x8A919D), .added: NSColor(srgbHex: 0x2E7D32), .removed: NSColor(srgbHex: 0xC62828),
        ])

    static let ink = Theme(
        id: "ink", name: "Ink", isDark: true,
        background: NSColor(srgbHex: 0x16181D), text: NSColor(srgbHex: 0xD7DBE2),
        gutterBackground: NSColor(srgbHex: 0x16181D), gutterText: NSColor(srgbHex: 0x5B6270),
        gutterCurrentText: NSColor(srgbHex: 0xD7DBE2), separator: NSColor(srgbHex: 0x2A2E36),
        currentLine: NSColor(srgbHex: 0x1F242B), selection: NSColor(srgbHex: 0x24524A),
        caret: NSColor(srgbHex: 0x2DD4B0), invisibles: NSColor(srgbHex: 0x3D434D),
        tabBarBackground: NSColor(srgbHex: 0x1D2026), activeTabBackground: NSColor(srgbHex: 0x16181D),
        accent: NSColor(srgbHex: 0x2DD4B0),
        tokens: [
            .comment: NSColor(srgbHex: 0x6E7681), .string: NSColor(srgbHex: 0x2DD4B0), .number: NSColor(srgbHex: 0xF2A65A),
            .keyword: NSColor(srgbHex: 0xB79CFF), .type: NSColor(srgbHex: 0x7DBBFF), .constant: NSColor(srgbHex: 0xF2A65A),
            .function: NSColor(srgbHex: 0x8AB4FF), .property: NSColor(srgbHex: 0xF28FC5), .attribute: NSColor(srgbHex: 0xE5C07B),
            .variable: NSColor(srgbHex: 0xF28FC5), .tag: NSColor(srgbHex: 0x7DBBFF), .heading: NSColor(srgbHex: 0xB79CFF),
            .emphasis: NSColor(srgbHex: 0xB4BAC4), .strong: NSColor(srgbHex: 0xF1F3F6), .link: NSColor(srgbHex: 0x2DD4B0),
            .code: NSColor(srgbHex: 0xF2A65A), .punctuation: NSColor(srgbHex: 0x9AA1AD), .meta: NSColor(srgbHex: 0x6E7681),
            .error: NSColor(srgbHex: 0xFF7A85), .warning: NSColor(srgbHex: 0xF5B75C), .info: NSColor(srgbHex: 0x7DBBFF),
            .debug: NSColor(srgbHex: 0x6E7681), .added: NSColor(srgbHex: 0x7EE787), .removed: NSColor(srgbHex: 0xFF7A85),
        ])

    /// The theme to use for a view with the given appearance.
    @MainActor
    static func current(for appearance: NSAppearance) -> Theme {
        switch EditorSettings.themeChoice {
        case .paper: .paper
        case .ink: .ink
        case .automatic: appearance.isDark ? .ink : .paper
        }
    }
}

enum ThemeChoice: String, CaseIterable, Identifiable {
    case automatic, paper, ink
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: "Automatic (follow macOS)"
        case .paper: "Paper (light)"
        case .ink: "Ink (dark)"
        }
    }
    /// Window appearance that matches the choice (nil = follow the system).
    var appearance: NSAppearance? {
        switch self {
        case .automatic: nil
        case .paper: NSAppearance(named: .aqua)
        case .ink: NSAppearance(named: .darkAqua)
        }
    }
}
