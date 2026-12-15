import AppKit
import NimoCore
import SwiftUI

/// Nimopad ▸ Settings… (⌘,). Changes apply instantly to every open tab.
/// Tip: open this file in Xcode and use the canvas (⌥⌘↩) to see it live.
struct SettingsView: View {
    @State private var theme = EditorSettings.themeChoice
    @State private var keepsHistory = HistoryManager.isOn
    @State private var quickCapture = QuickCapture.isOn
    @State private var opensLogsInViewer = EditorSettings.opensLogsInViewer
    @State private var confirmClearHistory = false
    @State private var fontName = EditorSettings.fontName
    @State private var fontSize = Double(EditorSettings.fontSize)
    @State private var lineHeight = Double(EditorSettings.lineHeight)
    @State private var wrapLines = EditorSettings.wrapLines
    @State private var showLineNumbers = EditorSettings.showLineNumbers
    @State private var showInvisibles = EditorSettings.showInvisibles
    @State private var highlightCurrentLine = EditorSettings.highlightCurrentLine
    @State private var autoCloseBrackets = EditorSettings.autoCloseBrackets
    @State private var indentUsesTabs = EditorSettings.defaultIndentation.usesTabs
    @State private var indentWidth = EditorSettings.defaultIndentation.width
    @State private var largeFileMB = EditorSettings.largeFileThresholdMB
    @State private var sidebarShowsOpenTabs = EditorSettings.sidebarShowsOpenTabs
    @State private var sidebarFollowsActiveFile = EditorSettings.sidebarFollowsActiveFile
    @State private var sidebarClick = EditorSettings.sidebarClick
    private let fonts = EditorSettings.monospacedFontFamilies

    /// The note under "Clicking a file in the sidebar".
    private static func sidebarClickNote(_ click: EditorSettings.SidebarClick) -> String {
        switch click {
        case .preview: String(localized: "A preview tab (its name in italics) is replaced by the next file you click, so browsing doesn't pile up tabs. Double-click a file, or edit it, to keep its tab.")
        case .openTab: String(localized: "Every file you click gets a tab of its own and stays open.")
        case .doubleClick: String(localized: "A click only selects a file; double-click it (or press Return) to open it in a tab of its own, as in Notepad++.")
        }
    }

    var body: some View {
        TabView {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        ForEach(ThemeChoice.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: theme) { _, value in EditorSettings.themeChoice = value }

                    Picker("Font", selection: $fontName) {
                        Text("SF Mono (system)").tag("")
                        ForEach(fonts, id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: fontName) { _, value in EditorSettings.fontName = value }

                    LabeledContent("Size") {
                        Stepper("\(Int(fontSize)) pt", value: $fontSize, in: 8...48, step: 1)
                            .onChange(of: fontSize) { _, value in EditorSettings.fontSize = CGFloat(value) }
                    }
                    LabeledContent("Line spacing") {
                        Slider(value: $lineHeight, in: 1.0...2.0, step: 0.05) {
                            Text(String(format: "%.2f×", lineHeight))
                        }
                        .onChange(of: lineHeight) { _, value in EditorSettings.lineHeight = CGFloat(value) }
                    }
                }

                Section("Editor") {
                    Toggle("Wrap long lines", isOn: $wrapLines)
                        .onChange(of: wrapLines) { _, value in EditorSettings.wrapLines = value }
                    Toggle("Show line numbers", isOn: $showLineNumbers)
                        .onChange(of: showLineNumbers) { _, value in EditorSettings.showLineNumbers = value }
                    Toggle("Highlight the current line", isOn: $highlightCurrentLine)
                        .onChange(of: highlightCurrentLine) { _, value in EditorSettings.highlightCurrentLine = value }
                    Toggle("Show invisible characters (· → ¬)", isOn: $showInvisibles)
                        .onChange(of: showInvisibles) { _, value in EditorSettings.showInvisibles = value }
                    Toggle("Close brackets automatically", isOn: $autoCloseBrackets)
                        .onChange(of: autoCloseBrackets) { _, value in EditorSettings.autoCloseBrackets = value }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }
            Form {
                Section {
                    Picker("Indent using", selection: $indentUsesTabs) {
                        Text("Spaces").tag(false)
                        Text("Tabs").tag(true)
                    }
                    .onChange(of: indentUsesTabs) { _, value in
                        EditorSettings.defaultIndentation = Indentation(usesTabs: value, width: indentWidth)
                    }
                    Picker("Width", selection: $indentWidth) {
                        ForEach([2, 3, 4, 8], id: \.self) { Text("\($0)").tag($0) }
                    }
                    .onChange(of: indentWidth) { _, value in
                        EditorSettings.defaultIndentation = Indentation(usesTabs: indentUsesTabs, width: value)
                    }
                } header: {
                    Text("Indentation for new tabs")
                } footer: {
                    Text("Files you open keep their own indentation — Nimopad detects it.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Open read-only when larger than", selection: $largeFileMB) {
                        ForEach([10, 25, 50, 100, 250, 500], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                    .onChange(of: largeFileMB) { _, value in EditorSettings.largeFileThresholdMB = value }
                    Toggle("Open .log files in the log viewer", isOn: $opensLogsInViewer)
                        .onChange(of: opensLogsInViewer) { _, value in EditorSettings.opensLogsInViewer = value }
                } header: {
                    Text("Large files and logs")
                } footer: {
                    Text("Big files open instantly in a fast read-only viewer with Find and Go to Line. Logs also get Follow (new lines as they're written), Filter, Jump to Time and coloured errors and warnings. Click “Open as Text” there to edit one anyway.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Clicking a file in the sidebar", selection: $sidebarClick) {
                        Text("Shows a preview; double-click keeps it").tag(EditorSettings.SidebarClick.preview)
                        Text("Opens it in a new tab").tag(EditorSettings.SidebarClick.openTab)
                        Text("Selects it; double-click opens it").tag(EditorSettings.SidebarClick.doubleClick)
                    }
                    .onChange(of: sidebarClick) { _, value in EditorSettings.sidebarClick = value }
                } header: {
                    Text("Tabs")
                } footer: {
                    Text(Self.sidebarClickNote(sidebarClick))
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Show open tabs above the folders", isOn: $sidebarShowsOpenTabs)
                        .onChange(of: sidebarShowsOpenTabs) { _, value in EditorSettings.sidebarShowsOpenTabs = value }
                    Toggle("Highlight the current file in the folder tree", isOn: $sidebarFollowsActiveFile)
                        .onChange(of: sidebarFollowsActiveFile) { _, value in EditorSettings.sidebarFollowsActiveFile = value }
                } header: {
                    Text("Sidebar")
                } footer: {
                    Text("When switching tabs, the folder tree opens to the file you're looking at.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Files", systemImage: "folder") }
            Form {
                Section {
                    Toggle("Quick capture shortcuts", isOn: $quickCapture)
                        .onChange(of: quickCapture) { _, value in QuickCapture.isOn = value }
                } header: {
                    Text("Quick capture")
                } footer: {
                    Text("In any app, ⌃⌥N opens a new note in Nimopad and ⌃⌥⇧N a note with what's on the clipboard. Right-click selected text ▸ Services ▸ New Nimopad Note with Selection, or Add to Nimopad Note.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Keep version history", isOn: $keepsHistory)
                        .onChange(of: keepsHistory) { _, value in HistoryManager.isOn = value }
                    Button("Clear Version History…") { confirmClearHistory = true }
                        .confirmationDialog("Delete every kept version?", isPresented: $confirmClearHistory) {
                            Button("Delete Versions", role: .destructive) { HistoryManager.shared.forgetEverything() }
                        } message: {
                            Text("Your files and tabs stay as they are. Only the older versions Nimopad kept are deleted.")
                        }
                } header: {
                    Text("Version history")
                } footer: {
                    Text("A copy when a file is opened, each time you save, and every few minutes while you edit, kept on this Mac for up to 90 days (File ▸ Version History…). Private tabs, .env files, private keys and text with passwords are never copied.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Features", systemImage: "sparkles") }
            Form {
                UpdatesSection()

                Section("Privacy") {
                    Label("Your text never leaves this Mac. Nimopad only goes online to check for updates, if you let it — and sends nothing about you or your files.", systemImage: "lock.shield")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 520, height: 470)
        // Changed elsewhere (View menu, toolbar, ⌘+/⌘−): show the current values.
        .onReceive(NotificationCenter.default.publisher(for: EditorSettings.didChange)) { _ in reload() }
    }

    private func reload() {
        if theme != EditorSettings.themeChoice { theme = EditorSettings.themeChoice }
        if fontName != EditorSettings.fontName { fontName = EditorSettings.fontName }
        if fontSize != Double(EditorSettings.fontSize) { fontSize = Double(EditorSettings.fontSize) }
        if lineHeight != Double(EditorSettings.lineHeight) { lineHeight = Double(EditorSettings.lineHeight) }
        if wrapLines != EditorSettings.wrapLines { wrapLines = EditorSettings.wrapLines }
        if showLineNumbers != EditorSettings.showLineNumbers { showLineNumbers = EditorSettings.showLineNumbers }
        if showInvisibles != EditorSettings.showInvisibles { showInvisibles = EditorSettings.showInvisibles }
        if highlightCurrentLine != EditorSettings.highlightCurrentLine { highlightCurrentLine = EditorSettings.highlightCurrentLine }
        if autoCloseBrackets != EditorSettings.autoCloseBrackets { autoCloseBrackets = EditorSettings.autoCloseBrackets }
        if indentUsesTabs != EditorSettings.defaultIndentation.usesTabs { indentUsesTabs = EditorSettings.defaultIndentation.usesTabs }
        if indentWidth != EditorSettings.defaultIndentation.width { indentWidth = EditorSettings.defaultIndentation.width }
        if largeFileMB != EditorSettings.largeFileThresholdMB { largeFileMB = EditorSettings.largeFileThresholdMB }
        if sidebarShowsOpenTabs != EditorSettings.sidebarShowsOpenTabs { sidebarShowsOpenTabs = EditorSettings.sidebarShowsOpenTabs }
        if sidebarFollowsActiveFile != EditorSettings.sidebarFollowsActiveFile { sidebarFollowsActiveFile = EditorSettings.sidebarFollowsActiveFile }
    }
}

/// Settings ▸ Updates (the website version, through Sparkle).
private struct UpdatesSection: View {
    @State private var automaticallyChecks = Updates.shared.automaticallyChecks
    @State private var automaticallyDownloads = Updates.shared.automaticallyDownloads
    @State private var lastCheck = Updates.shared.lastCheck

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $automaticallyChecks)
                .onChange(of: automaticallyChecks) { _, value in Updates.shared.automaticallyChecks = value }
            Toggle("Download and install updates in the background", isOn: $automaticallyDownloads)
                .disabled(!automaticallyChecks)
                .onChange(of: automaticallyDownloads) { _, value in Updates.shared.automaticallyDownloads = value }
            LabeledContent("Version \(AppInfo.version) (\(AppInfo.build))") {
                Button("Check Now") {
                    Updates.shared.checkForUpdates(nil)
                    lastCheck = Updates.shared.lastCheck
                }
                .disabled(!Updates.isEnabled)
            }
        } header: {
            Text("Updates")
        } footer: {
            Group {
                if !Updates.isEnabled {
                    Text("Updates are off in this copy (Nimopad Dev, run from Xcode).")
                } else if let lastCheck {
                    Text("Last checked \(lastCheck.formatted(.relative(presentation: .named))). New versions are installed only if they're signed by Nimopad.")
                } else {
                    Text("New versions are installed only if they're signed by Nimopad. Help ▸ Check for Updates… works any time.")
                }
            }
            .foregroundStyle(.secondary)
        }
        .disabled(!Updates.isEnabled)
    }
}

@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.title = String(localized: "Settings")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }
}

#Preview("Settings") {
    SettingsView()
}
