import AppKit
import NimoCore

/// Menu items shared by the Format menu and the status bar.
/// Actions go to the active window's EditorWindowController via the responder chain.
@MainActor
enum FormatMenus {
    static func lineEndingItems() -> [NSMenuItem] {
        let titles: [LineEnding: String] = [.lf: "LF — macOS, Linux", .crlf: "CRLF — Windows", .cr: "CR — Classic Mac OS"]
        return LineEnding.allCases.enumerated().map { index, ending in
            let item = NSMenuItem(title: titles[ending]!, action: #selector(EditorWindowController.setLineEnding(_:)), keyEquivalent: "")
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
            submenu("Reopen with Encoding", encodingItems(action: #selector(EditorWindowController.reopenWithEncoding(_:)))),
            submenu("Convert to Encoding", encodingItems(action: #selector(EditorWindowController.convertToEncoding(_:)))),
            NSMenuItem(title: "Byte Order Mark", action: #selector(EditorWindowController.toggleByteOrderMark(_:)), keyEquivalent: ""),
        ]
    }

    static func indentationItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for (title, tag) in [("Indent Using Spaces", 0), ("Indent Using Tabs", 1)] {
            let item = NSMenuItem(title: title, action: #selector(EditorWindowController.setIndentStyle(_:)), keyEquivalent: "")
            item.tag = tag
            items.append(item)
        }
        items.append(.separator())
        for width in [2, 3, 4, 8] {
            let item = NSMenuItem(title: "Width: \(width)", action: #selector(EditorWindowController.setIndentWidth(_:)), keyEquivalent: "")
            item.tag = width
            items.append(item)
        }
        items.append(.separator())
        items.append(NSMenuItem(title: "Convert Indentation to Current Setting",
                                action: #selector(EditorWindowController.convertIndentation(_:)), keyEquivalent: ""))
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
