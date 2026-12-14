import AppKit
import Carbon.HIToolbox

/// Quick capture: notes from anywhere.
///
/// - ⌃⌥N in any app: a new note (an untitled tab) in Nimopad, ready to type.
/// - ⌃⌥⇧N: a new note with what's on the clipboard.
/// - Services menu (right-click ▸ Services in any app): "New Nimopad Note with Selection"
///   and "Add to Nimopad Note" (appends to the last captured note).
///
/// The shortcuts use the system's hot keys (no Accessibility permission needed); notes are
/// ordinary unsaved tabs, so they stay after quitting like any other tab.
@MainActor
final class QuickCapture: NSObject {
    static let shared = QuickCapture()

    /// Settings ▸ General ▸ Quick capture shortcuts.
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "quickCaptureShortcuts") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "quickCaptureShortcuts")
            newValue ? shared.registerHotKeys() : shared.unregisterHotKeys()
        }
    }

    /// The note "Add to Nimopad Note" appends to.
    private(set) var lastNoteID: UUID?
    private var hotKeys: [EventHotKeyRef] = []
    /// How many shortcuts are registered (tests; 2 unless another app took them).
    var registeredHotKeyCount: Int { hotKeys.count }
    private var handler: EventHandlerRef?

    static let newNoteID: UInt32 = 1
    static let clipboardNoteID: UInt32 = 2

    // MARK: Hot keys

    func registerHotKeys() {
        guard hotKeys.isEmpty else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let which = id.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { QuickCapture.shared.hotKeyPressed(which) }
                }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let signature = OSType(0x4E_49_4D_4F)   // "NIMO"
        for (id, modifiers) in [(Self.newNoteID, controlKey | optionKey), (Self.clipboardNoteID, controlKey | optionKey | shiftKey)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(modifiers), EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { hotKeys.append(ref) } else {
                Log.files.info("Quick capture shortcut \(id) is taken by another app (\(status))")
            }
        }
    }

    func unregisterHotKeys() {
        for ref in hotKeys { UnregisterEventHotKey(ref) }
        hotKeys = []
    }

    private func hotKeyPressed(_ id: UInt32) {
        if id == Self.clipboardNoteID {
            newNote(with: NSPasteboard.general.string(forType: .string) ?? "")
        } else {
            newNote(with: "")
        }
    }

    // MARK: Notes

    /// Brings Nimopad forward with a new note (the text, if any, already in it).
    @discardableResult
    func newNote(with text: String) -> TextDocument? {
        NSApp.activate()
        let workspace = WorkspaceWindowController.shared
        workspace.showWindow(nil)
        guard let document = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? TextDocument else { return nil }
        if !text.isEmpty {
            document.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
            document.updateChangeCount(.changeDone)
        }
        lastNoteID = document.sessionID
        workspace.activate(document)
        if let editor = document.editor {
            workspace.window?.makeFirstResponder(editor.textView)
            editor.textView.setSelectedRange(NSRange(location: (document.textStorage.string as NSString).length, length: 0))
        }
        return document
    }

    /// Adds `text` at the end of the last captured note (a new note if it's gone).
    @discardableResult
    func addToNote(_ text: String) -> TextDocument? {
        let workspace = WorkspaceWindowController.shared
        guard let id = lastNoteID, let note = workspace.tabs.first(where: { $0.sessionID == id }), let editor = note.editor else {
            return newNote(with: text)
        }
        NSApp.activate()
        workspace.showWindow(nil)
        workspace.activate(note)
        let textView = editor.textView
        let existing = textView.string as NSString
        let separator = existing.length == 0 || existing.hasSuffix("\n") ? "" : "\n"
        let end = NSRange(location: existing.length, length: 0)
        let addition = separator + text + (text.hasSuffix("\n") ? "" : "\n")
        if textView.shouldChangeText(in: end, replacementString: addition) {
            textView.textStorage?.replaceCharacters(in: end, with: addition)
            textView.didChangeText()
            textView.undoManager?.setActionName(String(localized: "Add to Note"))
        }
        textView.scrollRangeToVisible(NSRange(location: (textView.string as NSString).length, length: 0))
        return note
    }

    // MARK: Services (NSServices in Info.plist)

    @objc func newNoteFromSelection(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string) else {
            error.pointee = String(localized: "There's no text to add.") as NSString
            return
        }
        newNote(with: text)
    }

    @objc func addSelectionToNote(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string) else {
            error.pointee = String(localized: "There's no text to add.") as NSString
            return
        }
        addToNote(text)
    }
}
