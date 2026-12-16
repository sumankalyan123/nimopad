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
        let menu = NSMenu(title: String(localized: "Nimopad"))
        menu.addItem(item(String(localized: "About Nimopad"), #selector(AppDelegate.showAbout(_:))))
        menu.addItem(updatesItem())
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Settings…"), #selector(AppDelegate.showSettings(_:)), ","))
        menu.addItem(.separator())
        let services = NSMenu(title: String(localized: "Services"))
        let servicesItem = item(String(localized: "Services"), nil)
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        menu.addItem(servicesItem)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Hide Nimopad"), #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Quit Nimopad"), #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    /// Help: updates, release notes, system requirements, website.
    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Help"))
        menu.addItem(updatesItem())
        menu.addItem(item(String(localized: "What's New in Nimopad"), #selector(AppDelegate.showWhatsNew(_:))))
        menu.addItem(item(String(localized: "System Requirements"), #selector(AppDelegate.showSystemRequirements(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Nimopad Website"), #selector(AppDelegate.openWebsite(_:))))
        menu.addItem(item(String(localized: "Install Command Line Tool…"), #selector(AppDelegate.installCommandLineTool(_:))))
        menu.addItem(item(String(localized: "Acknowledgements"), #selector(AppDelegate.showAcknowledgements(_:))))
        return menu
    }

    private static func updatesItem() -> NSMenuItem {
        let entry = item(String(localized: "Check for Updates…"), #selector(Updates.checkForUpdates(_:)))
        entry.target = Updates.shared
        return entry
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "File"))
        menu.addItem(item(String(localized: "New Tab"), #selector(NSDocumentController.newDocument(_:)), "n"))
        menu.addItem(item(String(localized: "New Window"), #selector(WorkspaceWindowController.newWindow(_:)), "N"))
        menu.addItem(item(String(localized: "Open…"), #selector(NSDocumentController.openDocument(_:)), "o"))
        menu.addItem(item(String(localized: "Open Folder…"), #selector(WorkspaceWindowController.openFolderPanel(_:)), "O"))
        // NSDocumentController fills this submenu because it contains "Clear Menu".
        let recent = NSMenu(title: String(localized: "Open Recent"))
        recent.addItem(item(String(localized: "Clear Menu"), #selector(NSDocumentController.clearRecentDocuments(_:))))
        let recentItem = item(String(localized: "Open Recent"), nil)
        recentItem.submenu = recent
        menu.addItem(recentItem)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Close Tab"), #selector(WorkspaceWindowController.closeTab(_:)), "w"))
        menu.addItem(item(String(localized: "Close Other Tabs"), #selector(WorkspaceWindowController.closeOtherTabs(_:)), "w", [.command, .option]))
        menu.addItem(item(String(localized: "Reopen Closed Tab"), #selector(WorkspaceWindowController.reopenClosedTab(_:)), "T"))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Save"), #selector(NSDocument.save(_:)), "s"))
        menu.addItem(item(String(localized: "Save As…"), #selector(NSDocument.saveAs(_:)), "S"))
        menu.addItem(item(String(localized: "Save All"), #selector(WorkspaceWindowController.saveAllDocuments(_:)), "s", [.command, .option]))
        menu.addItem(item(String(localized: "Revert to Saved"), #selector(NSDocument.revertToSaved(_:))))
        menu.addItem(item(String(localized: "Version History…"), #selector(WorkspaceWindowController.showVersionHistory(_:)), "y", [.command, .option]))
        menu.addItem(item(String(localized: "Private Tab"), #selector(WorkspaceWindowController.togglePrivateTab(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Print…"), #selector(NSDocument.printDocument(_:)), "p"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Edit"))
        menu.addItem(item(String(localized: "Undo"), Selector(("undo:")), "z"))
        menu.addItem(item(String(localized: "Redo"), Selector(("redo:")), "Z"))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Cut"), #selector(NSText.cut(_:)), "x"))
        menu.addItem(item(String(localized: "Copy"), #selector(NSText.copy(_:)), "c"))
        menu.addItem(item(String(localized: "Paste"), #selector(NSText.paste(_:)), "v"))
        menu.addItem(item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())

        let find = NSMenu(title: String(localized: "Find"))
        find.addItem(finder(String(localized: "Find…"), .showFindInterface, "f"))
        find.addItem(finder(String(localized: "Find and Replace…"), .showReplaceInterface, "f", [.command, .option]))
        find.addItem(finder(String(localized: "Find Next"), .nextMatch, "g"))
        find.addItem(finder(String(localized: "Find Previous"), .previousMatch, "G"))
        find.addItem(finder(String(localized: "Use Selection for Find"), .setSearchString, "e"))
        find.addItem(.separator())
        find.addItem(item(String(localized: "Find in Files…"), #selector(WorkspaceWindowController.showFindInFiles(_:)), "F"))
        let findItem = item(String(localized: "Find"), nil)
        findItem.submenu = find
        menu.addItem(findItem)

        let cursors = NSMenu(title: String(localized: "Multiple Cursors"))
        cursors.addItem(item(String(localized: "Add Next Occurrence"), #selector(EditorTextView.selectNextOccurrence(_:)), "d"))
        cursors.addItem(item(String(localized: "Select All Occurrences"), #selector(EditorTextView.selectAllOccurrences(_:)), "L"))
        cursors.addItem(item(String(localized: "Add Cursor Above"), #selector(EditorTextView.addCursorAbove(_:)),
                             String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), [.command, .option]))
        cursors.addItem(item(String(localized: "Add Cursor Below"), #selector(EditorTextView.addCursorBelow(_:)),
                             String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), [.command, .option]))
        cursors.addItem(item(String(localized: "Insert Number Sequence…"), #selector(EditorViewController.insertNumberSequence(_:))))
        cursors.addItem(.separator())
        let hint = item(String(localized: "⌥-click adds a cursor · ⌥-drag selects a column · Esc ends"), nil)
        hint.isEnabled = false
        cursors.addItem(hint)
        let cursorsItem = item(String(localized: "Multiple Cursors"), nil)
        cursorsItem.submenu = cursors
        menu.addItem(cursorsItem)

        let macros = NSMenu(title: String(localized: "Macros"))
        macros.addItem(item(String(localized: "Start Recording"), #selector(EditorViewController.toggleMacroRecording(_:)), "r", [.control, .shift]))
        macros.addItem(item(String(localized: "Play Macro"), #selector(EditorViewController.playMacro(_:)), "p", [.control, .shift]))
        macros.addItem(item(String(localized: "Run Macro Multiple Times…"), #selector(EditorViewController.runMacroMultipleTimes(_:))))
        macros.addItem(item(String(localized: "Save Macro…"), #selector(EditorViewController.saveMacro(_:))))
        macros.delegate = SavedMacrosMenu.shared
        let macrosItem = item(String(localized: "Macros"), nil)
        macrosItem.submenu = macros
        menu.addItem(macrosItem)
        return menu
    }

    private static func formatMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Format"))
        menu.addItem(FormatMenus.submenu("Language", FormatMenus.languageItems()))
        menu.addItem(FormatMenus.submenu("Line Endings", FormatMenus.lineEndingItems()))
        FormatMenus.encodingMenuItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(FormatMenus.submenu("Indentation", FormatMenus.indentationItems()))
        menu.addItem(item(String(localized: "Shift Right"), #selector(EditorTextView.shiftRight(_:)), "]"))
        menu.addItem(item(String(localized: "Shift Left"), #selector(EditorTextView.shiftLeft(_:)), "["))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Go to Line…"), #selector(EditorViewController.goToLine(_:)), "l"))
        return menu
    }

    private static func toolsMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Tools"))
        menu.addItem(item(String(localized: "Command Palette…"), #selector(WorkspaceWindowController.showCommandPalette(_:)), "k"))
        // ⇧⌘P still opens it (VS Code and Sublime habits), from an item that isn't shown.
        let classic = item(String(localized: "Command Palette…"), #selector(WorkspaceWindowController.showCommandPalette(_:)), "p", [.command, .shift])
        classic.isHidden = true
        classic.allowsKeyEquivalentWhenHidden = true
        menu.addItem(classic)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Compare…"), #selector(WorkspaceWindowController.compareTabs(_:)), "c", [.command, .option]))
        menu.addItem(item(String(localized: "Compare with Clipboard"), #selector(WorkspaceWindowController.compareWithClipboard(_:))))
        menu.addItem(item(String(localized: "Compare with Saved Version"), #selector(WorkspaceWindowController.compareWithSavedVersion(_:))))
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
        let menu = NSMenu(title: String(localized: "View"))
        menu.addItem(item(String(localized: "Hide Sidebar"), #selector(WorkspaceWindowController.toggleWorkspaceSidebar(_:)), "s", [.command, .control]))
        menu.addItem(item(String(localized: "Reveal in Sidebar"), #selector(WorkspaceWindowController.revealActiveInSidebar(_:)), "j", [.command, .shift]))
        menu.addItem(item(String(localized: "Filter Files…"), #selector(WorkspaceWindowController.focusSidebarFilter(_:)), "o", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Pin Tab"), #selector(WorkspaceWindowController.togglePinTab(_:)), "p", [.command, .option]))
        menu.addItem(item(String(localized: "Show Next Tab"), #selector(WorkspaceWindowController.selectNextTab(_:)), "\t", [.control]))
        menu.addItem(item(String(localized: "Show Previous Tab"), #selector(WorkspaceWindowController.selectPreviousTab(_:)), "\t", [.control, .shift]))
        let tabs = NSMenu(title: String(localized: "Go to Tab"))
        for number in 1...9 {
            let entry = item(number == 9 ? "Last Tab" : "Tab \(number)", #selector(WorkspaceWindowController.selectTabByNumber(_:)), "\(number)")
            entry.tag = number
            tabs.addItem(entry)
        }
        let tabsItem = item(String(localized: "Go to Tab"), nil)
        tabsItem.submenu = tabs
        menu.addItem(tabsItem)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Split Editor"), #selector(WorkspaceWindowController.toggleSplitEditor(_:)), "\\"))
        menu.addItem(item(String(localized: "Focus Other Side"), #selector(WorkspaceWindowController.focusOtherSide(_:)), "\\", [.command, .option]))
        menu.addItem(item(String(localized: "Swap Sides"), #selector(WorkspaceWindowController.swapSidesAction(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Markdown Preview"), #selector(EditorViewController.toggleMarkdownPreview(_:)), "m", [.command, .shift]))
        menu.addItem(.separator())
        let folding = NSMenu(title: String(localized: "Code Folding"))
        folding.addItem(item(String(localized: "Fold"), #selector(EditorViewController.foldAtCursor(_:)), "[", [.command, .option]))
        folding.addItem(item(String(localized: "Unfold"), #selector(EditorViewController.unfoldAtCursor(_:)), "]", [.command, .option]))
        folding.addItem(.separator())
        folding.addItem(item(String(localized: "Fold All"), #selector(EditorViewController.foldAll(_:)), "[", [.command, .option, .control]))
        folding.addItem(item(String(localized: "Unfold All"), #selector(EditorViewController.unfoldAll(_:)), "]", [.command, .option, .control]))
        menu.addItem(submenu(folding))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Word Wrap"), #selector(EditorViewController.toggleWordWrap(_:)), "z", [.command, .option]))   // ⌥⌘Z: plain ⌥Z types Ω
        menu.addItem(item(String(localized: "Show Invisibles"), #selector(EditorViewController.toggleInvisibles(_:)), "i", [.command, .option]))
        menu.addItem(item(String(localized: "Line Numbers"), #selector(EditorViewController.toggleLineNumbers(_:))))
        menu.addItem(item(String(localized: "Highlight Current Line"), #selector(EditorViewController.toggleCurrentLineHighlight(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Bigger"), #selector(EditorViewController.makeTextBigger(_:)), "+"))
        menu.addItem(item(String(localized: "Smaller"), #selector(EditorViewController.makeTextSmaller(_:)), "-"))
        menu.addItem(item(String(localized: "Actual Size"), #selector(EditorViewController.makeTextDefaultSize(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Hide Toolbar"), #selector(WorkspaceWindowController.toggleToolStrip(_:)), "t", [.command, .option]))
        menu.addItem(item(String(localized: "Customize Toolbar…"), #selector(WorkspaceWindowController.customizeToolStrip(_:))))
        let buttons = NSMenu(title: String(localized: "Toolbar Buttons"))
        buttons.delegate = ToolStripMenu.shared
        let buttonsItem = item(String(localized: "Toolbar Buttons"), nil)
        buttonsItem.submenu = buttons
        menu.addItem(buttonsItem)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Window"))
        menu.addItem(item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item(String(localized: "Zoom"), #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Move Tab to New Window"), #selector(WorkspaceWindowController.moveTabToNewWindow(_:))))
        menu.addItem(item(String(localized: "Merge All Windows"), #selector(WorkspaceWindowController.mergeAllWindows(_:))))
        menu.addItem(.separator())
        // The red close button hides the last window; this (or the Dock icon) brings it back.
        menu.addItem(item(String(localized: "Nimopad"), #selector(AppDelegate.showWorkspace(_:)), "0"))
        menu.addItem(item(String(localized: "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:))))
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


/// Lists the saved macros at the end of Edit ▸ Macros (rebuilt each time it opens).
@MainActor
final class SavedMacrosMenu: NSObject, NSMenuDelegate {
    static let shared = SavedMacrosMenu()
    static let savedTag = 4242

    func menuNeedsUpdate(_ menu: NSMenu) {
        while let last = menu.items.last, last.tag == Self.savedTag || last.isSeparatorItem { menu.removeItem(last) }
        let saved = MacroRecorder.shared.saved
        guard !saved.isEmpty else { return }
        let separator = NSMenuItem.separator()
        separator.tag = Self.savedTag
        menu.addItem(separator)
        for macro in saved {
            let item = NSMenuItem(title: macro.name, action: #selector(EditorViewController.playSavedMacro(_:)), keyEquivalent: "")
            item.representedObject = macro.name
            item.tag = Self.savedTag
            menu.addItem(item)
        }
    }
}
