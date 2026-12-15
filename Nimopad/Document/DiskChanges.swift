import AppKit

/// Files changed by other apps (git, formatters, other editors) while they're open in
/// Nimopad — or while Nimopad was closed, for tabs that came back with unsaved edits.
///
/// - A tab without unsaved edits is reloaded quietly (the cursor stays).
/// - A tab with unsaved edits asks: keep my edits, or load the file from disk. Nothing is
///   lost without a choice, and a later ⌘S never silently replaces the newer file.
@MainActor
enum DiskChanges {
    private static var isAsking = false
    private static var pendingCheck: Task<Void, Never>?
    /// Tests answer instead of the dialog: return true to load the files from disk.
    static var answerForTests: (([TextDocument]) -> Bool)?
    /// A missing file is checked again after this long before its tab is marked deleted
    /// (some apps save by deleting and writing the file again).
    static var missingFileGrace: Duration = .seconds(1)

    /// Checks soon (macOS can report one change several times).
    static func scheduleCheck() {
        pendingCheck?.cancel()
        pendingCheck = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            check()
        }
    }

    static func check(_ documents: [TextDocument]? = nil) {
        guard !isAsking else { return }
        var edited: [TextDocument] = []
        var missing: [TextDocument] = []
        for document in documents ?? WorkspaceWindowController.shared.tabs where document.fileURL != nil {
            if document.isMissingOnDisk {
                missing.append(document)
            } else if document.isImage {
                if document.imageChangedOnDisk { document.reopenTab() }   // edited in another app: show it again
            } else if document.isLargeFile {
                if document.largeFileChangedOnDisk {
                    // Only added to (a log): read the new lines in place. Anything else: read it again.
                    if document.largeFileOnlyGrew, let viewer = document.largeViewer, viewer.refreshFromDisk() {
                        document.fileModificationDate = document.diskModificationDate
                    } else {
                        document.reopenTab()
                    }
                }
            } else if document.changedOnDiskDate != nil {
                if document.isDocumentEdited {
                    edited.append(document)
                } else {
                    try? document.reloadFromDisk()
                }
            }
        }
        if !missing.isEmpty { confirmMissing(missing) }
        if !edited.isEmpty { Log.files.notice("\(edited.count) edited tab(s) changed on disk by another app") }
        guard !edited.isEmpty else { return }
        if let answer = answerForTests {
            resolve(edited, loadFromDisk: answer(edited))
            return
        }
        ask(edited)
    }

    /// Still gone after a moment: the tab keeps its text as "name (deleted)". A large-file
    /// tab has no text of its own to keep (it shows the file read-only): it closes.
    private static func confirmMissing(_ documents: [TextDocument]) {
        Task { @MainActor in
            if missingFileGrace > .zero { try? await Task.sleep(for: missingFileGrace) }
            for document in documents where document.isMissingOnDisk && WorkspaceWindowController.shared.tabs.contains(where: { $0 === document }) {
                // Moved, not deleted: the tab goes with it.
                if let moved = document.movedLocation() { document.followMove(to: moved); continue }
                if !document.isTextTab { document.close() } else { document.markDeletedOnDisk() }
            }
        }
    }

    private static func ask(_ documents: [TextDocument]) {
        // Another sheet is up (at launch: the "couldn't reopen" report): ask once it's gone,
        // rather than as a second, app-modal alert on top of it.
        if let window = WorkspaceWindowController.shared.window, window.isVisible, window.attachedSheet != nil {
            let waiter = SheetWaiter()
            waiter.token = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification,
                                                                  object: window, queue: .main) { _ in
                if let token = waiter.token { NotificationCenter.default.removeObserver(token) }
                waiter.token = nil
                MainActor.assumeIsolated { DispatchQueue.main.async { check(documents) } }
            }
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let names = documents.map { "“\($0.displayName ?? "Untitled")”" }
        alert.messageText = documents.count == 1
            ? String(localized: "\(names[0]) was changed by another app")
            : String(localized: "\(documents.count) files were changed by another app")
        alert.informativeText = (documents.count > 1 ? names.prefix(8).joined(separator: ", ") + ".\n\n" : "")
            + String(localized: "You have unsaved edits in Nimopad. Keep your edits (saving will replace the file on disk), or load the file from disk (your edits are discarded).")
        alert.addButton(withTitle: String(localized: "Keep My Edits"))
        alert.addButton(withTitle: String(localized: "Load from Disk"))
        isAsking = true
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            isAsking = false
            resolve(documents, loadFromDisk: response == .alertSecondButtonReturn)
        }
        if let window = WorkspaceWindowController.shared.window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private final class SheetWaiter: @unchecked Sendable { var token: NSObjectProtocol? }

    private static func resolve(_ documents: [TextDocument], loadFromDisk: Bool) {
        for document in documents {
            guard let disk = document.changedOnDiskDate else { continue }
            if loadFromDisk {
                try? document.reloadFromDisk()
            } else {
                // Their decision: saving now replaces the disk version without asking again.
                document.fileModificationDate = disk
            }
        }
        SessionManager.shared.stateDidChange()
    }
}
