import AppKit
import NimoCore

/// Builds the menu bar in code (no storyboard). Actions travel along the responder chain:
/// "Save" reaches the active document, "Find…" the focused text view, tab commands the
/// workspace window.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(formatMenu()))
        main.addItem(submenu(toolsMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    // MARK: Menus

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Nimopad")
        menu.addItem(item("About Nimopad", #selector(AppDelegate.showAbout(_:))))
        menu.addItem(updatesItem())
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(AppDelegate.showSettings(_:)), ","))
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

    /// Help: updates, release notes, system requirements, website.
    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(updatesItem())
        menu.addItem(item("What's New in Nimopad", #selector(AppDelegate.showWhatsNew(_:))))
        menu.addItem(item("System Requirements", #selector(AppDelegate.showSystemRequirements(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Nimopad Website", #selector(AppDelegate.openWebsite(_:))))
        return menu
    }

    private static func updatesItem() -> NSMenuItem {
        let entry = item("Check for Updates…", #selector(Updates.checkForUpdates(_:)))
        entry.target = Updates.shared
        return entry
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("New Tab", #selector(NSDocumentController.newDocument(_:)), "n"))
        menu.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        menu.addItem(item("Open Folder…", #selector(WorkspaceWindowController.openFolderPanel(_:)), "O"))
        // NSDocumentController fills this submenu because it contains "Clear Menu".
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = item("Open Recent", nil)
        recentItem.submenu = recent
        menu.addItem(recentItem)
        menu.addItem(.separator())
        menu.addItem(item("Close Tab", #selector(WorkspaceWindowController.closeTab(_:)), "w"))
        menu.addItem(item("Close Other Tabs", #selector(WorkspaceWindowController.closeOtherTabs(_:)), "w", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Save…", #selector(NSDocument.save(_:)), "s"))
        menu.addItem(item("Save As…", #selector(NSDocument.saveAs(_:)), "S"))
        menu.addItem(item("Save All", #selector(WorkspaceWindowController.saveAllDocuments(_:)), "s", [.command, .option]))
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
        find.addItem(.separator())
        find.addItem(item("Find in Files…", #selector(WorkspaceWindowController.showFindInFiles(_:)), "F"))
        let findItem = item("Find", nil)
        findItem.submenu = find
        menu.addItem(findItem)

        let cursors = NSMenu(title: "Multiple Cursors")
        cursors.addItem(item("Add Next Occurrence", #selector(EditorTextView.selectNextOccurrence(_:)), "d"))
        cursors.addItem(item("Select All Occurrences", #selector(EditorTextView.selectAllOccurrences(_:)), "L"))
        cursors.addItem(item("Add Cursor Above", #selector(EditorTextView.addCursorAbove(_:)),
                             String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), [.command, .option]))
        cursors.addItem(item("Add Cursor Below", #selector(EditorTextView.addCursorBelow(_:)),
                             String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), [.command, .option]))
        cursors.addItem(.separator())
        let hint = item("⌥-click adds a cursor · ⌥-drag selects a column · Esc ends", nil)
        hint.isEnabled = false
        cursors.addItem(hint)
        let cursorsItem = item("Multiple Cursors", nil)
        cursorsItem.submenu = cursors
        menu.addItem(cursorsItem)
        return menu
    }

    private static func formatMenu() -> NSMenu {
        let menu = NSMenu(title: "Format")
        menu.addItem(FormatMenus.submenu("Language", FormatMenus.languageItems()))
        menu.addItem(FormatMenus.submenu("Line Endings", FormatMenus.lineEndingItems()))
        FormatMenus.encodingMenuItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(FormatMenus.submenu("Indentation", FormatMenus.indentationItems()))
        menu.addItem(item("Shift Right", #selector(EditorTextView.shiftRight(_:)), "]"))
        menu.addItem(item("Shift Left", #selector(EditorTextView.shiftLeft(_:)), "["))
        menu.addItem(.separator())
        menu.addItem(item("Go to Line…", #selector(EditorViewController.goToLine(_:)), "l"))
        return menu
    }

    private static func toolsMenu() -> NSMenu {
        let menu = NSMenu(title: "Tools")
        menu.addItem(item("Command Palette…", #selector(WorkspaceWindowController.showCommandPalette(_:)), "p", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Compare…", #selector(WorkspaceWindowController.compareTabs(_:)), "c", [.command, .option]))
        menu.addItem(item("Compare with Clipboard", #selector(WorkspaceWindowController.compareWithClipboard(_:))))
        menu.addItem(item("Compare with Saved Version", #selector(WorkspaceWindowController.compareWithSavedVersion(_:))))
        menu.addItem(.separator())
        var groups: [String] = []
        for tool in TextTool.all where !groups.contains(tool.group) { groups.append(tool.group) }
        for group in groups {
            let tools = TextTool.all.filter { $0.group == group }.map { tool -> NSMenuItem in
                let entry = item(tool.name, #selector(EditorViewController.applyTextTool(_:)))
                entry.representedObject = tool.id
                return entry
            }
            menu.addItem(FormatMenus.submenu(group, tools))
        }
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Hide Sidebar", #selector(WorkspaceWindowController.toggleWorkspaceSidebar(_:)), "s", [.command, .control]))
        menu.addItem(item("Reveal in Sidebar", #selector(WorkspaceWindowController.revealActiveInSidebar(_:)), "j", [.command, .shift]))
        menu.addItem(item("Filter Files…", #selector(WorkspaceWindowController.focusSidebarFilter(_:)), "o", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Pin Tab", #selector(WorkspaceWindowController.togglePinTab(_:)), "p", [.command, .option]))
        menu.addItem(item("Show Next Tab", #selector(WorkspaceWindowController.selectNextTab(_:)), "\t", [.control]))
        menu.addItem(item("Show Previous Tab", #selector(WorkspaceWindowController.selectPreviousTab(_:)), "\t", [.control, .shift]))
        let tabs = NSMenu(title: "Go to Tab")
        for number in 1...9 {
            let entry = item(number == 9 ? "Last Tab" : "Tab \(number)", #selector(WorkspaceWindowController.selectTabByNumber(_:)), "\(number)")
            entry.tag = number
            tabs.addItem(entry)
        }
        let tabsItem = item("Go to Tab", nil)
        tabsItem.submenu = tabs
        menu.addItem(tabsItem)
        menu.addItem(.separator())
        menu.addItem(item("Markdown Preview", #selector(EditorViewController.toggleMarkdownPreview(_:)), "m", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Word Wrap", #selector(EditorViewController.toggleWordWrap(_:)), "z", [.command, .option]))   // ⌥⌘Z: plain ⌥Z types Ω
        menu.addItem(item("Show Invisibles", #selector(EditorViewController.toggleInvisibles(_:)), "i", [.command, .option]))
        menu.addItem(item("Line Numbers", #selector(EditorViewController.toggleLineNumbers(_:))))
        menu.addItem(item("Highlight Current Line", #selector(EditorViewController.toggleCurrentLineHighlight(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bigger", #selector(EditorViewController.makeTextBigger(_:)), "+"))
        menu.addItem(item("Smaller", #selector(EditorViewController.makeTextSmaller(_:)), "-"))
        menu.addItem(item("Actual Size", #selector(EditorViewController.makeTextDefaultSize(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Hide Toolbar", #selector(WorkspaceWindowController.toggleToolStrip(_:)), "t", [.command, .option]))
        let buttons = NSMenu(title: "Toolbar Buttons")
        buttons.delegate = ToolStripMenu.shared
        let buttonsItem = item("Toolbar Buttons", nil)
        buttonsItem.submenu = buttons
        menu.addItem(buttonsItem)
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
