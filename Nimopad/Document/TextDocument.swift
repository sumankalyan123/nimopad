import AppKit
import NimoCore

/// One open file (or untitled tab). AppKit's document system gives us, for free:
/// Open/Save panels that work inside the App Sandbox, Open Recent, and "edited" dots on tabs.
final class TextDocument: NSDocument, NSTextStorageDelegate {
    /// Posted when encoding, line ending or indentation changes (the status bar listens).
    static let stateDidChange = Notification.Name("TextDocumentStateDidChange")
    /// Nimopad opens every file as plain text, whatever macOS thinks its type is.
    static let typeName = "public.plain-text"

    /// The text itself. The editor's NSTextView edits this storage directly.
    let textStorage = NSTextStorage()
    /// Where every line starts; kept up to date on each edit (see textStorage delegate below).
    private(set) var lineIndex = LineIndex()

    private(set) var encoding: TextEncoding = .utf8
    private(set) var hasBOM = false
    /// The file had bytes that weren't valid in its encoding. Saving is blocked until the
    /// user picks an encoding, so we never silently damage a file (test plan T-F06).
    private(set) var hadInvalidBytes = false
    var lineEnding: LineEnding = .lf { didSet { notifyStateChange() } }
    var indentation: Indentation = Indentation(usesTabs: false, width: 4) { didSet { notifyStateChange() } }
    /// Language for syntax colouring (detected from the file name and content unless chosen).
    private(set) var language: Language = .plain
    private(set) var languageIsManual = false
    /// Pinned tabs stay first and aren't closed by ⌘W or "Close Other Tabs".
    var isPinned = false { didSet { if oldValue != isPinned { notifyStateChange() } } }
    /// A private tab's text is never written to disk by Nimopad: not kept for the next launch
    /// and not in version history (for passwords, keys and the like). Saving to a file still works.
    var isPrivate = false {
        didSet {
            guard oldValue != isPrivate else { return }
            if isPrivate, fileURL == nil { HistoryManager.shared.forget(key: HistoryStore.key(forTab: sessionID)) }
            notifyStateChange()
            SessionManager.shared.stateDidChange()
        }
    }

    /// The editor showing this document (created when the document joins the workspace).
    private(set) var editor: EditorViewController?

    // MARK: Large-file mode

    /// Set for files over the size limit: shown read-only by `LargeFileViewer`, never
    /// loaded into `textStorage`.
    private(set) var largeFile: LargeTextFile?
    var isLargeFile: Bool { largeFile != nil }
    /// The viewer for a large file (nil otherwise).
    var largeViewer: LargeFileViewer? { editor?.largeViewer }

    /// Set for pictures (PNG, JPEG, GIF…): shown read-only by `ImageViewer`; no text.
    private(set) var image: ImageFile?
    var isImage: Bool { image != nil }
    /// The tab's text is in the editor: not a large file or a picture, which are shown
    /// read-only by their viewers (no editing, versions, comparing or text tools).
    var isTextTab: Bool { largeFile == nil && image == nil }
    /// Files the user chose to open as normal text despite their size ("Open as Text").
    @MainActor static var openNormallyDespiteSize: Set<URL> = []
    /// Lines this long (in bytes) open in the large-file viewer (measured: a 10 MB line
    /// took the editor 8.5 s to lay out with wrapping on, 4.4 s without).
    nonisolated static let longLineLimit = 2_000_000
    /// Set when the file went to the large-file viewer because of one very long line
    /// (its length), not its size.
    private(set) var openedForLongLine: Int?

    /// Chooses the language (nil = detect automatically again).
    func setLanguage(_ chosen: Language?) {
        languageIsManual = chosen != nil
        language = chosen ?? Language.detect(fileName: fileURL?.lastPathComponent, content: String(textStorage.string.prefix(4_000)))
        notifyStateChange()
    }

    private func detectLanguage() {
        guard !languageIsManual else { return }
        let detected = Language.detect(fileName: fileURL?.lastPathComponent ?? restoredTitle,
                                       content: String(textStorage.string.prefix(4_000)))
        if detected != language {
            language = detected
            notifyStateChange()
        }
    }

    // MARK: Forever tabs

    /// Stable identity of this tab across launches.
    var sessionID = UUID()
    /// Title of a restored untitled tab ("Untitled 3"), kept instead of renumbering.
    var restoredTitle: String? { didSet { notifyStateChange() } }
    /// The file had more than one kind of line ending when it was opened: Save keeps them as
    /// they are (until Format ▸ Line Ending converts the whole file).
    var keepsMixedLineEndings = false
    private var cachedBookmark: (url: URL, data: Data)?

    override var displayName: String! {
        get { fileURL == nil ? (restoredTitle ?? super.displayName) : super.displayName }
        set { super.displayName = newValue }
    }

    /// Security-scoped bookmark of the file, so the sandboxed app may reopen it next launch.
    func sessionBookmark() -> Data? {
        guard let url = fileURL else { return nil }
        if let cached = cachedBookmark, cached.url == url { return cached.data }
        guard let data = try? url.bookmarkData(options: [.withSecurityScope],
                                               includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        cachedBookmark = (url, data)
        return data
    }

    /// Cursor/selection of the editor showing this document.
    var editorSelection: NSRange {
        editor?.textView.selectedRange() ?? NSRange(location: 0, length: 0)
    }

    /// Puts back unsaved text from the session and marks the tab as edited.
    func restoreUnsavedText(_ text: String) {
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: text)
        if fileURL == nil, let detected = Indentation.detect(in: text) { indentation = detected }
        detectLanguage()
        updateChangeCount(.changeDone)
    }

    // MARK: Changes made by other apps

    /// The file's date on disk when it differs from the version in this tab (another app
    /// changed it), else nil.
    var changedOnDiskDate: Date? {
        guard isTextTab, let url = fileURL, let known = fileModificationDate,
              // Straight from the file system (URL resource values are cached per URL).
              let disk = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              abs(disk.timeIntervalSince(known)) > 0.000_5 else { return nil }
        return disk
    }

    /// The file this tab shows is gone from disk (deleted or moved away by another app).
    var isMissingOnDisk: Bool {
        guard let url = fileURL else { return false }
        // Moved to the Trash in Finder (the document follows it there): as good as deleted.
        return !FileManager.default.fileExists(atPath: url.path) || Self.isInTrash(url)
    }

    nonisolated static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains(".Trash") || url.pathComponents.contains(".Trashes")
    }

    /// Where the file is now, if something moved it without telling us (Terminal `mv`, git,
    /// a script): its bookmark still finds it. Nil when it's really gone, or in the Trash.
    func movedLocation() -> URL? {
        guard let old = fileURL, let data = cachedBookmark?.data else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              url.standardizedFileURL.path != old.standardizedFileURL.path,
              FileManager.default.fileExists(atPath: url.path), !Self.isInTrash(url) else { return nil }
        return url
    }

    /// The tab follows its file to where it was moved: text, unsaved edits and undo stay.
    func followMove(to url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = accessing ? url : nil
        Log.files.notice("Followed a moved file to \(url.path, privacy: .private)")
        fileURL = url
        cachedBookmark = nil
        _ = sessionBookmark()
        workspace?.documentStateDidChange(self)
        SessionManager.shared.stateDidChange()
    }

    /// A large-file tab whose file changed size or date since it was opened (its memory
    /// map would show stale — or, if the file shrank, unreadable — data).
    /// The large file on disk is longer than what's been read (and the same file).
    var largeFileOnlyGrew: Bool {
        guard let largeFile, let url = fileURL,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else { return false }
        return size.intValue > largeFile.byteCount
    }

    /// When the file on disk was last changed.
    var diskModificationDate: Date? {
        fileURL.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
    }

    var largeFileChangedOnDisk: Bool {
        guard let largeFile, let url = fileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? largeFile.byteCount
        let date = attributes[.modificationDate] as? Date
        let dateChanged = date.map { disk in fileModificationDate.map { abs(disk.timeIntervalSince($0)) > 0.000_5 } ?? false } ?? false
        return size != largeFile.byteCount || dateChanged
    }

    /// A picture tab whose file was changed by another app (it's read again).
    var imageChangedOnDisk: Bool {
        guard let image, let url = fileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? image.byteCount
        let date = attributes[.modificationDate] as? Date
        let dateChanged = date.map { disk in fileModificationDate.map { abs(disk.timeIntervalSince($0)) > 0.000_5 } ?? false } ?? false
        return size != image.byteCount || dateChanged
    }

    /// The file was deleted by another app: keep the text, as an unsaved tab named
    /// "name (deleted)", so nothing is lost and Save asks where to put it.
    func markDeletedOnDisk() {
        guard let name = fileURL?.lastPathComponent else { return }
        Log.files.notice("Deleted by another app: \(name, privacy: .private)")
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        fileURL = nil
        restoredTitle = "\(name) (deleted)"
        updateChangeCount(.changeDone)
        workspace?.documentStateDidChange(self)
    }

    /// Reads the file again into a new document that takes this tab's place (same position,
    /// pin and sandbox access) — to switch between the editor and the large-file viewer, or
    /// to read a changed large file again. The file is read first: if that fails (moved,
    /// no permission, not text after all), this tab stays as it is.
    /// Done on the next turn of the run loop (it may be called in the middle of a revert).
    func reopenTab(asText: Bool = false, reportErrors: Bool = false) {
        DispatchQueue.main.async { [self] in reopenTabNow(asText: asText, reportErrors: reportErrors) }
    }

    /// The same, right away. Returns the new document, or nil if the file couldn't be read.
    @discardableResult
    func reopenTabNow(asText: Bool = false, reportErrors: Bool = false) -> TextDocument? {
        guard let url = fileURL else { return nil }
        let key = url.standardizedFileURL
        if asText { Self.openNormallyDespiteSize.insert(key) }
        defer { Self.openNormallyDespiteSize.remove(key) }   // also when reading failed early
        let replacement: TextDocument
        do {
            guard let made = try NSDocumentController.shared.makeDocument(withContentsOf: url, ofType: Self.typeName)
                    as? TextDocument else { return nil }
            replacement = made
        } catch {
            if reportErrors { presentError(error) }
            return nil
        }
        replacement.securityScopedURL = securityScopedURL   // a restored file's access goes with it
        securityScopedURL = nil
        (workspace ?? WorkspaceWindowController.shared).replaceTab(self, with: replacement)
        return replacement
    }

    /// Revert / reload: if the file crossed the large-file size (it grew past it, or shrank
    /// below), the tab reopens in the other viewer.
    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        let wasLarge = isLargeFile, wasImage = isImage
        try super.revert(toContentsOf: url, ofType: typeName)
        if wasLarge != isLargeFile || wasImage || isImage { reopenTab() }
    }

    /// Loads the file again from disk (the cursor stays where it was, as far as possible).
    func reloadFromDisk() throws {
        guard let url = fileURL else { return }
        let selection = editor?.textView.selectedRange()
        try revert(toContentsOf: url, ofType: fileType ?? Self.typeName)
        undoManager?.removeAllActions()          // the old edits don't apply to the new text
        if let selection {
            restoreSelection(location: min(selection.location, (textStorage.string as NSString).length), length: 0)
        }
    }

    /// macOS says another app changed the file.
    override nonisolated func presentedItemDidChange() {
        super.presentedItemDidChange()
        Task { @MainActor in DiskChanges.scheduleCheck() }
    }

    /// Moved or renamed in Finder: AppKit already follows it (the tab's title changes with
    /// it). Into the Trash counts as deleted, which the check notices.
    override nonisolated func presentedItemDidMove(to newURL: URL) {
        super.presentedItemDidMove(to: newURL)
        if Self.isInTrash(newURL) { Task { @MainActor in DiskChanges.scheduleCheck() } }
    }

    /// The encoding a restored untitled tab had (it has no file to detect it from).
    func restoreEncoding(_ encoding: TextEncoding, hasBOM: Bool) {
        self.encoding = encoding
        self.hasBOM = hasBOM
        notifyStateChange()
    }

    /// From the session: whether Save is still blocked by bytes that weren't valid (the
    /// user may have converted the text already, before quitting).
    func restoreInvalidBytes(_ invalid: Bool) {
        hadInvalidBytes = invalid
    }

    func restoreSelection(location: Int, length: Int) {
        guard let textView = editor?.textView else { return }
        let textLength = textStorage.length
        let start = min(max(0, location), textLength)
        textView.setSelectedRange(NSRange(location: start, length: min(max(0, length), textLength - start)))
        if textView.window != nil {
            textView.scrollRangeToVisible(textView.selectedRange())
        } else {
            editor?.pendingScrollToSelection = true   // when the tab is first shown
        }
    }

    /// Sandbox access to the file, opened when the tab came back from the last session
    /// (given back when the tab closes).
    var securityScopedURL: URL?

    override func close() {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        SessionManager.shared.documentWillClose(self)
        HistoryManager.shared.documentWillClose(self)
        workspace?.remove(self)
        if !WorkspaceWindowController.isTerminating { CommandLineBridge.shared.documentClosed(self) }
        super.close()
    }

    // MARK: Workspace (Nimopad's own tabs, in one window or more)

    /// The window this document is a tab in.
    var workspace: WorkspaceWindowController? { WorkspaceWindowController.owner(of: self) }

    override func makeWindowControllers() {
        if editor == nil { editor = EditorViewController(document: self) }
        // Remember where the file is, so the tab can find it if it's moved behind our back.
        if fileURL != nil { _ = sessionBookmark() }
        if workspace == nil { WorkspaceWindowController.targetForNewTab.add(self) }
    }

    override func showWindows() {
        (workspace ?? WorkspaceWindowController.targetForNewTab).show(self)
    }

    /// Save panels and alerts attach to the tab's window.
    override var windowForSheet: NSWindow? { (workspace ?? WorkspaceWindowController.shared).window }

    /// The file's path with links resolved, to find its tab quickly (cached per file URL:
    /// resolving links asks the file system).
    var pathKey: String? {
        guard let url = fileURL else { return nil }
        if let cache = pathKeyCache, cache.url == url { return cache.key }
        let key = Self.pathKey(for: url)
        pathKeyCache = (url, key)
        return key
    }
    private var pathKeyCache: (url: URL, key: String)?

    nonisolated static func pathKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    override var fileURL: URL? {
        didSet {
            guard oldValue != fileURL else { return }
            // AppKit may set this off the main thread; update UI-facing state on main.
            Task { @MainActor [weak self] in
                self?.detectLanguage()
                self?.notifyStateChange()
            }
        }
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        notifyStateChange()
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        notifyStateChange()
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        if isImage {
            completionHandler(Self.error(String(localized: "“\(displayName ?? "This picture")” is open read-only."),
                                         String(localized: "Nimopad shows pictures but doesn't edit them.")))
            return
        }
        if isLargeFile {
            completionHandler(Self.error(String(localized: "“\(displayName ?? "This file")” is open read-only in large-file mode."),
                                         String(localized: "Click “Open as Text” to load the whole file if you need to edit it.")))
            return
        }
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            MainActor.assumeIsolated {
                // Saved: the kept copy is no longer needed; a new path needs a new bookmark.
                SessionManager.shared.stateDidChange()
                if error == nil, saveOperation != .autosaveElsewhereOperation { HistoryManager.shared.documentSaved(self) }
            }
            completionHandler(error)
        }
    }

    /// Large files and pictures are read-only: no Save, Save As, Revert or Print of the (empty) text.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if !isTextTab, let action = item.action,
           [#selector(save(_:)), #selector(saveAs(_:)), #selector(revertToSaved(_:)), #selector(printDocument(_:)),
            #selector(saveTo(_:))].contains(action) {
            return false
        }
        return super.validateUserInterfaceItem(item)
    }

    override init() {
        super.init()
        textStorage.delegate = self
        indentation = EditorSettings.defaultIndentation
    }

    // Unsaved text is kept safe by Nimopad's own "forever tabs" (Part C), not by
    // macOS writing into your files behind your back — the Notepad++ way.
    override class var autosavesInPlace: Bool { false }

    // MARK: Reading

    /// Pictures go to the image viewer, big files to large-file mode; everything else is
    /// read whole (below).
    override nonisolated func read(from url: URL, ofType typeName: String) throws {
        // A picture by its name (a .png that is really text falls through and opens as text).
        if ImageFile.isImageName(url), let picture = ImageFile.load(url) {
            MainActor.assumeIsolated { image = picture; largeFile = nil }
            return
        }
        MainActor.assumeIsolated { image = nil }
        do {
            try readText(from: url, ofType: typeName)
        } catch {
            // Not text: it may still be a picture without the usual name ("logo", "photo.dat").
            guard let picture = ImageFile.load(url) else { throw error }
            MainActor.assumeIsolated { image = picture; largeFile = nil }
        }
    }

    private nonisolated func readText(from url: URL, ofType typeName: String) throws {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        let (asked, threshold, logsInViewer) = MainActor.assumeIsolated {
            // "Open as Text" asks once for one file; the next open is decided by size again.
            (Self.openNormallyDespiteSize.remove(url.standardizedFileURL) != nil, EditorSettings.largeFileThreshold,
             EditorSettings.opensLogsInViewer)
        }
        // Logs open in the log viewer (follow, filter, colours) whatever their size.
        let isLog = logsInViewer && url.pathExtension.lowercased() == "log" && !Self.isMultiByteUnitText(at: url)
        // A line of millions of characters (minified JSON/JS, one-line logs) takes the
        // editor seconds to lay out: those files open in the fast viewer too.
        // (Not UTF-16/32 files: the viewer can't read those, and their bytes aren't lines.)
        var longestLine = 0
        if !asked, size < threshold, size >= Self.longLineLimit, !Self.isMultiByteUnitText(at: url) {
            longestLine = LargeTextFile.longestLineLength(ofFileAt: url) ?? 0
        }
        let useLargeMode = !asked && (size >= threshold || longestLine >= Self.longLineLimit || isLog)
        MainActor.assumeIsolated { openedForLongLine = useLargeMode && size < threshold && !isLog ? longestLine : nil }
        if useLargeMode {
            Log.largeFiles.info("Large-file mode: \(size) bytes, longest line \(longestLine), threshold \(threshold)")
        }
        guard useLargeMode else {
            try super.read(from: url, ofType: typeName)
            MainActor.assumeIsolated { largeFile = nil }
            return
        }
        try MainActor.assumeIsolated {
            let file: LargeTextFile
            do {
                file = try LargeTextFile(url: url)
            } catch LargeFileError.binary {
                throw Self.error(String(localized: "“\(url.lastPathComponent)” looks like a binary file."), String(localized: "Nimopad opens text files and pictures."))
            } catch LargeFileError.unsupportedEncoding(let encoding) {
                throw Self.error(String(localized: "“\(url.lastPathComponent)” is too large to open in \(encoding.label)."),
                                 String(localized: "Large-file mode reads UTF-8 and other single-byte encodings."))
            }
            largeFile = file
            encoding = file.encoding
            hasBOM = file.contentStart > 0
            let sample = file.bytes(in: 0..<min(file.byteCount, 64 * 1024))
            let head = String(decoding: sample, as: UTF8.self)
            lineEnding = LineEnding.detect(in: head) ?? .lf
            language = Language.detect(fileName: url.lastPathComponent, content: String(head.prefix(4_000)))
        }
    }

    /// The file looks like UTF-16 or UTF-32 (judging by its first 64 KB).
    nonisolated static func isMultiByteUnitText(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024), !head.isEmpty else { return false }
        if let encoding = TextCodec.encodingFromBOM(head) { return encoding.isMultiByteUnit }
        return (try? TextCodec.decode(TextCodec.droppingIncompleteUTF8Tail(head)))?.encoding.isMultiByteUnit ?? false
    }

    override nonisolated func read(from data: Data, ofType typeName: String) throws {
        try MainActor.assumeIsolated {
            let decoded: DecodedText
            do {
                decoded = try TextCodec.decode(data)
            } catch TextCodecError.binaryData {
                throw Self.error(String(localized: "“\(fileURL?.lastPathComponent ?? "This file")” looks like a binary file."),
                                 String(localized: "Nimopad opens text files and pictures."))
            } catch TextCodecError.undecodable(let encoding) {
                throw Self.error(String(localized: "“\(fileURL?.lastPathComponent ?? "This file")” can't be read as \(encoding.label)."),
                                 String(localized: "The file may be damaged, or its start marks it as \(encoding.label) by mistake."))
            }
            apply(decoded)
        }
    }

    /// Format ▸ Reopen with Encoding: read the file's bytes again as `newEncoding`.
    func reopen(with newEncoding: TextEncoding) throws {
        guard let url = fileURL else { return }
        let data = try Data(contentsOf: url)
        do {
            apply(try TextCodec.decode(data, as: newEncoding))
        } catch {
            throw Self.error(String(localized: "“\(url.lastPathComponent)” can't be read as \(newEncoding.label)."),
                             String(localized: "Try a different encoding."))
        }
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
    }

    private func apply(_ decoded: DecodedText) {
        encoding = decoded.encoding
        hasBOM = decoded.hasBOM
        hadInvalidBytes = decoded.hadInvalidBytes
        lineEnding = LineEnding.detect(in: decoded.text) ?? .lf
        keepsMixedLineEndings = LineEnding.isMixed(decoded.text)
        indentation = Indentation.detect(in: decoded.text) ?? EditorSettings.defaultIndentation
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: decoded.text)
        detectLanguage()
        notifyStateChange()
    }

    // MARK: Printing

    /// File ▸ Print…: the text in the editor's font, black on white, wrapped to the page.
    /// (NSDocument has no printing of its own: without this, Print stopped the app.)
    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let width = max(info.paperSize.width - info.leftMargin - info.rightMargin, 100)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.isRichText = false
        view.drawsBackground = true
        view.backgroundColor = .white
        view.textColor = .black
        view.font = NSFont(name: EditorSettings.editorFont.fontName, size: min(EditorSettings.editorFont.pointSize, 11))
            ?? .monospacedSystemFont(ofSize: 10, weight: .regular)
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.string = lineEnding == .lf ? textStorage.string : LineEnding.lf.normalize(textStorage.string)
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = displayName ?? "Nimopad"
        return operation
    }

    // MARK: Writing

    override nonisolated func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated {
            if hadInvalidBytes {
                throw Self.error(
                    String(localized: "“\(displayName ?? "This file")” contains bytes that aren't valid \(encoding.label)."),
                    String(localized: "To protect the original file, Nimopad won't overwrite it. Choose Format ▸ Reopen with Encoding to pick the right encoding, or Format ▸ Convert to Encoding ▸ UTF-8 to keep the text as shown."))
            }
            do {
                // Pasted text, text tools and replacements can bring other line breaks in:
                // save with the document's one line ending (a file that came mixed stays as it is).
                let text = keepsMixedLineEndings ? textStorage.string : lineEnding.normalize(textStorage.string)
                return try TextCodec.encode(text, as: encoding, includeBOM: hasBOM)
            } catch {
                throw Self.error(String(localized: "Some characters can't be saved as \(encoding.label)."),
                                 String(localized: "Choose Format ▸ Convert to Encoding ▸ UTF-8, then save again."))
            }
        }
    }

    /// Format ▸ Convert to Encoding. Returns false if some characters can't be stored.
    func convert(to newEncoding: TextEncoding) -> Bool {
        guard TextCodec.canEncode(textStorage.string, as: newEncoding) else { return false }
        encoding = newEncoding
        hasBOM = newEncoding.isUnicode && newEncoding != .utf8
        hadInvalidBytes = false
        updateChangeCount(.changeDone)
        notifyStateChange()
        return true
    }

    func setByteOrderMark(_ on: Bool) {
        guard encoding.isUnicode, on != hasBOM else { return }
        hasBOM = on
        updateChangeCount(.changeDone)
        notifyStateChange()
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        // Let people save as notes.md, config.json, script.sh … not just .txt.
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        return true
    }

    /// Puts `text` into the tab (a new note, a version opened as a tab), in the editor's
    /// font and colours — plain text put straight into the storage would be black on Ink.
    func setText(_ text: String) {
        let attributes = editor?.textView.typingAttributes ?? [:]
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length),
                                      with: NSAttributedString(string: text, attributes: attributes))
    }

    // MARK: Line index upkeep

    nonisolated func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            // `storage` is our own `textStorage`; use the property so Swift can verify thread safety.
            lineIndex.update(textStorage.mutableString, editedRange: editedRange, changeInLength: delta)
            editor?.textStorageDidEdit(at: editedRange.location)
            SessionManager.shared.textDidChange(in: self)
            HistoryManager.shared.textDidChange(in: self)
        }
    }

    // MARK: Helpers

    private func notifyStateChange() {
        NotificationCenter.default.post(name: Self.stateDidChange, object: self)
        if editor != nil { workspace?.documentStateDidChange(self) }
        SessionManager.shared.stateDidChange()
    }

    private static func error(_ description: String, _ suggestion: String) -> NSError {
        NSError(domain: "app.nimopad", code: 1, userInfo: [
            NSLocalizedDescriptionKey: description,
            NSLocalizedRecoverySuggestionErrorKey: suggestion,
        ])
    }
}
