import AppKit
import XCTest
@testable import Nimopad

/// Pictures open in a read-only viewer; SVG opens as code with the picture as its preview.
@MainActor
final class ImageViewerTests: XCTestCase {
    private var folder: URL!
    private var workspace: WorkspaceWindowController { .shared }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        workspace.showWindow(nil)
    }

    override func tearDown() async throws {
        workspace.performTabUpdates {
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.updateChangeCount(.changeCleared)
                document.close()
            }
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// A `width` × `height` PNG: a see-through background with a teal square in the middle.
    static func pngData(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.systemTeal.setFill()
        NSRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func openPicture(_ name: String, width: Int = 40, height: Int = 30) throws -> TextDocument {
        try Self.pngData(width: width, height: height).write(to: url(name))
        return try XCTUnwrap(workspace.openFile(url(name), reportErrors: false))
    }

    func testPNGOpensInTheImageViewer() throws {
        let document = try openPicture("logo.png")
        XCTAssertTrue(document.isImage)
        XCTAssertFalse(document.isTextTab)
        let viewer = try XCTUnwrap(document.editor?.imageViewer)
        XCTAssertEqual(viewer.file.dimensions, "40 × 30")
        XCTAssertTrue(viewer.infoLabel.stringValue.hasPrefix("PNG image · 40 × 30"), viewer.infoLabel.stringValue)
        XCTAssertEqual(document.textStorage.length, 0, "a picture is never loaded as text")
        XCTAssertTrue(document.editor?.focusView === viewer)
        XCTAssertEqual(workspace.content.statusBar.positionLabel.stringValue, "40 × 30 pixels")
        XCTAssertFalse(workspace.content.statusBar.showsTextControls, "no encoding or line endings for a picture")
    }

    func testStatusBarGetsItsTextControlsBackForATextTab() throws {
        _ = try openPicture("logo.png")
        try "hello".write(to: url("notes.txt"), atomically: true, encoding: .utf8)
        _ = try XCTUnwrap(workspace.openFile(url("notes.txt")))
        XCTAssertTrue(workspace.content.statusBar.showsTextControls)
        XCTAssertTrue(workspace.content.statusBar.positionLabel.stringValue.hasPrefix("Ln "))
    }

    func testAPictureIsReadOnly() async throws {
        let document = try openPicture("logo.png")
        let before = try Data(contentsOf: url("logo.png"))
        let error: Error? = await withCheckedContinuation { done in
            document.save(to: url("logo.png"), ofType: TextDocument.typeName, for: .saveOperation) { done.resume(returning: $0) }
        }
        XCTAssertNotNil(error, "saving a picture is refused")
        XCTAssertEqual(try Data(contentsOf: url("logo.png")), before, "the file is untouched")
        let save = NSMenuItem(title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        XCTAssertFalse(document.validateUserInterfaceItem(save))
        for action in [#selector(WorkspaceWindowController.togglePrivateTab(_:)), #selector(WorkspaceWindowController.showVersionHistory(_:)),
                       #selector(WorkspaceWindowController.compareTabs(_:))] {
            XCTAssertFalse(workspace.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: "")), "\(action)")
        }
        let editor = try XCTUnwrap(document.editor)
        XCTAssertFalse(editor.validateMenuItem(NSMenuItem(title: "", action: #selector(EditorViewController.goToLine(_:)), keyEquivalent: "")))
    }

    func testZoomKeysZoomThePictureNotTheText() throws {
        let document = try openPicture("logo.png", width: 400, height: 300)
        let editor = try XCTUnwrap(document.editor)
        let scroll = try XCTUnwrap(editor.imageViewer?.scrollView)
        let fontSize = EditorSettings.fontSize
        editor.makeTextDefaultSize(nil)
        XCTAssertEqual(scroll.zoom, 1, accuracy: 0.001)
        XCTAssertFalse(scroll.isFitting)
        editor.makeTextBigger(nil)
        XCTAssertEqual(scroll.zoom, 1.5, accuracy: 0.001)
        editor.makeTextSmaller(nil)
        editor.makeTextSmaller(nil)
        XCTAssertEqual(scroll.zoom, 0.75, accuracy: 0.001)
        XCTAssertEqual(EditorSettings.fontSize, fontSize, "the editor's text size is left alone")
        editor.imageViewer?.zoomToFit(nil)
        XCTAssertTrue(scroll.isFitting)
        XCTAssertEqual(editor.imageViewer?.fitButton.state, .on)
        let zoomIn = NSMenuItem(title: "Bigger", action: #selector(EditorViewController.makeTextBigger(_:)), keyEquivalent: "")
        XCTAssertTrue(editor.validateMenuItem(zoomIn))
        XCTAssertEqual(zoomIn.title, "Zoom In")
    }

    func testFitNeverEnlargesASmallPicture() throws {
        let document = try openPicture("icon.png", width: 16, height: 16)
        let scroll = try XCTUnwrap(document.editor?.imageViewer?.scrollView)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.fittingMagnification, 1, accuracy: 0.001)
    }

    func testAPictureWithoutTheUsualNameStillOpens() throws {
        try Self.pngData(width: 12, height: 8).write(to: url("logo"))
        let document = try XCTUnwrap(workspace.openFile(url("logo"), reportErrors: false))
        XCTAssertTrue(document.isImage)
        XCTAssertEqual(document.image?.dimensions, "12 × 8")
    }

    func testTextNamedLikeAPictureOpensAsText() throws {
        try "not really a picture".write(to: url("notes.png"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("notes.png"), reportErrors: false))
        XCTAssertTrue(document.isTextTab)
        XCTAssertEqual(document.textStorage.string, "not really a picture")
    }

    func testOtherBinaryFilesAreStillRefused() throws {
        try Data([0x00, 0x01, 0x02, 0xFF, 0x00, 0x10, 0x00, 0x00]).write(to: url("data.bin"))
        XCTAssertNil(workspace.openFile(url("data.bin"), reportErrors: false))
    }

    func testAPictureChangedByAnotherAppIsShownAgain() async throws {
        let document = try openPicture("logo.png")
        try Self.pngData(width: 64, height: 48).write(to: url("logo.png"))
        DiskChanges.check()
        var reopened: TextDocument?
        for _ in 0..<50 where reopened == nil {
            try await Task.sleep(for: .milliseconds(20))
            reopened = workspace.tabs.first { $0 !== document && $0.fileURL?.lastPathComponent == "logo.png" }
        }
        XCTAssertEqual(try XCTUnwrap(reopened).image?.dimensions, "64 × 48")
    }

    func testSVGOpensAsCodeWithThePictureAsItsPreview() throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><circle cx="12" cy="12" r="10" fill="teal"/></svg>"#
        try svg.write(to: url("icon.svg"), atomically: true, encoding: .utf8)
        let document = try XCTUnwrap(workspace.openFile(url("icon.svg")))
        XCTAssertTrue(document.isTextTab, "an SVG is text: it opens in the editor")
        let editor = try XCTUnwrap(document.editor)
        XCTAssertEqual(editor.previewKind, .picture)
        let item = NSMenuItem(title: "", action: #selector(EditorViewController.toggleMarkdownPreview(_:)), keyEquivalent: "")
        XCTAssertTrue(editor.validateMenuItem(item))
        XCTAssertEqual(item.title, "SVG Preview")
        editor.setPreviewVisible(true)
        XCTAssertFalse(editor.picturePreview.isHidden)
        XCTAssertEqual(editor.picturePreview.scrollView.image?.size, NSSize(width: 24, height: 24))
        // Broken while typing: the last good picture stays.
        editor.picturePreview.render("<svg")
        XCTAssertNotNil(editor.picturePreview.scrollView.image)
    }
}
