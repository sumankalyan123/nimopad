import AppKit

/// Right side of the workspace: tab bar on top, the active editor, status bar at the bottom.
@MainActor
final class WorkspaceContentViewController: NSViewController {
    let tabBar = TabBarView()
    let statusBar = StatusBarView()
    private let editorHost = NSView()
    private let emptyLabel = NSTextField(labelWithString: "No open tabs — press ⌘N for a new one, or ⇧⌘O to open a folder.")
    private(set) weak var visibleEditor: EditorViewController?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        for subview in [tabBar, editorHost, statusBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.textColor = .secondaryLabelColor
        editorHost.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: TabBarView.height),
            editorHost.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            editorHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            editorHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            editorHost.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26),
            emptyLabel.centerXAnchor.constraint(equalTo: editorHost.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: editorHost.centerYAnchor),
        ])
        view = root
    }

    /// Swaps the visible editor (nil = no tabs open).
    func show(editor: EditorViewController?) {
        _ = view
        if let current = visibleEditor, current !== editor {
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        visibleEditor = editor
        emptyLabel.isHidden = editor != nil
        guard let editor, editor.view.superview !== editorHost else { return }
        addChild(editor)
        let editorView = editor.view
        editorView.translatesAutoresizingMaskIntoConstraints = false
        editorHost.addSubview(editorView)
        NSLayoutConstraint.activate([
            editorView.topAnchor.constraint(equalTo: editorHost.topAnchor),
            editorView.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor),
            editorView.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
            editorView.bottomAnchor.constraint(equalTo: editorHost.bottomAnchor),
        ])
        editorHost.layoutSubtreeIfNeeded()
    }
}

/// The horizontal tab bar. Pinned tabs come first and show a pin. The preview tab's title
/// is in italics. Unsaved tabs show ● (which turns into × on hover).
@MainActor
final class TabBarView: NSView {
    static let height: CGFloat = 36
    weak var workspace: WorkspaceWindowController?
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let addButton = NSButton()
    private(set) var tabViews: [TabItemView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 0, right: 6)
        stack.alignment = .bottom
        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stack)
        scrollView.documentView = documentView
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        addButton.isBordered = false
        addButton.bezelStyle = .accessoryBarAction
        addButton.target = nil
        addButton.action = #selector(NSDocumentController.newDocument(_:))
        addButton.toolTip = "New Tab (⌘N)"
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(addButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -2),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            addButton.widthAnchor.constraint(equalToConstant: 24),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor),
            stack.topAnchor.constraint(equalTo: documentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
        ])
        registerForDraggedTypes([TabItemView.dragType])
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        theme.tabBarBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        theme.separator.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        tabViews.forEach { $0.needsDisplay = true }
    }

    func reload(tabs: [TextDocument], active: TextDocument?, preview: TextDocument?) {
        // Reuse views where possible so hover state and positions don't flicker.
        while tabViews.count > tabs.count { tabViews.removeLast().removeFromSuperview() }   // also leaves the stack
        while tabViews.count < tabs.count {
            let item = TabItemView()
            item.bar = self
            tabViews.append(item)
            stack.addArrangedSubview(item)
        }
        for (item, document) in zip(tabViews, tabs) {
            item.configure(document: document, isActive: document === active, isPreview: document === preview)
        }
        if let active, let view = tabViews.first(where: { $0.document === active }) {
            DispatchQueue.main.async { view.scrollToVisible(view.bounds) }
        }
    }

    // MARK: Drag to reorder

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .move }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .move }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = sender.draggingPasteboard.string(forType: TabItemView.dragType),
              let dragged = tabViews.first(where: { $0.document?.sessionID.uuidString == id })?.document else { return false }
        let point = stack.convert(sender.draggingLocation, from: nil)
        let index = tabViews.firstIndex { point.x < $0.frame.midX } ?? tabViews.count
        let current = tabViews.firstIndex { $0.document === dragged } ?? 0
        workspace?.move(dragged, to: index > current ? index - 1 : index)
        return true
    }
}

/// One tab in the bar.
@MainActor
final class TabItemView: NSView, NSDraggingSource {
    static let dragType = NSPasteboard.PasteboardType("app.nimopad.tab")
    weak var bar: TabBarView?
    private(set) weak var document: TextDocument?
    private let titleField = NSTextField(labelWithString: "")
    private let pinIcon = NSImageView()
    private let closeButton = NSButton()
    private var isActive = false
    private var isPreview = false
    private var isHovered = false { didSet { updateCloseButton(); needsDisplay = true } }
    private var mouseDownPoint: NSPoint?

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.font = .systemFont(ofSize: 12)
        pinIcon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        pinIcon.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        pinIcon.contentTintColor = .secondaryLabelColor
        closeButton.isBordered = false
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.setAccessibilityLabel("Close tab")
        let row = NSStackView(views: [pinIcon, titleField, closeButton])
        row.orientation = .horizontal
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabBarView.height - 5),
            widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func configure(document: TextDocument, isActive: Bool, isPreview: Bool) {
        self.document = document
        self.isActive = isActive
        self.isPreview = isPreview
        let title = document.displayName ?? "Untitled"
        let font = NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular)
        titleField.font = isPreview ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
        titleField.stringValue = title
        titleField.textColor = isActive ? .labelColor : .secondaryLabelColor
        pinIcon.isHidden = !document.isPinned
        toolTip = document.fileURL?.path ?? title
        setAccessibilityLabel(title + (document.isDocumentEdited ? ", unsaved" : "") + (document.isPinned ? ", pinned" : ""))
        setAccessibilityValue(isActive)
        updateCloseButton()
        needsDisplay = true
    }

    var title: String { titleField.stringValue }
    var showsPin: Bool { !pinIcon.isHidden }
    var isItalic: Bool { titleField.font?.fontDescriptor.symbolicTraits.contains(.italic) ?? false }

    private func updateCloseButton() {
        guard let document else { return }
        let edited = document.isDocumentEdited
        if edited && !isHovered {
            closeButton.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unsaved")
            closeButton.symbolConfiguration = .init(pointSize: 7, weight: .regular)
        } else {
            closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
            closeButton.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        }
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.isHidden = document.isPinned && !edited || (!edited && !isHovered && !isActive)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0).offsetBy(dx: 0, dy: 0), xRadius: 7, yRadius: 7)
        if isActive {
            theme.activeTabBackground.setFill()
            shape.fill()
            theme.separator.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            theme.accent.setFill()
            NSRect(x: 10, y: bounds.maxY - 2, width: bounds.width - 20, height: 2).fill()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            shape.fill()
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        guard let document else { return }
        bar?.workspace?.activate(document)
        if event.clickCount == 2 { bar?.workspace?.makePermanent(document) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let document,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        mouseDownPoint = nil
        let item = NSPasteboardItem()
        item.setString(document.sessionID.uuidString, forType: Self.dragType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(bounds, contents: bitmapImageRepForCachingDisplay(in: bounds).map { rep -> NSImage in
            cacheDisplay(in: bounds, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            return image
        })
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    override func otherMouseDown(with event: NSEvent) {
        // Middle-click closes, like in browsers.
        if event.buttonNumber == 2, let document { bar?.workspace?.close(document) }
    }

    @objc private func closeClicked() {
        if let document { bar?.workspace?.close(document, force: true) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let document, let workspace = bar?.workspace else { return nil }
        return TabMenu.menu(for: document, workspace: workspace)
    }
}

/// The right-click menu for a tab (tab bar and sidebar share it).
@MainActor
enum TabMenu {
    static func menu(for document: TextDocument, workspace: WorkspaceWindowController) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ handler: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, handler: handler))
        }
        add(document.isPinned ? "Unpin Tab" : "Pin Tab") { workspace.togglePin(document) }
        if workspace.isPreview(document) { add("Keep Open") { workspace.makePermanent(document) } }
        menu.addItem(.separator())
        add("Close Tab") { workspace.close(document, force: true) }
        add("Close Other Tabs") { workspace.closeOthers(than: document) }
        add("Close Tabs to the Right") { workspace.closeToTheRight(of: document) }
        if let url = document.fileURL {
            menu.addItem(.separator())
            add("Reveal in Sidebar") { workspace.showSidebar(); workspace.sidebar.reveal(url: url) }
            add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            add("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Not used") }
    @objc private func run() { handler() }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
