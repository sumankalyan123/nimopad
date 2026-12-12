import AppKit
import NimoCore

/// One open file (or untitled tab). AppKit's document system gives us, for free:
/// Open/Save panels that work inside the App Sandbox, autosave, Versions, Open Recent,
/// and "edited" dots on tabs.
final class TextDocument: NSDocument {
    /// The text itself. The editor's NSTextView edits this storage directly.
    let textStorage = NSTextStorage()
    private(set) var lineEnding: LineEnding = .lf

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController(document: self))
    }

    // AppKit calls read/data on the main thread (we don't opt in to concurrent
    // reading or asynchronous saving), so hopping onto the main actor is safe.

    override nonisolated func read(from data: Data, ofType typeName: String) throws {
        // Phase 1 will add full encoding detection (UTF-16, Latin-1, Shift-JIS…). For now: UTF-8.
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let detected = LineEnding.detect(in: text) ?? .lf
        MainActor.assumeIsolated {
            lineEnding = detected
            textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: text)
        }
    }

    override nonisolated func data(ofType typeName: String) throws -> Data {
        MainActor.assumeIsolated { Data(textStorage.string.utf8) }
    }
}
