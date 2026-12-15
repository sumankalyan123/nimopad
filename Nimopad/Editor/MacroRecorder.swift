import AppKit
import NimoCore

/// Edit ▸ Macros: record what you type and which editing commands you use, then play it
/// back (⌃⇧R / ⌃⇧P, like Notepad++), once, several times, or to the end of the file.
/// Recorded: typing, keyboard commands (arrows, delete, Return…), Find Next / Previous with
/// the find bar's text, and menu commands sent to the editor (Format, text tools, Paste…).
@MainActor
final class MacroRecorder {
    static let shared = MacroRecorder()
    static let didChange = Notification.Name("MacroRecorderDidChange")

    private(set) var isRecording = false
    private(set) var isPlaying = false
    /// The last recorded macro (Play runs it).
    private(set) var current = Macro()
    private weak var recordingView: EditorTextView?
    private var menuObserver: NSObjectProtocol?

    /// Commands that are about macros or windows, never recorded.
    private static let ignoredActions: Set<String> = [
        "toggleMacroRecording:", "playMacro:", "runMacroMultipleTimes:", "saveMacro:", "playSavedMacro:",
        "performTextFinderAction:", "performFindPanelAction:", "undo:", "redo:", "copy:",
    ]

    // MARK: Recording

    func startRecording(in textView: EditorTextView) {
        current = Macro()
        recordingView = textView
        isRecording = true
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            let item = note.userInfo?["MenuItem"] as? NSMenuItem
            let action = item?.action.map(NSStringFromSelector)
            let tag = item?.tag ?? 0
            let object = item?.representedObject as? String
            MainActor.assumeIsolated { MacroRecorder.shared.menuSent(action, tag: tag, object: object) }
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        recordingView = nil
        if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
        menuObserver = nil
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func isRecording(_ view: NSTextView?) -> Bool {
        isRecording && !isPlaying && view != nil && view === recordingView
    }

    func recordInsert(_ text: String, in view: NSTextView) {
        guard isRecording(view), !text.isEmpty else { return }
        current.append(.insert(text))
    }

    func recordCommand(_ selector: Selector, in view: NSTextView) {
        guard isRecording(view) else { return }
        current.append(.command(NSStringFromSelector(selector)))
    }

    func recordFind(_ bar: FindBar, forward: Bool) {
        guard isRecording(bar.textView) else { return }
        let options = bar.options
        current.append(.find(query: bar.findField.stringValue, caseSensitive: options.caseSensitive,
                             wholeWord: options.wholeWord, regex: options.regex, forward: forward))
    }

    private func menuSent(_ action: String?, tag: Int, object: String?) {
        guard let action, isRecording(recordingView), !Self.ignoredActions.contains(action),
              let view = recordingView, view.window?.firstResponder === view else { return }
        let selector = NSSelectorFromString(action)
        let fallback: NSObject? = view.responds(to: selector) ? view
            : (view.delegate as? NSObject).flatMap { $0.responds(to: selector) ? $0 : nil }
        let target: Any? = NSApp.target(forAction: selector, to: nil, from: nil) ?? fallback
        guard target is EditorTextView || target is EditorViewController else { return }
        current.append(.action(action, tag: tag, object: object))
    }

    // MARK: Playing

    /// Plays `macro` (the last recorded one by default) `times` times, or until the end of
    /// the file. One undo step. Returns how many times it ran completely.
    @discardableResult
    func play(_ macro: Macro? = nil, in textView: EditorTextView, times: Int = 1, toEnd: Bool = false) -> Int {
        let macro = macro ?? current
        guard !macro.isEmpty else { NSSound.beep(); return 0 }
        if isRecording { stopRecording() }
        isPlaying = true
        defer { isPlaying = false }
        textView.window?.makeFirstResponder(textView)
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        defer {
            undo?.endUndoGrouping()
            undo?.setActionName(String(localized: "Play Macro"))
        }
        let limit = toEnd ? 100_000 : max(1, times)
        var runs = 0
        while runs < limit {
            let before = (textView.selectedRange(), (textView.string as NSString).length)
            guard run(macro.steps, in: textView) else { break }
            runs += 1
            if toEnd {
                let after = (textView.selectedRange(), (textView.string as NSString).length)
                if after.0.location >= after.1 || (after.0 == before.0 && after.1 == before.1) { break }   // at the end, or stuck
            }
        }
        return runs
    }

    /// Runs the steps once; false if a step couldn't run (a Find found nothing).
    private func run(_ steps: [Macro.Step], in textView: EditorTextView) -> Bool {
        for step in steps {
            switch step {
            case .insert(let text):
                textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            case .command(let name):
                textView.doCommand(by: NSSelectorFromString(name))
            case .action(let name, let tag, let object):
                let selector = NSSelectorFromString(name)
                let item = NSMenuItem()
                item.tag = tag
                item.representedObject = object
                let editor = textView.delegate as? EditorViewController
                let targets: [AnyObject?] = [textView, editor, editor?.textDocumentForTesting]
                guard let target = targets.compactMap({ $0 }).first(where: { $0.responds(to: selector) }) else { return false }
                _ = target.perform(selector, with: item)
            case .find(let query, let caseSensitive, let wholeWord, let regex, let forward):
                guard let editor = textView.delegate as? EditorViewController else { return false }
                let bar = editor.findBar
                bar.findField.stringValue = query
                bar.caseButton.state = caseSensitive ? .on : .off
                bar.wordButton.state = wholeWord ? .on : .off
                bar.regexButton.state = regex ? .on : .off
                bar.searchNow(select: false)
                guard !bar.isSearching, !bar.matches.isEmpty else { return false }
                // The next match from the cursor (or the previous), without wrapping around.
                let cursor = textView.selectedRange()
                let next = forward ? bar.matches.first { $0.location >= NSMaxRange(cursor) && $0 != cursor }
                                   : bar.matches.last { NSMaxRange($0) <= cursor.location }
                guard let next else { return false }
                textView.setSelectedRange(next)
                textView.scrollRangeToVisible(next)
            }
        }
        return true
    }

    // MARK: Saved macros

    private static let savedKey = "savedMacros"

    var saved: [Macro] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.savedKey) else { return [] }
            return (try? JSONDecoder().decode([Macro].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.savedKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Keeps the last recorded macro under `name` (replacing one with the same name).
    func saveCurrent(as name: String) {
        guard !current.isEmpty, !name.isEmpty else { return }
        var macro = current
        macro.name = name
        var list = saved.filter { $0.name != name }
        list.append(macro)
        saved = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func deleteSaved(named name: String) {
        saved = saved.filter { $0.name != name }
    }

    /// For tests: forget the last recording.
    func reset() {
        stopRecording()
        current = Macro()
    }
}
