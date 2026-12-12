import AppKit

/// Small coloured SF Symbol for a file, by type — used in the sidebar and on tabs, so
/// Python, SQL, JSON… are recognisable at a glance.
@MainActor
enum FileIcon {
    static func image(for url: URL?, isDirectory: Bool = false, size: CGFloat = 13) -> NSImage? {
        let (symbol, color) = style(for: url, isDirectory: isDirectory)
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    static func style(for url: URL?, isDirectory: Bool) -> (String, NSColor) {
        if isDirectory { return ("folder.fill", NSColor(srgbHex: 0x4A9FD8)) }
        guard let url else { return ("doc.text", .secondaryLabelColor) }
        let name = url.lastPathComponent.lowercased()
        switch name {
        case "dockerfile", "containerfile": return ("shippingbox", NSColor(srgbHex: 0x2496ED))
        case "makefile", "gnumakefile": return ("hammer", NSColor(srgbHex: 0x8A919D))
        case ".gitignore", ".gitattributes", ".gitconfig": return ("arrow.triangle.branch", NSColor(srgbHex: 0xE5533D))
        case "package.json": return ("shippingbox.fill", NSColor(srgbHex: 0xCB3837))
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "swift": return ("swift", NSColor(srgbHex: 0xF05138))
        case "py", "pyw", "pyi": return ("chevron.left.forwardslash.chevron.right", NSColor(srgbHex: 0x3776AB))
        case "js", "mjs", "cjs", "jsx": return ("curlybraces", NSColor(srgbHex: 0xD9A400))
        case "ts", "tsx", "mts", "cts": return ("curlybraces", NSColor(srgbHex: 0x3178C6))
        case "json", "jsonc", "json5": return ("curlybraces.square", NSColor(srgbHex: 0xC08A00))
        case "md", "markdown", "mdx": return ("doc.richtext", NSColor(srgbHex: 0x5B7FD6))
        case "sql", "psql", "mysql": return ("cylinder.split.1x2", NSColor(srgbHex: 0x0B9C87))
        case "html", "htm", "vue", "svelte": return ("chevron.left.slash.chevron.right", NSColor(srgbHex: 0xE34C26))
        case "css", "scss", "sass", "less": return ("paintbrush.pointed", NSColor(srgbHex: 0x7B61FF))
        case "xml", "plist", "svg", "xcodeproj", "pbxproj": return ("chevron.left.slash.chevron.right", NSColor(srgbHex: 0x8A5A00))
        case "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "properties": return ("gearshape", NSColor(srgbHex: 0x8A919D))
        case "sh", "bash", "zsh", "fish", "command", "ps1": return ("terminal", NSColor(srgbHex: 0x2E9E4F))
        case "go": return ("chevron.left.forwardslash.chevron.right", NSColor(srgbHex: 0x00ADD8))
        case "rs": return ("gearshape.2", NSColor(srgbHex: 0xCE422B))
        case "c", "h", "cpp", "cc", "hpp", "m", "mm": return ("c.square", NSColor(srgbHex: 0x5C6BC0))
        case "java", "kt", "kts", "dart", "cs": return ("cup.and.saucer", NSColor(srgbHex: 0xE76F00))
        case "rb", "php", "lua", "r": return ("chevron.left.forwardslash.chevron.right", NSColor(srgbHex: 0xA63A8C))
        case "log", "out": return ("list.bullet.rectangle", NSColor(srgbHex: 0x8A919D))
        case "diff", "patch": return ("plusminus", NSColor(srgbHex: 0x2E7D32))
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "ico", "icns": return ("photo", NSColor(srgbHex: 0xA05CD6))
        case "pdf": return ("doc.richtext.fill", NSColor(srgbHex: 0xD93025))
        case "zip", "gz", "tar", "dmg", "7z": return ("archivebox", NSColor(srgbHex: 0x8A919D))
        case "txt", "text", "": return ("doc.text", NSColor(srgbHex: 0x8A919D))
        default: return ("doc", NSColor(srgbHex: 0x8A919D))
        }
    }
}
