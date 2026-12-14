import AppKit
import NimoCore

/// Searches kept for later: ones you saved by name, and the recent ones. Used by the find
/// bar and Find in Files (the bookmark menu next to the search field).
@MainActor
enum SavedSearches {
    private static let savedKey = "savedSearches"
    private static let recentKey = "recentSearches"

    static var saved: [SavedSearch] {
        get { load(savedKey) }
        set { store(newValue.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, savedKey) }
    }

    static var recent: [SavedSearch] {
        get { load(recentKey) }
        set { store(newValue, recentKey) }
    }

    /// Remembers a search that was used (Find Next, Replace, Find in Files).
    static func used(_ search: SavedSearch) {
        recent = SavedSearch.recents(recent, adding: search)
    }

    static func save(_ search: SavedSearch, as name: String) {
        var named = search
        named.name = name
        saved = saved.filter { $0.name != name } + [named]
    }

    static func delete(named name: String) {
        saved = saved.filter { $0.name != name }
    }

    private static func load(_ key: String) -> [SavedSearch] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SavedSearch].self, from: data)) ?? []
    }

    private static func store(_ list: [SavedSearch], _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    // MARK: Menu

    /// The bookmark button's menu: Save Search…, the saved searches, the recent ones, and
    /// Delete. `current` is what's in the fields now; `apply` puts a search into them.
    static func menu(current: @escaping @MainActor () -> SavedSearch?, apply: @escaping @MainActor (SavedSearch) -> Void,
                     window: @escaping @MainActor () -> NSWindow?) -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")   // a pull-down button shows its first item as its face
        header.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: String(localized: "Saved searches"))
        menu.addItem(header)
        menu.addItem(ClosureMenuItem(title: String(localized: "Save Search…")) {
            guard let search = current(), !search.query.isEmpty else { NSSound.beep(); return }
            askName(for: search, in: window())
        })
        func add(_ title: String, _ list: [SavedSearch], label: (SavedSearch) -> String) {
            guard !list.isEmpty else { return }
            menu.addItem(.separator())
            let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            for search in list {
                let item = ClosureMenuItem(title: label(search)) { apply(search) }
                item.toolTip = describe(search)
                menu.addItem(item)
            }
        }
        add(String(localized: "Saved"), saved) { $0.name }
        add(String(localized: "Recent"), recent) { describe($0) }
        if !saved.isEmpty {
            menu.addItem(.separator())
            let deleteItem = NSMenuItem(title: String(localized: "Delete Saved Search"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for search in saved { submenu.addItem(ClosureMenuItem(title: search.name) { delete(named: search.name) }) }
            deleteItem.submenu = submenu
            menu.addItem(deleteItem)
        }
        return menu
    }

    /// "find → replace (.* Aa W)" for menus and tooltips.
    static func describe(_ search: SavedSearch) -> String {
        var text = search.query
        if !search.replacement.isEmpty { text += " → " + search.replacement }
        let flags = [search.options.regex ? ".*" : nil, search.options.caseSensitive ? "Aa" : nil, search.options.wholeWord ? "W" : nil]
            .compactMap { $0 }
        if !flags.isEmpty { text += "  (" + flags.joined(separator: " ") + ")" }
        return text.count > 80 ? String(text.prefix(80)) + "…" : text
    }

    private static func askName(for search: SavedSearch, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Search")
        alert.informativeText = describe(search)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = String(localized: "Name")
        field.stringValue = search.query.count <= 40 ? search.query : ""
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { save(search, as: name) }
        }
        if let window {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { finish(response) } }
        } else {
            finish(alert.runModal())
        }
    }

    /// The bookmark pull-down button (its menu is rebuilt each time it opens).
    static func button(current: @escaping @MainActor () -> SavedSearch?, apply: @escaping @MainActor (SavedSearch) -> Void,
                       window: @escaping @MainActor () -> NSWindow?) -> NSPopUpButton {
        let button = SavedSearchButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = true
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.toolTip = String(localized: "Saved and recent searches")
        button.setAccessibilityLabel(String(localized: "Saved searches"))
        button.rebuild = { [weak button] in
            button?.menu = menu(current: current, apply: apply, window: window)
        }
        button.rebuild?()
        return button
    }
}

/// Rebuilds its menu just before it opens, so new saved and recent searches show.
final class SavedSearchButton: NSPopUpButton {
    var rebuild: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        rebuild?()
        super.mouseDown(with: event)
    }
}
