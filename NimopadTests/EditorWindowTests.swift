import AppKit
import NimoCore
import XCTest
@testable import Nimopad

/// Integration tests: build a real editor window, type into it, and check what the user
/// would see. These catch layout bugs (like an invisible text view) without a screenshot.
@MainActor
final class EditorWindowTests: XCTestCase {
    private var document: TextDocument!
    private var controller: EditorViewController!

    override func setUp() async throws {
        document = TextDocument()
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        controller = document.editor!
        controller.view.window?.layoutIfNeeded()
        controller.view.window?.displayIfNeeded()
    }

    override func tearDown() async throws {
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    private var textView: EditorTextView { controller.textView }

    private func type(_ text: String) {
        for char in text {
            if char == "\n" { textView.insertNewline(nil) } else { textView.insertText(String(char), replacementRange: textView.selectedRange()) }
        }
    }

    // MARK: Layout — what the user sees

    func testTextViewFillsTheWindow() throws {
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        XCTAssertGreaterThan(scrollView.frame.width, 400, "scroll view has a real width")
        XCTAssertGreaterThan(scrollView.frame.height, 200, "scroll view has a real height")
        XCTAssertGreaterThan(textView.frame.width, 300, "text view has a real width")
        XCTAssertGreaterThan(textView.textContainer?.size.width ?? 0, 300, "text wraps at the window width")
    }

    func testLineNumberGutterIsVisible() throws {
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        XCTAssertTrue(scrollView.rulersVisible)
        let gutter = try XCTUnwrap(scrollView.verticalRulerView)
        XCTAssertGreaterThan(gutter.frame.width, 20)
        XCTAssertGreaterThan(gutter.frame.height, 200)
    }

    func testTypedTextIsLaidOutOnScreen() throws {
        type("hello world")
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let container = try XCTUnwrap(textView.textContainer)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        XCTAssertGreaterThan(used.width, 40, "text occupies horizontal space")
        XCTAssertGreaterThan(used.height, 10)
        XCTAssertEqual(used.minY, 0, accuracy: 1, "first line starts at the top")
        XCTAssertTrue(textView.visibleRect.intersects(used.offsetBy(dx: textView.textContainerOrigin.x,
                                                                    dy: textView.textContainerOrigin.y)))
    }

    func testLineNumbersLineUpWithText() throws {
        type("first\nsecond\nthird")
        let gutter = try XCTUnwrap(textView.enclosingScrollView?.verticalRulerView as? LineNumberGutter)
        gutter.display()   // draw now, recording where each number went
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        for line in 1...3 {
            let start = try XCTUnwrap(controller.textDocumentForTesting?.lineIndex.startOffset(ofLine: line))
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
            let textMid = textView.convert(NSPoint(x: 0, y: fragment.midY + textView.textContainerOrigin.y), to: nil).y
            let labelY = try XCTUnwrap(gutter.lastDrawnLabels[line], "line \(line) number was drawn")
            let labelMid = gutter.convert(NSPoint(x: 0, y: labelY), to: nil).y
            XCTAssertEqual(labelMid, textMid, accuracy: 2, "line \(line) number is level with its text")
        }
    }

    func testEmptyDocumentHasAFirstLineRect() throws {
        let layoutManager = try XCTUnwrap(textView.layoutManager as? EditorLayoutManager)
        XCTAssertGreaterThan(layoutManager.emptyLastLineRect().height, 10)
    }

    func testWordWrapToggleKeepsTextVisible() throws {
        type("a line of text")
        let original = EditorSettings.wrapLines
        defer { EditorSettings.wrapLines = original }
        EditorSettings.wrapLines = false
        XCTAssertGreaterThan(textView.frame.width, 300)
        EditorSettings.wrapLines = true
        XCTAssertGreaterThan(textView.frame.width, 300)
        XCTAssertGreaterThan(textView.textContainer?.size.width ?? 0, 300)
    }

    /// Regression test: on macOS 26+, a scroll view background becomes a glass layer that
    /// is composited ON TOP of the text and line numbers, leaving a blank white window.
    func testNothingCoversTheText() throws {
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        func coveringViews(in view: NSView) -> [NSView] {
            view.subviews.flatMap { sub -> [NSView] in
                let isGlass = sub is NSVisualEffectView || String(describing: Swift.type(of: sub)).contains("ContentBackground")
                let visible = !sub.isHidden && sub.alphaValue > 0 && sub.frame.width > 0 && sub.frame.height > 0
                return (isGlass && visible ? [sub] : []) + coveringViews(in: sub)
            }
        }
        XCTAssertEqual(coveringViews(in: scrollView).map { String(describing: Swift.type(of: $0)) }, [],
                       "no glass/background layer may sit over the editor")
    }

    /// Regression test: custom-drawn views must clip to their bounds. AppKit (macOS 14+) can
    /// pass a window-sized dirty rect; an unclipped gutter then painted white over all text.
    func testCustomViewsClipTheirDrawing() throws {
        let gutter = try XCTUnwrap(textView.enclosingScrollView?.verticalRulerView)
        XCTAssertTrue(gutter.clipsToBounds, "line-number gutter clips its drawing")
        let statusBar = WorkspaceWindowController.shared.content.statusBar
        XCTAssertTrue(statusBar.clipsToBounds, "status bar clips its drawing")
    }

    /// Renders the text view (same drawing code as on screen) and checks that text is painted.
    /// The PNG is saved in the app's sandbox temp folder for a human to look at.
    func testTextIsPainted() throws {
        type("Hello Nimopad\nfunc greet() {\n    print(\"hi\")\n}\n")
        textView.scroll(.zero)
        let area = NSRect(x: 0, y: 0, width: 400, height: 120)
        let rep = try XCTUnwrap(textView.bitmapImageRepForCachingDisplay(in: area))
        textView.cacheDisplay(in: area, to: rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-editor-snapshot.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)

        var darkPixels = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent < 0.4 { darkPixels += 1 }
            }
        }
        // 200 at Retina (2×); a 1× screen, like the CI machine's, has a quarter of the pixels.
        let scale = Double(rep.pixelsWide) / area.width
        XCTAssertGreaterThan(Double(darkPixels), 50 * scale * scale, "typed text is visibly drawn")
    }

    // MARK: Editing behaviour (test plan T-E02)

    func testReturnKeepsIndentation() {
        type("    indented")
        textView.insertNewline(nil)
        XCTAssertEqual(textView.string, "    indented\n    ")
    }

    func testBracketsAutoCloseAndReturnOpensBlock() {
        document.indentation = .init(usesTabs: false, width: 2)
        type("f {")
        XCTAssertEqual(textView.string, "f {}")
        textView.insertNewline(nil)
        XCTAssertEqual(textView.string, "f {\n  \n}")
        XCTAssertEqual(textView.selectedRange().location, 6, "cursor on the indented middle line")
    }

    func testTypingClosingBracketStepsOver() {
        type("(")
        type(")")
        XCTAssertEqual(textView.string, "()", "no doubled )")
    }

    func testBackspaceDeletesEmptyPair() {
        type("[")
        textView.deleteBackward(nil)
        XCTAssertEqual(textView.string, "")
    }

    func testTabIndentsSelectedLinesAndShiftTabOutdents() {
        document.indentation = .init(usesTabs: false, width: 4)
        textView.string = "a\nb\nc"
        textView.setSelectedRange(NSRange(location: 0, length: 5))
        textView.insertTab(nil)
        XCTAssertEqual(textView.string, "    a\n    b\n    c")
        textView.insertBacktab(nil)
        XCTAssertEqual(textView.string, "a\nb\nc")
    }

    func testNewlineUsesDocumentLineEnding() {
        document.lineEnding = .crlf
        type("x")
        textView.insertNewline(nil)
        XCTAssertEqual(textView.string, "x\r\n")
    }

    func testLineIndexFollowsEdits() {
        type("one\ntwo\nthree")
        XCTAssertEqual(document.lineIndex.lineCount, 3)
        XCTAssertEqual(document.lineIndex, LineIndex(textView.string))
    }
}
