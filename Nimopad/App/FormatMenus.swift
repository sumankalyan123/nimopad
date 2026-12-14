import AppKit
import NimoCore

/// Menu items shared by the Format menu and the status bar.
/// Actions go to the active window's EditorViewController via the responder chain.
@MainActor
enum FormatMenus {
    static func lineEndingItems() -> [NSMenuItem] {
        let titles: [LineEnding: String] = [.lf: "LF — macOS, Linux", .crlf: "CRLF — Windows", .cr: "CR — Classic Mac OS"]
        return LineEnding.allCases.enumerated().map { index, ending in
            let item = NSMenuItem(title: titles[ending]!, action: #selector(EditorViewController.setLineEnding(_:)), keyEquivalent: "")
            item.tag = index
            return item
        }
    }

    static func encodingItems(action: Selector) -> [NSMenuItem] {
        TextEncoding.allCases.map { encoding in
            let item = NSMenuItem(title: encoding.label, action: action, keyEquivalent: "")
            item.representedObject = encoding.rawValue
            return item
        }
    }

    /// "Reopen with Encoding ▸", "Convert to Encoding ▸", "Byte Order Mark".
    static func encodingMenuItems() -> [NSMenuItem] {
        [
            submenu("Reopen with Encoding", encodingItems(action: #selector(EditorViewController.reopenWithEncoding(_:)))),
            submenu("Convert to Encoding", encodingItems(action: #selector(EditorViewController.convertToEncoding(_:)))),
            NSMenuItem(title: String(localized: "Byte Order Mark"), action: #selector(EditorViewController.toggleByteOrderMark(_:)), keyEquivalent: ""),
        ]
    }

    static func indentationItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for (title, tag) in [("Indent Using Spaces", 0), ("Indent Using Tabs", 1)] {
            let item = NSMenuItem(title: title, action: #selector(EditorViewController.setIndentStyle(_:)), keyEquivalent: "")
            item.tag = tag
            items.append(item)
        }
        items.append(.separator())
        for width in [2, 3, 4, 8] {
            let item = NSMenuItem(title: String(localized: "Width: \(width)"), action: #selector(EditorViewController.setIndentWidth(_:)), keyEquivalent: "")
            item.tag = width
            items.append(item)
        }
        items.append(.separator())
        items.append(NSMenuItem(title: String(localized: "Convert Indentation to Current Setting"),
                                action: #selector(EditorViewController.convertIndentation(_:)), keyEquivalent: ""))
        return items
    }

    /// "Auto Detect" + every language.
    static func languageItems() -> [NSMenuItem] {
        let auto = NSMenuItem(title: String(localized: "Auto Detect"), action: #selector(EditorViewController.setLanguage(_:)), keyEquivalent: "")
        auto.tag = -1
        var items = [auto, .separator()]
        for (index, language) in Language.all.enumerated() {
            let item = NSMenuItem(title: language.name, action: #selector(EditorViewController.setLanguage(_:)), keyEquivalent: "")
            item.tag = index
            items.append(item)
        }
        return items
    }

    static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
