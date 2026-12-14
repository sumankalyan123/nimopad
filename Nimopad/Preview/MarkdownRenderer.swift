import AppKit
import Foundation

/// Turns Markdown into styled text for the preview pane. Parsing is Apple's own
/// CommonMark/GFM parser (`AttributedString(markdown:)`, built into macOS) — no web view,
/// no network, no third-party code. This type only applies Nimopad's styling.
@MainActor
enum MarkdownRenderer {
    static let clickableSchemes: Set<String> = ["http", "https", "mailto"]

    struct Style {
        var baseSize: CGFloat = 15
        var text: NSColor = .labelColor
        var secondary: NSColor = .secondaryLabelColor
        var accent: NSColor = .linkColor
        var codeBackground: NSColor = NSColor.labelColor.withAlphaComponent(0.06)
        var codeText: NSColor = .labelColor
    }

    static func render(_ markdown: String, style: Style = Style()) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return NSAttributedString(string: markdown, attributes: [.font: NSFont.systemFont(ofSize: style.baseSize),
                                                                    .foregroundColor: style.text])
        }

        let output = NSMutableAttributedString()
        var lastBlock: Int?
        var lastRow: Int?
        var lastListItem: Int?

        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity

            // A new block starts: separate it from the previous one.
            if let block, block != lastBlock {
                let row = components.first { if case .tableRow = $0.kind { return true }; if case .tableHeaderRow = $0.kind { return true }; return false }
                if lastBlock != nil {
                    // Separators carry the new block's paragraph style but never a
                    // background (else a code block's tint bleeds onto the line above).
                    var separator = attributes(for: components, inline: nil, style: style)
                    separator[.backgroundColor] = nil
                    if let paragraph = separator[.paragraphStyle] as? NSParagraphStyle, !paragraph.textBlocks.isEmpty,
                       let plain = paragraph.mutableCopy() as? NSMutableParagraphStyle {
                        plain.textBlocks = []           // the code panel starts with the code, not the line before
                        separator[.paragraphStyle] = plain
                    }
                    let isSameRow = row != nil && row?.identity == lastRow
                    output.append(NSAttributedString(string: isSameRow ? "\t" : "\n", attributes: separator))
                }
                lastRow = row?.identity
                // First paragraph of a list item gets its bullet or number.
                if let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }),
                   item.identity != lastListItem {
                    lastListItem = item.identity
                    output.append(NSAttributedString(string: listMarker(for: components),
                                                     attributes: attributes(for: components, inline: nil, style: style)
                                                        .merging([.foregroundColor: style.secondary]) { $1 }))
                }
                if components.contains(where: { if case .thematicBreak = $0.kind { return true }; return false }) {
                    output.append(NSAttributedString(string: "────────────────────", attributes: [.foregroundColor: style.secondary]))
                }
                lastBlock = block
            }

            var attrs = attributes(for: components, inline: run.inlinePresentationIntent, style: style)
            if let link = run.link {
                // Only web and email links open; a document can't make a click launch other
                // apps' link schemes or open local files.
                if let scheme = link.scheme?.lowercased(), Self.clickableSchemes.contains(scheme) {
                    attrs[.link] = link
                }
                attrs[.foregroundColor] = style.accent
            }
            if let image = run.imageURL {
                output.append(NSAttributedString(string: "🖼 " + (text.isEmpty ? image.lastPathComponent : text), attributes: attrs))
                continue
            }
            // Code blocks keep their own line breaks; drop the final one (we add separators).
            let isCode = components.contains { if case .codeBlock = $0.kind { return true }; return false }
            output.append(NSAttributedString(string: isCode && text.hasSuffix("\n") ? String(text.dropLast()) : text, attributes: attrs))
        }
        return output
    }

    private static func listMarker(for components: [PresentationIntent.IntentType]) -> String {
        guard let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }) else { return "" }
        let ordered = components.contains { if case .orderedList = $0.kind { return true }; return false }
        if case .listItem(let ordinal) = item.kind, ordered { return "\(ordinal).\t" }
        return "•\t"
    }

    /// The panel behind code blocks: the code background, with room around the code.
    private static func codeBlock(_ style: Style) -> NSTextBlock {
        let block = NSTextBlock()
        block.backgroundColor = style.codeBackground
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxY)
        return block
    }

    private static func attributes(for components: [PresentationIntent.IntentType], inline: InlinePresentationIntent?,
                                    style: Style) -> [NSAttributedString.Key: Any] {
        var size = style.baseSize
        var weight = NSFont.Weight.regular
        var monospaced = false
        var color = style.text
        var background: NSColor?
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = style.baseSize * 0.6
        paragraph.lineHeightMultiple = 1.25

        let listDepth = components.filter { if case .listItem = $0.kind { return true }; return false }.count
        let quoteDepth = components.filter { if case .blockQuote = $0.kind { return true }; return false }.count

        for component in components {
            switch component.kind {
            case .header(let level):
                size = style.baseSize * [2.0, 1.6, 1.3, 1.15, 1.05, 1.0][min(max(level, 1), 6) - 1]
                weight = level <= 2 ? .bold : .semibold
                paragraph.paragraphSpacingBefore = size * 0.5
                paragraph.lineHeightMultiple = 1.1
            case .codeBlock:
                monospaced = true
                size = style.baseSize * 0.9
                color = style.codeText
                paragraph.lineHeightMultiple = 1.15
                paragraph.paragraphSpacingBefore = style.baseSize * 0.4
                // One full-width panel behind the whole block (not just behind the letters).
                paragraph.textBlocks = [codeBlock(style)]
            case .tableHeaderRow:
                weight = .semibold
            case .table:
                paragraph.tabStops = (1...8).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 150) }
                paragraph.paragraphSpacing = 2
            default:
                break
            }
        }
        if listDepth > 0 {
            let indent = CGFloat(listDepth) * 22
            paragraph.headIndent = indent
            paragraph.firstLineHeadIndent = indent - 18
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            paragraph.paragraphSpacing = style.baseSize * 0.25
        }
        if quoteDepth > 0 {
            paragraph.headIndent += CGFloat(quoteDepth) * 16
            paragraph.firstLineHeadIndent += CGFloat(quoteDepth) * 16
            color = style.secondary
        }

        if let inline {
            if inline.contains(.stronglyEmphasized) { weight = .bold }
            if inline.contains(.code) { monospaced = true; background = style.codeBackground }
        }
        var font = monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                              : NSFont.systemFont(ofSize: size, weight: weight)
        if let inline, inline.contains(.emphasized) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if let background { result[.backgroundColor] = background }
        if let inline, inline.contains(.strikethrough) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }
}
