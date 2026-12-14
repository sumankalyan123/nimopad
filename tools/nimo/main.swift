import AppKit

// nimo — open files in Nimopad from Terminal.
//
//   nimo notes.txt               open a file (several are fine)
//   nimo app.swift:120           …at line 120 (app.swift:120:5 for a column too)
//   nimo --wait COMMIT_EDITMSG   wait until its tab is closed (git config core.editor "nimo --wait")
//   ls -l | nimo                 a new note with what's piped in
//   nimo                         just bring Nimopad forward
//
// It lives inside Nimopad.app (Contents/MacOS/nimo). Help ▸ Install Command Line Tool… shows
// how to put it on your PATH.

let usage = """
    Usage: nimo [--wait] [file[:line[:column]] …]
           command | nimo           (a new note with the piped text)

      -w, --wait   return only when the file's tab is closed (for git and other tools)
      -h, --help   show this help
    """

/// Nimopad.app: three levels up from this program (…/Nimopad.app/Contents/MacOS/nimo).
func appURL() -> URL? {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { return nil }
    defer { free(real) }
    let app = URL(fileURLWithPath: String(cString: real)).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

struct Target {
    var url: URL
    var line: Int?
    var column: Int?
}

/// `file`, `file:12` or `file:12:5` (a name that really contains ":12" wins if it exists).
func target(_ argument: String) -> Target {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    func url(_ path: String) -> URL { URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL }
    if FileManager.default.fileExists(atPath: url(argument).path) { return Target(url: url(argument)) }
    var parts = argument.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    var numbers: [Int] = []
    while parts.count > 1, numbers.count < 2, let last = parts.last, let number = Int(last) {
        numbers.insert(number, at: 0)
        parts.removeLast()
    }
    return Target(url: url(parts.joined(separator: ":")), line: numbers.first, column: numbers.count > 1 ? numbers[1] : nil)
}

func open(_ urls: [URL], app: URL) {
    let done = DispatchSemaphore(value: 0)
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { _, error in
        if let error { FileHandle.standardError.write(Data("nimo: \(error.localizedDescription)\n".utf8)) }
        done.signal()
    }
    while done.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
}

func command(_ action: String, _ items: [URLQueryItem], app: URL) {
    var components = URLComponents()
    components.scheme = "nimopad"
    components.host = action
    components.queryItems = items
    if let url = components.url { open([url], app: app) }
}

// MARK: Main

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("-h") || arguments.contains("--help") {
    print(usage)
    exit(0)
}
let wait = arguments.contains("-w") || arguments.contains("--wait")
arguments.removeAll { $0 == "-w" || $0 == "--wait" }
if let unknown = arguments.first(where: { $0.hasPrefix("-") && $0 != "-" }) {
    FileHandle.standardError.write(Data("nimo: unknown option \(unknown)\n\n\(usage)\n".utf8))
    exit(2)
}
guard let app = appURL() else {
    FileHandle.standardError.write(Data("nimo: run the copy inside Nimopad.app (Help ▸ Install Command Line Tool…)\n".utf8))
    exit(1)
}

let targets = arguments.filter { $0 != "-" }.map(target)
let token = UUID().uuidString

// Piped text: a new note.
if (targets.isEmpty || arguments.contains("-")) && isatty(STDIN_FILENO) == 0 {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("app.nimopad.cli.\(token)"))
    pasteboard.clearContents()
    pasteboard.setString(String(decoding: data, as: UTF8.self), forType: .string)
    command("note", [URLQueryItem(name: "pasteboard", value: pasteboard.name.rawValue)], app: app)
    // Nimopad reads the pasteboard; give it a moment before this process (and the pasteboard) goes.
    Thread.sleep(forTimeInterval: 1)
    pasteboard.releaseGlobally()
}

// Files that don't exist yet are made empty (like other editors' command-line tools).
for target in targets where !FileManager.default.fileExists(atPath: target.url.path) {
    FileManager.default.createFile(atPath: target.url.path, contents: Data())
}
if targets.isEmpty && isatty(STDIN_FILENO) != 0 {
    open([], app: app)
    command("show", [], app: app)
} else if !targets.isEmpty {
    open(targets.map(\.url), app: app)
}
for target in targets {
    if let line = target.line {
        command("goto", [URLQueryItem(name: "path", value: target.url.path), URLQueryItem(name: "line", value: String(line)),
                         URLQueryItem(name: "column", value: target.column.map(String.init))], app: app)
    }
}

guard wait, !targets.isEmpty else { exit(0) }

// --wait: Nimopad posts "app.nimopad.closed.<token>" when the tab closes (or quits).
var remaining = Set(targets.map(\.url.path))
let center = DistributedNotificationCenter.default()
for (index, target) in targets.enumerated() {
    let name = Notification.Name("app.nimopad.closed.\(token).\(index)")
    center.addObserver(forName: name, object: nil, queue: .main) { _ in remaining.remove(target.url.path) }
    command("wait", [URLQueryItem(name: "path", value: target.url.path), URLQueryItem(name: "token", value: "\(token).\(index)")], app: app)
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
    let quit = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    if quit?.bundleURL?.standardizedFileURL == app.standardizedFileURL { exit(0) }
}
while !remaining.isEmpty { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
exit(0)
