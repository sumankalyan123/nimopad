import Foundation

/// Rules for naming files created or renamed in the sidebar.
public enum FileNaming {
    /// Why `name` can't be used as a file name, or nil when it's fine.
    public static func problem(with name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "A name is needed." }
        if trimmed == "." || trimmed == ".." { return "“\(trimmed)” can't be used as a name." }
        if name.contains("/") || name.contains(":") { return "Names can't contain “/” or “:”." }
        if name.utf8.count > 255 { return "That name is too long." }
        return nil
    }

    /// `proposed`, or "name 2.ext", "name 3.ext"… — the first that isn't in `existing`
    /// (compared case-insensitively, like the Mac's file system).
    public static func uniqueName(_ proposed: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(proposed.lowercased()) else { return proposed }
        let (base, ext) = split(proposed)
        var number = 2
        // "notes 2" → keep counting from 3 instead of making "notes 2 2".
        var stem = base
        if let space = base.lastIndex(of: " "), let n = Int(base[base.index(after: space)...]), n >= 2 {
            stem = String(base[..<space])
            number = n + 1
        }
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    /// The part of a file name to select when renaming: the name without its extension
    /// (all of it for folders and for names like ".gitignore").
    public static func editableRange(of name: String, isDirectory: Bool) -> NSRange {
        let full = NSRange(location: 0, length: (name as NSString).length)
        guard !isDirectory else { return full }
        let (base, ext) = split(name)
        guard !ext.isEmpty, !base.isEmpty else { return full }
        return NSRange(location: 0, length: (base as NSString).length)
    }

    /// ("archive.tar", "gz") for "archive.tar.gz"; ("", "") parts are never nil.
    static func split(_ name: String) -> (base: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }
}
