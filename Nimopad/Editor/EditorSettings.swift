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
        static let theme = "theme"
        static let fontName = "fontName"
        static let largeFileMB = "largeFileThresholdMB"
        static let opensLogsInViewer = "opensLogsInViewer"
        static let sidebarShowsOpenTabs = "sidebarShowsOpenTabs"
        static let sidebarFollowsActiveFile = "sidebarFollowsActiveFile"
        static let sidebarClick = "sidebarClick"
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
            Key.theme: ThemeChoice.automatic.rawValue,
            Key.fontName: "",
            Key.largeFileMB: 50,
            Key.sidebarShowsOpenTabs: true,
            Key.sidebarFollowsActiveFile: true,
            Key.sidebarClick: SidebarClick.preview.rawValue,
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

    /// Files at least this big open in read-only large-file mode (Settings: 10–500 MB).
    static var largeFileThresholdMB: Int {
        get { max(1, UserDefaults.standard.integer(forKey: Key.largeFileMB)) }
        set { set(max(1, newValue), Key.largeFileMB) }
    }
    /// .log files open in the log viewer (follow, filter, colours), whatever their size.
    static var opensLogsInViewer: Bool {
        get { opensLogsInViewerOverride ?? (UserDefaults.standard.object(forKey: Key.opensLogsInViewer) as? Bool ?? true) }
        set { set(newValue, Key.opensLogsInViewer) }
    }
    /// Tests choose without touching your settings.
    static var opensLogsInViewerOverride: Bool?
    /// Tests use a tiny limit without touching your settings.
    static var largeFileThresholdOverride: Int?
    static var largeFileThreshold: Int { largeFileThresholdOverride ?? largeFileThresholdMB * 1024 * 1024 }

    /// The sidebar lists the open tabs above the folders (Settings ▸ Sidebar).
    static var sidebarShowsOpenTabs: Bool {
        get { UserDefaults.standard.bool(forKey: Key.sidebarShowsOpenTabs) }
        set { set(newValue, Key.sidebarShowsOpenTabs) }
    }
    /// Switching tabs expands the folder tree to the file and highlights it.
    /// What clicking a file in the sidebar does.
    enum SidebarClick: String, CaseIterable {
        /// A single click shows it in a preview tab (italic) that the next single click
        /// replaces; a double-click keeps it (VS Code, Sublime Text). The default.
        case preview
        /// A single click opens it in a tab of its own.
        case openTab
        /// A single click only selects it; a double-click opens it in a tab of its own
        /// (Notepad++'s Folder as Workspace).
        case doubleClick
    }

    static var sidebarClick: SidebarClick {
        get { SidebarClick(rawValue: UserDefaults.standard.string(forKey: Key.sidebarClick) ?? "") ?? .preview }
        set {
            set(newValue.rawValue, Key.sidebarClick)
            // No more preview tabs: the one open now stays, like any other tab.
            if newValue != .preview {
                for workspace in WorkspaceWindowController.all {
                    if let preview = workspace.tabs.first(where: { workspace.isPreview($0) }) { workspace.makePermanent(preview) }
                }
            }
        }
    }

    /// Single clicks open preview tabs.
    static var previewTabs: Bool { sidebarClick == .preview }

    static var sidebarFollowsActiveFile: Bool {
        get { UserDefaults.standard.bool(forKey: Key.sidebarFollowsActiveFile) }
        set { set(newValue, Key.sidebarFollowsActiveFile) }
    }

    static var themeChoice: ThemeChoice {
        get { ThemeChoice(rawValue: UserDefaults.standard.string(forKey: Key.theme) ?? "") ?? .automatic }
        set {
            NSApp.appearance = newValue.appearance
            set(newValue.rawValue, Key.theme)
        }
    }
    /// Editor font family; empty = the system monospaced font (SF Mono).
    static var fontName: String {
        get { UserDefaults.standard.string(forKey: Key.fontName) ?? "" }
        set { set(newValue, Key.fontName) }
    }

    static var editorFont: NSFont {
        if !fontName.isEmpty, let font = NSFont(name: fontName, size: fontSize) { return font }
        return .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    /// Monospaced font families installed on this Mac (for the Settings font picker).
    static var monospacedFontFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard let font = NSFont(name: family, size: 12) else { return false }
            return font.isFixedPitch || family.localizedCaseInsensitiveContains("mono") || family == "Menlo" || family == "Courier New"
        }.sorted()
    }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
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
