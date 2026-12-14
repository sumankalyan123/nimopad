import AppKit

/// Small icon for a file, by type — used in the sidebar, on tabs and in Find in Files, so
/// Python, SQL, JSON… are recognisable at a glance.
///
/// Programming languages get a tiny coloured letter badge ("PY", "TS", "MD"…); everything
/// else gets an SF Symbol in a muted colour. Folders are a calm slate, so the names (not the
/// icons) are what stand out.
@MainActor
enum FileIcon {
    enum Style: Equatable {
        case symbol(String)
        case badge(String)
    }

    /// Folders a project rarely needs to open (build output, dependencies). Shown dimmed.
    static let quietFolderNames: Set<String> = [
        "build", ".build", "DerivedData", "node_modules", "Pods", "dist", "out", "target", ".next",
        "__pycache__", ".venv", "venv", "coverage", ".gradle", ".idea", ".vscode", "vendor",
    ]

    static func image(for url: URL?, isDirectory: Bool = false, size: CGFloat = 13) -> NSImage? {
        let (style, color) = style(for: url, isDirectory: isDirectory)
        switch style {
        case .symbol(let name):
            // Cached: making a symbol image is slow, and the tab bar and sidebar ask for
            // the same few hundreds of times when many tabs are open.
            let key = "\(name)|\(color.description)|\(size)"
            if let cached = symbolCache[key] { return cached }
            let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(.init(paletteColors: [color]))
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
            symbolCache[key] = image
            return image
        case .badge(let text):
            return badge(text, color: color, size: size)
        }
    }

    private static var badgeCache: [String: NSImage] = [:]
    private static var symbolCache: [String: NSImage] = [:]

    /// A rounded tile with one to three letters, drawn for both light and dark.
    static func badge(_ text: String, color: NSColor, size: CGFloat) -> NSImage {
        let key = "\(text)|\(color.description)|\(size)"
        if let cached = badgeCache[key] { return cached }
        let side = (size * 1.2).rounded()
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let dark = NSAppearance.currentDrawing().isDark
            let tile = rect.insetBy(dx: side * 0.06, dy: side * 0.14)
            let path = NSBezierPath(roundedRect: tile, xRadius: side * 0.2, yRadius: side * 0.2)
            color.withAlphaComponent(dark ? 0.22 : 0.14).setFill()
            path.fill()
            let points = side * (text.count >= 3 ? 0.36 : text.count == 2 ? 0.44 : 0.56)
            let font = NSFont.systemFont(ofSize: points, weight: .heavy).rounded
            let ink = dark ? color.blended(withFraction: 0.25, of: .white) ?? color : color.blended(withFraction: 0.1, of: .black) ?? color
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .kern: text.count >= 3 ? -0.2 : 0]
            let label = NSAttributedString(string: text, attributes: attributes)
            let bounds = label.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin, .usesFontLeading])
            let origin = NSPoint(x: tile.midX - bounds.width / 2,
                                 y: tile.midY - (font.ascender + font.descender) / 2 + font.descender)
            label.draw(at: origin)
            return true
        }
        image.accessibilityDescription = text
        badgeCache[key] = image
        return image
    }

    static func style(for url: URL?, isDirectory: Bool) -> (Style, NSColor) {
        if isDirectory {
            return (.symbol("folder.fill"), NSColor(name: nil) { $0.isDark ? NSColor(srgbHex: 0x7F8EA3) : NSColor(srgbHex: 0x8C9AAE) })
        }
        guard let url else { return (.symbol("doc.text"), .secondaryLabelColor) }
        let gray = NSColor(srgbHex: 0x8A919D)
        let name = url.lastPathComponent.lowercased()
        switch name {
        case "dockerfile", "containerfile": return (.symbol("shippingbox"), NSColor(srgbHex: 0x2496ED))
        case "makefile", "gnumakefile": return (.symbol("hammer"), gray)
        case ".gitignore", ".gitattributes", ".gitconfig", ".gitmodules": return (.symbol("arrow.triangle.branch"), NSColor(srgbHex: 0xE5533D))
        case "package.json": return (.symbol("shippingbox.fill"), NSColor(srgbHex: 0xCB3837))
        case "license", "license.md", "license.txt", "copying": return (.symbol("checkmark.seal"), NSColor(srgbHex: 0xC9A227))
        case "readme", "readme.md", "readme.txt", "readme.markdown": return (.symbol("book.closed"), NSColor(srgbHex: 0x5B7FD6))
        case "package.swift": return (.symbol("swift"), NSColor(srgbHex: 0xF05138))
        default: break
        }
        if name.hasPrefix(".env") { return (.symbol("key"), NSColor(srgbHex: 0xC9A227)) }
        switch url.pathExtension.lowercased() {
        case "swift": return (.symbol("swift"), NSColor(srgbHex: 0xF05138))
        case "py", "pyw", "pyi": return (.badge("PY"), NSColor(srgbHex: 0x3776AB))
        case "ipynb": return (.badge("NB"), NSColor(srgbHex: 0xF37626))
        case "js", "mjs", "cjs": return (.badge("JS"), NSColor(srgbHex: 0xC9A000))
        case "ts", "mts", "cts": return (.badge("TS"), NSColor(srgbHex: 0x3178C6))
        case "jsx", "tsx": return (.symbol("atom"), NSColor(srgbHex: 0x149ECA))
        case "json", "jsonc", "json5": return (.symbol("curlybraces"), NSColor(srgbHex: 0xC08A00))
        case "md", "markdown", "mdx": return (.badge("MD"), NSColor(srgbHex: 0x5B7FD6))
        case "sql", "psql", "mysql": return (.symbol("cylinder.split.1x2"), NSColor(srgbHex: 0x0B9C87))
        case "html", "htm": return (.symbol("chevron.left.slash.chevron.right"), NSColor(srgbHex: 0xE34C26))
        case "vue": return (.badge("V"), NSColor(srgbHex: 0x41B883))
        case "svelte": return (.badge("S"), NSColor(srgbHex: 0xFF3E00))
        case "css", "scss", "sass", "less": return (.badge("#"), NSColor(srgbHex: 0x7B61FF))
        case "xml", "plist", "xib", "storyboard", "pbxproj", "xcodeproj": return (.symbol("chevron.left.slash.chevron.right"), NSColor(srgbHex: 0xA2701F))
        case "svg": return (.symbol("scribble"), NSColor(srgbHex: 0xE5A000))
        case "yaml", "yml": return (.badge("Y"), NSColor(srgbHex: 0xCB4B6F))
        case "toml", "ini", "cfg", "conf", "properties", "editorconfig": return (.symbol("gearshape"), gray)
        case "env": return (.symbol("key"), NSColor(srgbHex: 0xC9A227))
        case "sh", "bash", "zsh", "fish", "command", "ps1", "bat", "cmd": return (.symbol("terminal"), NSColor(srgbHex: 0x2E9E4F))
        case "go": return (.badge("GO"), NSColor(srgbHex: 0x00ADD8))
        case "rs": return (.badge("RS"), NSColor(srgbHex: 0xCE422B))
        case "c": return (.badge("C"), NSColor(srgbHex: 0x5C6BC0))
        case "h", "hpp", "hh": return (.badge("H"), NSColor(srgbHex: 0x8E6CC3))
        case "cpp", "cc", "cxx": return (.badge("C++"), NSColor(srgbHex: 0x00599C))
        case "m", "mm": return (.badge("M"), NSColor(srgbHex: 0x438EFF))
        case "cs": return (.badge("C#"), NSColor(srgbHex: 0x7F3FBF))
        case "java": return (.symbol("cup.and.saucer"), NSColor(srgbHex: 0xE76F00))
        case "kt", "kts": return (.badge("KT"), NSColor(srgbHex: 0x7F52FF))
        case "dart": return (.badge("DT"), NSColor(srgbHex: 0x0175C2))
        case "rb": return (.badge("RB"), NSColor(srgbHex: 0xCC342D))
        case "php": return (.badge("PHP"), NSColor(srgbHex: 0x777BB4))
        case "lua": return (.badge("LU"), NSColor(srgbHex: 0x2C2D72))
        case "r": return (.badge("R"), NSColor(srgbHex: 0x276DC3))
        case "pl", "pm": return (.badge("PL"), NSColor(srgbHex: 0x39457E))
        case "ex", "exs": return (.badge("EX"), NSColor(srgbHex: 0x6E4A7E))
        case "hs": return (.badge("HS"), NSColor(srgbHex: 0x5E5086))
        case "scala": return (.badge("SC"), NSColor(srgbHex: 0xDC322F))
        case "gradle", "groovy": return (.badge("GR"), NSColor(srgbHex: 0x4298B8))
        case "tex": return (.badge("TX"), NSColor(srgbHex: 0x3D6117))
        case "csv", "tsv": return (.symbol("tablecells"), NSColor(srgbHex: 0x2E9E4F))
        case "log", "out": return (.symbol("list.bullet.rectangle"), gray)
        case "diff", "patch": return (.symbol("plusminus"), NSColor(srgbHex: 0x2E7D32))
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "ico", "icns", "bmp", "tiff": return (.symbol("photo"), NSColor(srgbHex: 0xA05CD6))
        case "pdf": return (.symbol("doc.richtext.fill"), NSColor(srgbHex: 0xD93025))
        case "zip", "gz", "tar", "dmg", "7z", "rar", "xz", "bz2": return (.symbol("archivebox"), gray)
        case "lock", "resolved": return (.symbol("lock"), gray)
        case "txt", "text", "": return (.symbol("doc.plaintext"), gray)
        default: return (.symbol("doc"), gray)
        }
    }
}

private extension NSFont {
    /// The SF Rounded version of a system font (falls back to the font itself).
    var rounded: NSFont {
        guard let descriptor = fontDescriptor.withDesign(.rounded) else { return self }
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
