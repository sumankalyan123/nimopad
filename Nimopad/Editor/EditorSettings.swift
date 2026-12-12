import AppKit
import NimoCore

/// App-wide editor preferences, stored in UserDefaults. Changing one posts `didChange`
/// so every open editor updates immediately. (Part D adds a Settings window for these.)
@MainActor
enum EditorSettings {
    static let didChange = Notification.Name("NimoEditorSettingsDidChange")

    private enum Key {
        static let wrapLines = "wrapLines"
        static let showInvisibles = "showInvisibles"
        static let showLineNumbers = "showLineNumbers"
        static let highlightCurrentLine = "highlightCurrentLine"
        static let autoCloseBrackets = "autoCloseBrackets"
        static let fontSize = "fontSize"
        static let lineHeight = "lineHeight"
        static let indentUsesTabs = "indentUsesTabs"
        static let indentWidth = "indentWidth"
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.wrapLines: true,
            Key.showInvisibles: false,
            Key.showLineNumbers: true,
            Key.highlightCurrentLine: true,
            Key.autoCloseBrackets: true,
            Key.fontSize: 14.0,
            Key.lineHeight: 1.35,
            Key.indentUsesTabs: false,
            Key.indentWidth: 4,
        ])
    }

    static var wrapLines: Bool {
        get { UserDefaults.standard.bool(forKey: Key.wrapLines) }
        set { set(newValue, Key.wrapLines) }
    }
    static var showInvisibles: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showInvisibles) }
        set { set(newValue, Key.showInvisibles) }
    }
    static var showLineNumbers: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showLineNumbers) }
        set { set(newValue, Key.showLineNumbers) }
    }
    static var highlightCurrentLine: Bool {
        get { UserDefaults.standard.bool(forKey: Key.highlightCurrentLine) }
        set { set(newValue, Key.highlightCurrentLine) }
    }
    static var autoCloseBrackets: Bool {
        get { UserDefaults.standard.bool(forKey: Key.autoCloseBrackets) }
        set { set(newValue, Key.autoCloseBrackets) }
    }
    static var fontSize: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: Key.fontSize)).clamped(to: 8...48) }
        set { set(Double(newValue.clamped(to: 8...48)), Key.fontSize) }
    }
    static var lineHeight: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: Key.lineHeight)).clamped(to: 1...2.5) }
        set { set(Double(newValue), Key.lineHeight) }
    }
    static var defaultIndentation: Indentation {
        get {
            Indentation(usesTabs: UserDefaults.standard.bool(forKey: Key.indentUsesTabs),
                        width: UserDefaults.standard.integer(forKey: Key.indentWidth))
        }
        set {
            UserDefaults.standard.set(newValue.usesTabs, forKey: Key.indentUsesTabs)
            set(newValue.width, Key.indentWidth)
        }
    }

    static var editorFont: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Editor colours. They follow Light/Dark mode automatically. (Part D turns these into
/// the full Paper and Ink themes from the design.)
enum EditorColors {
    static let currentLine = NSColor(name: "nimoCurrentLine") { appearance in
        appearance.isDark ? NSColor(srgbHex: 0x1F242B) : NSColor(srgbHex: 0xEEF5F3)
    }
    static let gutterBackground = NSColor.textBackgroundColor
    static let gutterText = NSColor.tertiaryLabelColor
    static let gutterCurrentText = NSColor.secondaryLabelColor
    static let gutterSeparator = NSColor.separatorColor
    static let invisibles = NSColor.tertiaryLabelColor
    static let caret = NSColor(name: "nimoCaret") { appearance in
        appearance.isDark ? NSColor(srgbHex: 0x2DD4B0) : NSColor(srgbHex: 0x0B7D69)
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSColor {
    convenience init(srgbHex hex: Int) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
