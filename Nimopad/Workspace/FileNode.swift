import AppKit

/// A file or folder in the sidebar's folder tree. Children load only when a folder is
/// expanded, so huge folders (node_modules…) cost nothing until opened.
@MainActor
final class FileNode {
    private(set) var url: URL
    let isDirectory: Bool
    weak var parent: FileNode?
    private var loadedChildren: [FileNode]?

    /// Names never shown in the tree.
    nonisolated static let ignoredNames: Set<String> = [".DS_Store", ".git", ".svn", ".hg", ".Trash"]

    init(url: URL, isDirectory: Bool, parent: FileNode?) {
        self.url = url
        self.isDirectory = isDirectory
        self.parent = parent
    }

    var name: String { url.lastPathComponent }

    /// Build output and dependency folders (shown dimmed).
    var isQuiet: Bool {
        if isDirectory, FileIcon.quietFolderNames.contains(name) { return true }
        return parent?.isQuiet ?? false
    }

    /// How deep below its folder's root this node is (children of the root are 0).
    var depth: Int {
        var depth = -1
        var node = parent
        while let current = node { depth += 1; node = current.parent }
        return max(depth, 0)
    }

    /// True once this folder's contents have been read from disk.
    var hasLoadedChildren: Bool { loadedChildren != nil }

    /// Folders first, then files, each sorted the way Finder does ("file2" before "file10").
    var children: [FileNode] {
        if let loadedChildren { return loadedChildren }
        let loaded = isDirectory ? Self.load(url, parent: self) : []
        loadedChildren = loaded
        return loaded
    }

    /// Forget cached children so they are read from disk again.
    func reload() { loadedChildren = nil }

    /// Re-reads this folder (and every folder below it that was already read), keeping the
    /// existing nodes for names that are still there — so expanded folders stay expanded.
    /// Returns true when anything changed.
    @discardableResult
    func refresh() -> Bool {
        guard isDirectory, let old = loadedChildren else { return false }
        let fresh = Self.load(url, parent: self)
        var byName: [String: FileNode] = [:]
        for node in old { byName[node.name] = node }
        var changed = fresh.count != old.count
        let merged = fresh.map { node -> FileNode in
            if let existing = byName[node.name], existing.isDirectory == node.isDirectory { return existing }
            changed = true
            return node
        }
        loadedChildren = merged
        for child in merged where child.isDirectory && child.hasLoadedChildren {
            if child.refresh() { changed = true }
        }
        return changed
    }

    /// The same as `refresh()`, with folder listings read beforehand (off the main thread,
    /// by `listings(for:)`). Folders missing from `listings` are left as they are.
    @discardableResult
    func refresh(using listings: [URL: [Entry]]) -> Bool {
        guard isDirectory, let old = loadedChildren, let entries = listings[url] else { return false }
        var byName: [String: FileNode] = [:]
        for node in old { byName[node.name] = node }
        var changed = entries.count != old.count
        let merged = entries.map { entry -> FileNode in
            if let existing = byName[entry.name], existing.isDirectory == entry.isDirectory { return existing }
            changed = true
            return FileNode(url: url.appendingPathComponent(entry.name), isDirectory: entry.isDirectory, parent: self)
        }
        loadedChildren = merged
        for child in merged where child.isDirectory && child.hasLoadedChildren {
            if child.refresh(using: listings) { changed = true }
        }
        return changed
    }

    /// This folder and every folder below it whose contents were already read.
    var loadedFolderURLs: [URL] {
        guard isDirectory, let loadedChildren else { return [] }
        return [url] + loadedChildren.flatMap(\.loadedFolderURLs)
    }

    /// Reads several folders (call off the main thread: a network drive can be slow).
    nonisolated static func listings(for urls: [URL]) -> [URL: [Entry]] {
        var result: [URL: [Entry]] = [:]
        for url in urls { result[url] = list(url) }
        return result
    }

    func child(named name: String) -> FileNode? { children.first { $0.name == name } }

    /// Points this node (and the nodes below it) at a new location after a rename or move.
    func relocate(to newURL: URL) {
        url = newURL
        for child in loadedChildren ?? [] { child.relocate(to: newURL.appendingPathComponent(child.name)) }
    }

    /// One item in a folder listing.
    struct Entry: Sendable, Equatable {
        let name: String
        let isDirectory: Bool
    }

    private static func load(_ url: URL, parent: FileNode) -> [FileNode] {
        list(url).map { FileNode(url: url.appendingPathComponent($0.name), isDirectory: $0.isDirectory, parent: parent) }
    }

    /// Folders first, then files, each sorted the way Finder does.
    nonisolated static func list(_ url: URL) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        // A folder opened through a link is listed where it points (URL-based listing refuses
        // a link); its files keep paths under `url`, the way the folder was opened.
        let urls = (try? FileManager.default.contentsOfDirectory(at: url.resolvingSymlinksInPath(), includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { !ignoredNames.contains($0.lastPathComponent) }
            .map { child in
                let values = try? child.resourceValues(forKeys: Set(keys))
                return Entry(name: child.lastPathComponent, isDirectory: (values?.isDirectory ?? false) && !(values?.isPackage ?? false))
            }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}
