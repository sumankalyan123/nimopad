import AppKit
import NimoCore

/// Version history: a copy of each file when it's opened and each time it's saved, plus one
/// every few minutes while you edit, kept in Nimopad's own folder on this Mac. File ▸
/// Version History… shows them (HistoryWindowController).
///
/// Not kept: private tabs, large files (read-only anyway), files whose names usually hold
/// secrets (.env, private keys…), and texts that seem to contain passwords or keys.
@MainActor
final class HistoryManager {
    static var shared = HistoryManager(store: HistoryStore(directory: defaultDirectory))

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nimopad/History", isDirectory: true)
    }

    /// Settings ▸ General ▸ Keep version history.
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "keepsVersionHistory") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepsVersionHistory") }
    }

    /// While you edit, a version at most this often.
    static var snapshotInterval: TimeInterval = 5 * 60

    let store: HistoryStore
    /// Off in the unit-test host (tests make their own manager with a temporary folder).
    var isEnabled = true
    private let queue = DispatchQueue(label: "app.nimopad.history", qos: .utility)
    /// Edited since their last version: when they were first edited.
    private var editedSince: [ObjectIdentifier: (document: TextDocument, date: Date)] = [:]
    private var lastRecorded: [String: Date] = [:]
    private var timer: Timer?
    /// Called on the main thread after a version is kept (the history window refreshes).
    static let didRecord = Notification.Name("HistoryManagerDidRecord")

    init(store: HistoryStore) {
        self.store = store
    }

    /// The history key of a tab, or nil if its versions aren't kept.
    func key(for document: TextDocument) -> String? {
        guard isEnabled, Self.isOn, !document.isLargeFile, !document.isPrivate else { return nil }
        if let url = document.fileURL {
            return HistoryStore.isSensitiveFileName(url.lastPathComponent) ? nil : HistoryStore.key(forFileAt: url)
        }
        return HistoryStore.key(forTab: document.sessionID)
    }

    // MARK: Events

    /// A file was opened in a tab: keep the version on disk (if it's new to the history).
    func documentOpened(_ document: TextDocument) {
        guard document.fileURL != nil, !document.isDocumentEdited else { return }
        record(document, kind: .opened)
    }

    func documentSaved(_ document: TextDocument) {
        editedSince[ObjectIdentifier(document)] = nil
        record(document, kind: .saved)
    }

    func textDidChange(in document: TextDocument) {
        guard isEnabled, Self.isOn else { return }
        let id = ObjectIdentifier(document)
        if editedSince[id] == nil { editedSince[id] = (document, Date()) }
        startTimer()
    }

    func documentWillClose(_ document: TextDocument) {
        // Unsaved text of a closed tab is kept once more, so it can still be found.
        if editedSince.removeValue(forKey: ObjectIdentifier(document)) != nil { record(document, kind: .snapshot) }
    }

    /// Keeps the current text before an older version replaces it.
    func willRestore(_ document: TextDocument) {
        record(document, kind: .beforeRestore)
    }

    /// Keeps a version of every edited tab now (the timer does this every few minutes).
    func recordEditedNow(olderThan age: TimeInterval = 0) {
        let now = Date()
        for (id, entry) in editedSince where now.timeIntervalSince(entry.date) >= age {
            editedSince[id] = nil
            record(entry.document, kind: .snapshot)     // the same text as the newest version is kept once
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { HistoryManager.shared.timerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func timerFired() {
        recordEditedNow(olderThan: Self.snapshotInterval)
        if editedSince.isEmpty { timer?.invalidate(); timer = nil }
    }

    // MARK: Writing

    private func record(_ document: TextDocument, kind: HistoryVersion.Kind) {
        guard let key = key(for: document) else { return }
        let text = document.textStorage.string
        let title = document.displayName ?? "Untitled"
        lastRecorded[key] = Date()
        queue.async { [store] in
            // Text that looks like it holds passwords or keys isn't copied anywhere.
            guard !SecretScanner.containsSecrets(text) else { return }
            do {
                if try store.record(text, key: key, title: title, kind: kind) != nil {
                    store.trimToSize()
                    DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didRecord, object: key) }
                }
            } catch {
                Log.files.error("Keeping a version failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Reading

    func versions(key: String) -> [HistoryVersion] {
        queue.sync { store.versions(key: key) }
    }

    func text(of version: HistoryVersion, key: String) -> String? {
        queue.sync { store.text(of: version, key: key) }
    }

    /// Forgets the versions of one tab or file.
    func forget(key: String) {
        queue.async { [store] in store.removeAll(key: key) }
    }

    /// Settings ▸ Clear Version History.
    func forgetEverything() {
        queue.async { [store] in try? FileManager.default.removeItem(at: store.directory) }
    }

    /// Waits for queued writes (tests).
    func flush() { queue.sync {} }
}
