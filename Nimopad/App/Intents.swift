import AppIntents
import AppKit

// Shortcuts actions (the Shortcuts app, Spotlight and Siri): make a note, add to it, read the
// front tab, open a file. They run inside Nimopad, like the menu commands.

struct NewNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "New Nimopad Note"
    static let description = IntentDescription("Makes a new note (an unsaved tab) in Nimopad with the text you give it.")
    static let openAppWhenRun = true

    @Parameter(title: "Text", default: "")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("New Nimopad note with \(\.$text)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickCapture.shared.newNote(with: text)
        return .result()
    }
}

struct AddToNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Nimopad Note"
    static let description = IntentDescription("Adds text at the end of the last note made with quick capture (or a new note).")
    static let openAppWhenRun = true

    @Parameter(title: "Text")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to the Nimopad note") }

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickCapture.shared.addToNote(text)
        return .result()
    }
}

struct FrontTabTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Text of Front Nimopad Tab"
    static let description = IntentDescription("The text of the tab you're looking at in Nimopad (the selection, if there is one).")

    @Parameter(title: "Only the Selection", default: false)
    var selectionOnly: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let document = WorkspaceWindowController.shared.activeDocument, !document.isLargeFile else { return .result(value: "") }
        let text = document.textStorage.string as NSString
        if selectionOnly, let range = document.editor?.textView.selectedRange(), range.length > 0 {
            return .result(value: text.substring(with: range))
        }
        return .result(value: text as String)
    }
}

struct OpenInNimopadIntent: AppIntent {
    static let title: LocalizedStringResource = "Open in Nimopad"
    static let description = IntentDescription("Opens files in Nimopad tabs.")
    static let openAppWhenRun = true

    @Parameter(title: "Files", supportedContentTypes: [.text, .data])
    var files: [IntentFile]

    @MainActor
    func perform() async throws -> some IntentResult {
        let urls = files.compactMap(\.fileURL)
        if !urls.isEmpty { WorkspaceWindowController.shared.open(urls) }
        // Files Shortcuts hands over without a place on disk become notes.
        for file in files where file.fileURL == nil {
            QuickCapture.shared.newNote(with: String(decoding: file.data, as: UTF8.self))
        }
        return .result()
    }
}

struct NimopadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewNoteIntent(), phrases: ["New note in \(.applicationName)", "Make a \(.applicationName) note"],
                    shortTitle: "New Note", systemImageName: "square.and.pencil")
        AppShortcut(intent: AddToNoteIntent(), phrases: ["Add to my \(.applicationName) note"],
                    shortTitle: "Add to Note", systemImageName: "text.append")
        AppShortcut(intent: FrontTabTextIntent(), phrases: ["Get the text of my \(.applicationName) tab"],
                    shortTitle: "Front Tab Text", systemImageName: "doc.text")
    }
}
