import AppKit
import NimoCore
import Sparkle

/// Updates for the version people download from the website, using Sparkle (the standard
/// updater for Mac apps outside the App Store).
///
/// - Help ▸ Check for Updates… (and the same item in the Nimopad menu) checks right away.
/// - Settings ▸ Updates: check automatically (Sparkle asks once, on the second launch),
///   and optionally download and install in the background.
/// - Each update is a signed .dmg listed in the feed (`SUFeedURL`). Sparkle installs it only
///   if its signature matches the public key built into Nimopad (`SUPublicEDKey`).
/// - Nothing about you or your files is sent: only the feed and the download are fetched.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()

    private var controller: SPUStandardUpdaterController!
    var updater: SPUUpdater { controller.updater }

    /// Off while testing and in the "Nimopad Dev" copy Xcode runs (so it never offers to
    /// replace itself) — unless launched with `-NimoUpdates YES` to try the updater.
    static var isEnabled: Bool {
        if AppDelegate.isRunningTests { return false }
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "NimoUpdates")
        #else
        return true
        #endif
    }

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: Self.isEnabled, updaterDelegate: self, userDriverDelegate: nil)
    }

    /// Starts the updater at launch (it schedules the automatic checks).
    func start() { _ = controller }

    /// Help ▸ Check for Updates…
    @objc func checkForUpdates(_ sender: Any?) {
        guard Self.isEnabled else { return }
        controller.checkForUpdates(sender)
    }

    var canCheckForUpdates: Bool { Self.isEnabled && updater.canCheckForUpdates }

    var automaticallyChecks: Bool {
        get { Self.isEnabled && updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloads: Bool {
        get { Self.isEnabled && updater.automaticallyDownloadsUpdates }
        set { updater.automaticallyDownloadsUpdates = newValue }
    }

    var lastCheck: Date? { Self.isEnabled ? updater.lastUpdateCheckDate : nil }

    // MARK: SPUUpdaterDelegate

    /// A different feed for testing an update end to end (`-NimoUpdateFeed http://…`).
    /// Only in test builds: the copy people download always uses the website's feed.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        AppInfo.allowsTestOptions ? UserDefaults.standard.string(forKey: "NimoUpdateFeed") : nil
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.updates.info("Update available: \(item.displayVersionString, privacy: .public)")
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        Log.updates.error("Update check stopped: \(error.localizedDescription, privacy: .public)")
    }
}

extension Updates: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates(_:)) { return canCheckForUpdates }
        return true
    }
}

/// What this build is and where it runs — for the About window and Help ▸ System Requirements.
enum AppInfo {
    /// Test-only launch options (`-NimoUpdateFeed`, `-NimoQuitAfter`) work in Debug builds
    /// and in throwaway copies with their own app id — the update test (`NIMO_TEST_BUILD=1`)
    /// and release.sh's launch check — never in the real app.
    nonisolated static var allowsTestOptions: Bool {
        #if DEBUG
        return true
        #else
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.hasSuffix(".updatetest") || id.hasSuffix(".smoketest")
        #endif
    }

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }
    static var minimumMacOS: String { Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "15.0" }

    /// "macOS 15 Sequoia" for "15.0".
    static var minimumMacOSName: String {
        let major = minimumMacOS.split(separator: ".").first.map(String.init) ?? minimumMacOS
        let names = ["13": "Ventura", "14": "Sonoma", "15": "Sequoia", "26": "Tahoe"]
        return "macOS \(major)" + (names[major].map { " \($0)" } ?? "")
    }

    /// The processor kinds this copy of Nimopad contains code for.
    static var architectures: [String] {
        let types = Bundle.main.executableArchitectures?.map(\.intValue) ?? []
        var result: [String] = []
        if types.contains(NSBundleExecutableArchitectureARM64) { result.append("Apple silicon") }
        if types.contains(NSBundleExecutableArchitectureX86_64) { result.append("Intel") }
        return result
    }

    /// "Apple silicon" or "Intel" — the Mac this is running on (not what Rosetta pretends).
    static var thisMac: String {
        #if arch(arm64)
        return "Apple silicon"
        #else
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let translated = sysctlbyname("sysctl.proc_translated", &value, &size, nil, 0) == 0 && value == 1
        return translated ? String(localized: "Apple silicon (using Rosetta)") : "Intel"
        #endif
    }

    static var thisMacOS: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    /// "Requires macOS 15 Sequoia or later. Runs natively on Apple silicon and Intel Macs."
    static var requirements: String {
        let chips = architectures.count == 2 ? String(localized: "Apple silicon and Intel Macs") : (architectures.first.map { String(localized: "\($0) Macs") } ?? String(localized: "this Mac"))
        return String(localized: "Requires \(minimumMacOSName) or later. Runs natively on \(chips).")
    }
}
