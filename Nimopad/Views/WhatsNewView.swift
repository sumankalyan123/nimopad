import AppKit
import NimoCore
import SwiftUI

/// "What's New in Nimopad": the release notes from CHANGELOG.md (bundled in the app, so it
/// works offline). Shown once after an update, and from Help ▸ What's New in Nimopad.
struct WhatsNewView: View {
    let entries: [Changelog.Entry]
    let title: String
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                NimoMark(size: 44, caretVisible: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title2.weight(.semibold))
                    Text("Version \(AppInfo.version) (\(AppInfo.build))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if entries.isEmpty {
                        Text("No release notes for this version.").foregroundStyle(.secondary)
                    }
                    ForEach(entries, id: \.version) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(entry.version).font(.headline)
                                if let date = entry.date { Text(date).font(.caption).foregroundStyle(.tertiary) }
                            }
                            ForEach(Array(entry.notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                NoteLine(line: line)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Text(AppInfo.requirements).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue", action: onClose).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 460)
    }
}

/// One line of release notes: "- item" becomes a bullet, "### Heading" a small heading.
private struct NoteLine: View {
    let line: String

    var body: some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(.secondary)
                Text(Self.inline(String(trimmed.dropFirst(2))))
            }
            .padding(.leading, line.hasPrefix("  ") ? 16 : 0)
        } else if trimmed.hasPrefix("#") {
            Text(Self.inline(trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                .font(.subheadline.weight(.semibold)).padding(.top, 4)
        } else if !trimmed.isEmpty {
            Text(Self.inline(trimmed))
        }
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}

/// Shows the release notes in a small window.
@MainActor
final class WhatsNewWindowController: NSWindowController {
    static let shared = WhatsNewWindowController()

    /// The notes bundled with this copy of Nimopad.
    static var changelog: String {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 460),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "What's New in Nimopad")
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Every version's notes (Help ▸ What's New in Nimopad).
    func showAll() {
        show(entries: Changelog.entries(in: Self.changelog), title: String(localized: "What's New in Nimopad"))
    }

    /// Just what changed since `old` (after an update).
    func showChanges(since old: String) {
        let entries = Changelog.entries(in: Self.changelog, after: old, upTo: AppInfo.version)
        guard !entries.isEmpty else { return }
        show(entries: entries, title: String(localized: "Nimopad was updated"))
    }

    private func show(entries: [Changelog.Entry], title: String) {
        window?.contentViewController = NSHostingController(rootView: WhatsNewView(entries: entries, title: title) { [weak self] in
            self?.close()
        })
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Called at launch: after an update, show what's new once. (A first install shows nothing.)
    static func showIfUpdated() {
        let key = "lastRunVersion"
        let current = AppInfo.version
        let last = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(current, forKey: key)
        guard let last, let old = AppVersion(last), let new = AppVersion(current), new > old else { return }
        shared.showChanges(since: last)
    }
}
