import AppKit
import SwiftUI

/// Shown when no tabs are open: quick actions, recent files/folders, keyboard tips.
/// Tip: open this file in Xcode and use the canvas (⌥⌘↩) to see it live.
struct WelcomeView: View {
    var recent: [URL]
    /// False while the sidebar shows its own "Open a folder" card and recent folders: this
    /// screen then keeps to files, so nothing is shown twice.
    var showsFolders = true
    var onNewTab: () -> Void = {}
    var onOpenFile: () -> Void = {}
    var onOpenFolder: () -> Void = {}
    var onOpenRecent: (URL) -> Void = { _ in }
    var onCommandPalette: () -> Void = {}
    var version: String = AppInfo.version
    var onWhatsNew: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Two columns when there's room; just the actions in a narrow window.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 56) {
                actions
                recentAndTips
            }
            actions
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { footer }
        // Files or folders dropped on the start screen open.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in WorkspaceWindowController.shared.open(url) }
                }
            }
            return true
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                NimoMark(size: 56, dark: true)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nimopad").font(.system(size: 30, weight: .semibold)).tracking(-0.6)
                    Text("The fast notepad for Mac.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ActionRow(symbol: "square.and.pencil", title: String(localized: "New Tab"), shortcut: "⌘N", action: onNewTab)
                ActionRow(symbol: "doc", title: String(localized: "Open File…"), shortcut: "⌘O", action: onOpenFile)
                if showsFolders {
                    ActionRow(symbol: "folder", title: String(localized: "Open Folder…"), shortcut: "⇧⌘O", action: onOpenFolder)
                }
                ActionRow(symbol: "command", title: String(localized: "Command Palette"), shortcut: "⇧⌘P", action: onCommandPalette)
            }
            .padding(.top, 6)
        }
        .frame(width: 300, alignment: .leading)
    }

    private var shownRecent: [URL] { showsFolders ? recent : recent.filter { !$0.hasDirectoryPath } }

    private var recentAndTips: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(showsFolders ? "Recent" : "Recent Files")
                if shownRecent.isEmpty {
                    Text(showsFolders ? "Files and folders you open will show up here." : "Files you open will show up here.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(shownRecent.prefix(7), id: \.self) { url in
                        Button { onOpenRecent(url) } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: FileIcon.image(for: url, isDirectory: url.hasDirectoryPath, size: 12) ?? NSImage())
                                Text(url.lastPathComponent).lineLimit(1)
                                Text(Self.shortPath(url)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            .font(.callout)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(url.path)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("Tips")
                // A grid: the keys column is as wide as the widest key, so each tip reads as one line.
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    Tip(keys: "⌃⌥N", text: "A new note from any app")
                    Tip(keys: "⌥⌘Y", text: "Version history of a file")
                    Tip(keys: "⇧⌘M", text: "Preview Markdown, CSV and JSON")
                    Tip(keys: "⌃⇧R", text: "Record a macro (⌃⇧P plays it)")
                    Tip(keys: "⌘L", text: "Go to a line")
                }
                Label("Unsaved tabs are kept safely — even after a crash.", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
        .frame(width: 320, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("Version \(version)")
            Text("·")
            Button("What’s New", action: onWhatsNew)
                .buttonStyle(.plain)
                .foregroundStyle(Color.nimoCaretOnLight)
                .pointerStyle(.link)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.bottom, 18)
    }

    /// "~/Documents/notes" (the real home folder: inside the sandbox, the app's own home is
    /// its container, which never matches).
    private static func shortPath(_ url: URL) -> String {
        RecentFolderRow.shortPath(url.deletingLastPathComponent())
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).tracking(0.6)
    }
}

private struct ActionRow: View {
    let symbol: String
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(Color.nimoCaretOnLight)
                Text(title)
                Spacer()
                Text(shortcut).font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            .font(.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.07 : 0.035)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityHint(shortcut)
    }
}

private struct Tip: View {
    let keys: String
    let text: LocalizedStringKey
    var body: some View {
        GridRow {
            Text(keys)
                .font(.caption.monospaced())
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.35)))
            Text(text).font(.callout)
        }
    }
}

#Preview("Welcome") {
    WelcomeView(recent: [URL(fileURLWithPath: "/Users/me/projects/api/report.sql"),
                         URL(fileURLWithPath: "/Users/me/projects/api/", isDirectory: true),
                         URL(fileURLWithPath: "/Users/me/notes/README.md")])
        .frame(width: 900, height: 560)
}
