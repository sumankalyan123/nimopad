import SwiftUI

/// Content of the "About Nimopad" window.
/// Tip: open this file in Xcode and press ⌥⌘↩ (Editor ▸ Canvas) to see the live preview on the right.
struct AboutView: View {
    @State private var caretOn = true

    private var version: String { "Version \(AppInfo.version) (\(AppInfo.build))" }

    var body: some View {
        VStack(spacing: 14) {
            NimoMark(size: 128, caretVisible: caretOn)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                .padding(.bottom, 6)
            Text("Nimopad")
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.5)
            Text("The fast, beautiful notepad for Mac.")
                .foregroundStyle(.secondary)
            Text(version)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            Divider().frame(width: 200).padding(.vertical, 4)
            Label("Your text never leaves your Mac.", systemImage: "lock.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(AppInfo.requirements)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .padding(.horizontal, 48)
        .padding(.top, 36)
        .padding(.bottom, 32)
        .frame(minWidth: 360)
        .task {
            // Blink the cursor in the logo, like a real text cursor.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(530))
                caretOn.toggle()
            }
        }
    }
}

#Preview("About — light") {
    AboutView()
        .preferredColorScheme(.light)
}

#Preview("About — dark") {
    AboutView()
        .preferredColorScheme(.dark)
}
