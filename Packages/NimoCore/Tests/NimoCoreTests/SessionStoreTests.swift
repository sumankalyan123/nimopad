import Foundation
import Testing
@testable import NimoCore

@Suite("SessionStore — forever tabs on disk")
struct SessionStoreTests {
    let folder: URL
    let store: SessionStore

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("nimo-session-\(UUID().uuidString)")
        store = SessionStore(directory: folder)
    }

    @Test("Cursor-only saves leave the backup copy alone; anything else updates it")
    func backupOnlyWhenTheListChanges() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let backup = folder.appendingPathComponent("session.backup.json")
        var tab = SessionTab(title: "notes.txt", hasSnapshot: false, selectionLocation: 3)
        try store.saveState(SessionState(tabs: [tab]))
        let first = try Data(contentsOf: backup)
        tab.selectionLocation = 9
        let moved = SessionState(tabs: [tab])
        #expect(moved.ignoringSelections == SessionState(tabs: [SessionTab(id: tab.id, title: "notes.txt", hasSnapshot: false)]).ignoringSelections)
        try store.saveState(moved, backup: false)
        #expect(try Data(contentsOf: backup) == first, "the backup isn't rewritten for a cursor move")
        #expect(store.loadState().state.tabs.first?.selectionLocation == 9, "session.json is")
        tab.hasSnapshot = true
        try store.saveState(SessionState(tabs: [tab]))
        #expect(try Data(contentsOf: backup) != first)
    }

    // T-S01: tabs, order, text and cursor come back.
    @Test("Saves and restores 20 tabs with text and cursor")
    func roundTrip() throws {
        var tabs: [SessionTab] = []
        for n in 1...20 {
            let tab = SessionTab(title: "Untitled \(n)", hasSnapshot: true,
                                 lineEnding: n.isMultiple(of: 2) ? .crlf : .lf, selectionLocation: n)
            try store.writeSnapshot("text of tab \(n) — ü 👋", for: tab.id)
            tabs.append(tab)
        }
        let state = SessionState(tabs: tabs, selectedTabID: tabs[7].id)
        try store.saveState(state)

        let loaded = store.loadState()
        #expect(!loaded.recoveredFromCorruption)
        #expect(loaded.state == state)
        #expect(store.readSnapshot(for: tabs[4].id) == "text of tab 5 — ü 👋")
    }

    @Test("Pinned tabs and open folders are remembered")
    func pinnedAndFolders() throws {
        let tab = SessionTab(title: "notes", hasSnapshot: true, isPinned: true, languageID: "python")
        try store.writeSnapshot("x", for: tab.id)
        let state = SessionState(tabs: [tab], folderBookmarks: [Data([1, 2, 3])], sidebarWidth: 240)
        try store.saveState(state)
        #expect(store.loadState().state == state)
    }

    @Test("A session saved by an older version (no pin/folder fields) still loads")
    func olderFormat() throws {
        let id = UUID()
        try store.writeSnapshot("old", for: id)
        let json = """
        {"version":1,"tabs":[{"id":"\(id.uuidString)","title":"Untitled","hasSnapshot":true,"encoding":"utf8",
        "hasBOM":false,"lineEnding":"lf","selectionLocation":0,"selectionLength":0}]}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("session.json"))
        let loaded = store.loadState()
        #expect(!loaded.recoveredFromCorruption)
        #expect(loaded.state.tabs.first?.id == id)
        #expect(loaded.state.tabs.first?.isPinned == nil)
        #expect(loaded.state.folderBookmarks == nil)
    }

    @Test("No session yet → empty state")
    func empty() {
        let loaded = store.loadState()
        #expect(loaded.state.tabs.isEmpty)
        #expect(!loaded.recoveredFromCorruption)
    }

    // T-S05: a damaged session.json must not lose the text.
    @Test("Corrupt session.json → backup kept, tabs rebuilt from snapshots")
    func corrupt() throws {
        let a = UUID(), b = UUID()
        try store.writeSnapshot("alpha", for: a)
        try store.writeSnapshot("beta", for: b)
        try Data("{ this is not json".utf8).write(to: folder.appendingPathComponent("session.json"))

        let loaded = store.loadState()
        #expect(loaded.recoveredFromCorruption)
        #expect(Set(loaded.state.tabs.map(\.id)) == [a, b])
        #expect(loaded.state.tabs.allSatisfy { $0.hasSnapshot && $0.title.hasPrefix("Recovered") })
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files.contains { $0.hasPrefix("session.damaged-") })
    }

    @Test("Snapshots missing from session.json are recovered, not lost")
    func orphans() throws {
        let listed = SessionTab(title: "Listed", hasSnapshot: true)
        try store.writeSnapshot("listed", for: listed.id)
        try store.saveState(SessionState(tabs: [listed]))
        let orphan = UUID()
        try store.writeSnapshot("crash happened before session.json was updated", for: orphan)

        let tabs = store.loadState().state.tabs
        #expect(tabs.map(\.id) == [listed.id, orphan])
    }

    // T-S04: a tab says it has a snapshot but the file is gone → don't pretend.
    @Test("Missing snapshot file clears the flag")
    func missingSnapshot() throws {
        let tab = SessionTab(title: "Gone", hasSnapshot: true)
        try store.saveState(SessionState(tabs: [tab]))
        #expect(store.loadState().state.tabs.first?.hasSnapshot == false)
    }

    // T-S07: the folder never grows forever.
    @Test("Prune deletes snapshots of closed tabs only")
    func prune() throws {
        let keep = UUID(), drop = UUID()
        try store.writeSnapshot("keep", for: keep)
        try store.writeSnapshot("drop", for: drop)
        store.pruneSnapshots(keeping: [keep])
        #expect(store.snapshotExists(keep))
        #expect(!store.snapshotExists(drop))
    }

    @Test("Overwriting a snapshot replaces it completely")
    func overwrite() throws {
        let id = UUID()
        try store.writeSnapshot("a much longer first version", for: id)
        try store.writeSnapshot("short", for: id)
        #expect(store.readSnapshot(for: id) == "short")
        store.deleteSnapshot(for: id)
        #expect(store.readSnapshot(for: id) == nil)
    }

    @Test("A damaged session.json comes back from the backup copy")
    func damagedUsesBackup() throws {
        let saved = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let tab = SessionTab(title: "notes.txt", fileBookmark: Data([1, 2, 3]), filePath: "/x/notes.txt",
                             hasSnapshot: false, diskModificationDate: saved, unavailableSince: saved)
        try store.saveState(SessionState(tabs: [tab]))
        try Data("{ broken".utf8).write(to: folder.appendingPathComponent("session.json"))
        let loaded = store.loadState()
        #expect(loaded.recoveredFromCorruption)
        #expect(loaded.restoredFromBackup)
        #expect(loaded.state.tabs == [tab], "file tabs are not lost, with their dates")
    }

}
