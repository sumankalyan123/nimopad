import os

/// Diagnostics in the system log (Console.app: filter by subsystem "app.nimopad"), so a
/// problem someone reports can be traced. Nothing leaves the Mac, and nothing personal is
/// kept in readable form: file paths and names are logged as private (shown as <private>
/// unless the person sharing the log chooses otherwise).
enum Log {
    private static let subsystem = "app.nimopad"
    /// Forever tabs: restoring, writing, failures.
    static let session = Logger(subsystem: subsystem, category: "session")
    /// Opening, reading and saving files; changes made by other apps.
    static let files = Logger(subsystem: subsystem, category: "files")
    /// Large-file mode.
    static let largeFiles = Logger(subsystem: subsystem, category: "large-files")
    /// Find in Files and Replace All.
    static let find = Logger(subsystem: subsystem, category: "find")
    /// Sparkle updates.
    static let updates = Logger(subsystem: subsystem, category: "updates")
}
