import AppKit

/// Builds the menu bar in code (no storyboard). Actions travel along the responder chain,
/// so e.g. "Save" reaches the active document and "Find…" reaches the focused text view.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(formatMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "Help")
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    // MARK: Menus

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Nimopad")
        menu.addItem(item("About Nimopad", #selector(AppDelegate.showAbout(_:))))
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        let servicesItem = item("Services", nil)
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        menu.addItem(servicesItem)
        menu.addItem(.separator())
        menu.addItem(item("Hide Nimopad", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit Nimopad", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("New", #selector(NSDocumentController.newDocument(_:)), "n"))
        menu.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        // NSDocumentController fills this submenu because it contains "Clear Menu".
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = item("Open Recent", nil)
        recentItem.submenu = recent
        menu.addItem(recentItem)
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(item("Save…", #selector(NSDocument.save(_:)), "s"))
        menu.addItem(item("Save As…", #selector(NSDocument.saveAs(_:)), "S"))
        menu.addItem(item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Print…", #selector(NSDocument.printDocument(_:)), "p"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "Z"))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())

        let find = NSMenu(title: "Find")
        find.addItem(finder("Find…", .showFindInterface, "f"))
        find.addItem(finder("Find and Replace…", .showReplaceInterface, "f", [.command, .option]))
        find.addItem(finder("Find Next", .nextMatch, "g"))
        find.addItem(finder("Find Previous", .previousMatch, "G"))
        find.addItem(finder("Use Selection for Find", .setSearchString, "e"))
        let findItem = item("Find", nil)
        findItem.submenu = find
        menu.addItem(findItem)
        return menu
    }

    private static func formatMenu() -> NSMenu {
        let menu = NSMenu(title: "Format")
        menu.addItem(FormatMenus.submenu("Line Endings", FormatMenus.lineEndingItems()))
        FormatMenus.encodingMenuItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(FormatMenus.submenu("Indentation", FormatMenus.indentationItems()))
        menu.addItem(item("Shift Right", #selector(EditorTextView.shiftRight(_:)), "]"))
        menu.addItem(item("Shift Left", #selector(EditorTextView.shiftLeft(_:)), "["))
        menu.addItem(.separator())
        menu.addItem(item("Go to Line…", #selector(EditorWindowController.goToLine(_:)), "l"))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Word Wrap", #selector(EditorWindowController.toggleWordWrap(_:)), "z", [.option]))
        menu.addItem(item("Show Invisibles", #selector(EditorWindowController.toggleInvisibles(_:)), "i", [.command, .option]))
        menu.addItem(item("Line Numbers", #selector(EditorWindowController.toggleLineNumbers(_:))))
        menu.addItem(item("Highlight Current Line", #selector(EditorWindowController.toggleCurrentLineHighlight(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bigger", #selector(EditorWindowController.makeTextBigger(_:)), "+"))
        menu.addItem(item("Smaller", #selector(EditorWindowController.makeTextSmaller(_:)), "-"))
        menu.addItem(item("Actual Size", #selector(EditorWindowController.makeTextDefaultSize(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:))))
        menu.addItem(item("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    // MARK: Helpers

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        // An uppercase key already implies Shift.
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        return item
    }

    private static func finder(_ title: String, _ action: NSTextFinder.Action, _ key: String,
                               _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let menuItem = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers)
        menuItem.tag = action.rawValue
        return menuItem
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
