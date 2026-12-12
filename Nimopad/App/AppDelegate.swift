import AppKit
import SwiftUI

/// The app's entry point. `main()` starts AppKit, installs our menus and runs the event loop.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// NSApplication holds its delegate weakly, so we keep a strong reference here.
    private static var instance: AppDelegate?
    private var aboutWindow: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        instance = delegate
        app.delegate = delegate
        app.mainMenu = MainMenu.build()
        app.run()
    }

    // Open an empty untitled tab on launch and when the Dock icon is clicked with no windows.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// "About Nimopad" menu item. The window content is SwiftUI (see AboutView.swift).
    @objc func showAbout(_ sender: Any?) {
        if aboutWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            window.title = "About Nimopad"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            aboutWindow = window
        }
        aboutWindow?.makeKeyAndOrderFront(sender)
    }
}
