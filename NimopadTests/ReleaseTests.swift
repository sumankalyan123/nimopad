import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Website release pieces: version info, release notes, the Help menu, the updater's
/// settings and the system requirements shown to people.
@MainActor
final class ReleaseTests: XCTestCase {
    func testVersionComesFromTheProject() throws {
        XCTAssertNotNil(AppVersion(AppInfo.version), "CFBundleShortVersionString is a real version, not a fixed 1.0")
        XCTAssertNotEqual(AppInfo.version, "1.0")
        XCTAssertNotNil(Int(AppInfo.build))
    }

    func testEveryVersionHasReleaseNotes() {
        let entries = Changelog.entries(in: WhatsNewWindowController.changelog)
        XCTAssertFalse(entries.isEmpty, "CHANGELOG.md is bundled in the app")
        XCTAssertTrue(entries.contains { $0.version == AppInfo.version },
                      "CHANGELOG.md needs a '## \(AppInfo.version)' section before this version ships")
    }

    func testRequirementsAreSpelledOut() {
        XCTAssertEqual(AppInfo.minimumMacOS, "15.0")
        XCTAssertTrue(AppInfo.requirements.hasPrefix("Requires macOS 15 Sequoia or later."))
        XCTAssertFalse(AppInfo.architectures.isEmpty)
        XCTAssertTrue(["Apple silicon", "Intel", "Apple silicon (using Rosetta)"].contains(AppInfo.thisMac))
    }

    func testUpdatesAreWiredButOffWhileTesting() throws {
        XCTAssertFalse(Updates.isEnabled, "tests (and the Dev copy) never check for updates")
        let info = Bundle.main.infoDictionary ?? [:]
        XCTAssertEqual(info["SUFeedURL"] as? String, "https://sumankalyan123.github.io/nimopad-releases/appcast.xml")
        let key = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32, "a real Ed25519 public key")
        XCTAssertEqual(info["SUEnableSystemProfiling"] as? Bool, false, "no system profile is sent")
        XCTAssertEqual(info["SUEnableInstallerLauncherService"] as? Bool, true, "needed to install from the sandbox")
    }

    func testHelpMenuOffersUpdatesNotesAndRequirements() throws {
        let help = try XCTUnwrap(NSApp.helpMenu)
        let titles = help.items.map(\.title)
        for title in ["Check for Updates…", "What's New in Nimopad", "System Requirements", "Nimopad Website"] {
            XCTAssertTrue(titles.contains(title), "Help ▸ \(title)")
        }
        let check = try XCTUnwrap(help.items.first { $0.title == "Check for Updates…" })
        XCTAssertTrue(check.target === Updates.shared)
        XCTAssertFalse(Updates.shared.validateMenuItem(check), "greyed out where updates are off")
        let appMenu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        XCTAssertTrue(appMenu.items.contains { $0.title == "Check for Updates…" }, "also under Nimopad, as on every Mac app")
    }

    func testWhatsNewAppearsOnlyAfterAnUpdate() {
        let key = "lastRunVersion"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            UserDefaults.standard.set(saved, forKey: key)
            WhatsNewWindowController.shared.close()
        }
        UserDefaults.standard.removeObject(forKey: key)
        WhatsNewWindowController.showIfUpdated()
        XCTAssertFalse(WhatsNewWindowController.shared.window?.isVisible ?? false, "a first install shows nothing")
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), AppInfo.version)

        WhatsNewWindowController.showIfUpdated()
        XCTAssertFalse(WhatsNewWindowController.shared.window?.isVisible ?? false, "same version again: nothing")

        UserDefaults.standard.set("0.0.1", forKey: key)
        WhatsNewWindowController.showIfUpdated()
        XCTAssertTrue(WhatsNewWindowController.shared.window?.isVisible ?? false, "after an update the notes show once")
    }
}
