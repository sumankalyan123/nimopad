import AppKit

/// A file or folder in the sidebar's folder tree. Children load only when a folder is
/// expanded, so huge folders (node_modules…) cost nothing until opened.
@MainActor
final class FileNode {
    let url: URL
    let isDirectory: Bool
    weak var parent: FileNode?
    private var loadedChildren: [FileNode]?

    /// Names never shown in the tree.
    static let ignoredNames: Set<String> = [".DS_Store", ".git", ".svn", ".hg", ".Trash"]

    init(url: URL, isDirectory: Bool, parent: FileNode?) {
        self.url = url
        self.isDirectory = isDirectory
        self.parent = parent
    }

    var name: String { url.lastPathComponent }

    /// Folders first, then files, each sorted the way Finder does ("file2" before "file10").
    var children: [FileNode] {
        if let loadedChildren { return loadedChildren }
        let loaded = isDirectory ? Self.load(url, parent: self) : []
        loadedChildren = loaded
        return loaded
    }

    /// Forget cached children so they are read from disk again.
    func reload() { loadedChildren = nil }

    func child(named name: String) -> FileNode? { children.first { $0.name == name } }

    private static func load(_ url: URL, parent: FileNode) -> [FileNode] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { !ignoredNames.contains($0.lastPathComponent) }
            .map { child in
                let values = try? child.resourceValues(forKeys: Set(keys))
                let isFolder = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
                return FileNode(url: child, isDirectory: isFolder, parent: parent)
            }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}
