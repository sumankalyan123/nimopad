import AppKit
import SwiftUI

/// Right side of the workspace: tab bar on top, the active editor, status bar at the bottom.
@MainActor
final class WorkspaceContentViewController: NSViewController {
    let tabBar = TabBarView()
    let statusBar = StatusBarView()
    private let editorHost = NSView()
    private let welcome = NSHostingView(rootView: WelcomeView(recent: []))
    private(set) weak var visibleEditor: EditorViewController?
    /// True when no tab is open and the welcome screen is showing.
    var isShowingWelcome: Bool { !welcome.isHidden }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        for subview in [tabBar, editorHost, statusBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        welcome.translatesAutoresizingMaskIntoConstraints = false
        welcome.isHidden = true
        editorHost.addSubview(welcome)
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
            welcome.topAnchor.constraint(equalTo: editorHost.topAnchor),
            welcome.bottomAnchor.constraint(equalTo: editorHost.bottomAnchor),
            welcome.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor),
            welcome.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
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
        welcome.isHidden = editor != nil
        if editor == nil { refreshWelcome() }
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

    private func refreshWelcome() {
        let workspace = WorkspaceWindowController.shared
        welcome.rootView = WelcomeView(
            recent: NSDocumentController.shared.recentDocumentURLs,
            onNewTab: { NSDocumentController.shared.newDocument(nil) },
            onOpenFile: { NSDocumentController.shared.openDocument(nil) },
            onOpenFolder: { workspace.openFolderPanel(nil) },
            onOpenRecent: { workspace.open($0) },
            onCommandPalette: { workspace.showCommandPalette(nil) })
    }
}

/// The horizontal tab bar. Pinned tabs come first and show a pin. The preview tab's title
/// is in italics. Unsaved tabs show ● (which turns into × on hover).
@MainActor
final class TabBarView: NSView {
    static let height: CGFloat = 44
    weak var workspace: WorkspaceWindowController?
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let addButton = NSButton()
    let previewButton = TabBarView.toolButton("eye", help: "Markdown Preview (⇧⌘M)", action: #selector(EditorViewController.toggleMarkdownPreview(_:)))
    let paletteButton = TabBarView.toolButton("command", help: "Command Palette (⇧⌘P)", action: #selector(WorkspaceWindowController.showCommandPalette(_:)))
    let sidebarButton = TabBarView.toolButton("sidebar.left", help: "Show or Hide Sidebar (⌃⌘S)", action: #selector(WorkspaceWindowController.toggleWorkspaceSidebar(_:)))
    private(set) var tabViews: [TabItemView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.alignment = .centerY
        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stack)
        scrollView.documentView = documentView
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        // The tab bar sits under the transparent title bar on purpose; don't let AppKit
        // push the tabs down to "clear" it (that hid them and made them unclickable).
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scrollView.verticalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        addButton.isBordered = false
        addButton.bezelStyle = .accessoryBarAction
        addButton.target = nil
        addButton.action = #selector(NSDocumentController.newDocument(_:))
        addButton.toolTip = "New Tab (⌘N)"
        let tools = NSStackView(views: [addButton, Self.divider(), previewButton, paletteButton, sidebarButton])
        tools.orientation = .horizontal
        tools.spacing = 2
        tools.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tools)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            leadingInset,
            scrollView.trailingAnchor.constraint(equalTo: tools.leadingAnchor, constant: -4),
            tools.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            tools.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 26),
            addButton.heightAnchor.constraint(equalToConstant: 26),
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

    /// Room for the traffic lights when the sidebar is hidden.
    private lazy var leadingInset = scrollView.leadingAnchor.constraint(equalTo: leadingAnchor)

    override func layout() {
        super.layout()
        // When the tab bar reaches the window's left edge (sidebar hidden), keep clear of
        // the close/minimise/zoom buttons.
        guard let window, let zoom = window.standardWindowButton(.zoomButton) else { return }
        let buttonsEnd = zoom.convert(zoom.bounds, to: self).maxX
        let inset = max(0, buttonsEnd + 10)
        if abs(leadingInset.constant - inset) > 0.5 { leadingInset.constant = inset }
    }

    // Empty space in the tab bar drags the window (it lives in the title bar row);
    // double-click zooms, like any title bar.
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { super.mouseUp(with: event) }
    }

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
        // One view per document (kept across reloads) so tabs can animate in, out and
        // into new positions instead of just changing their labels.
        let animate = window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var byDocument: [ObjectIdentifier: TabItemView] = [:]
        for view in tabViews { if let document = view.document { byDocument[ObjectIdentifier(document)] = view } }
        let keep = Set(tabs.map(ObjectIdentifier.init))

        // Closed tabs: fade and shrink away, then leave.
        for view in tabViews where view.document.map({ !keep.contains(ObjectIdentifier($0)) }) ?? true {
            stack.removeArrangedSubview(view)
            if animate {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.16
                    view.animator().alphaValue = 0
                }, completionHandler: { MainActor.assumeIsolated { view.removeFromSuperview() } })
            } else {
                view.removeFromSuperview()
            }
        }
        var ordered: [TabItemView] = []
        var added: [TabItemView] = []
        for document in tabs {
            if let view = byDocument[ObjectIdentifier(document)] {
                ordered.append(view)
            } else {
                let view = TabItemView()
                view.bar = self
                ordered.append(view)
                added.append(view)
            }
        }
        // Put arranged subviews in tab order (insert new ones, move moved ones).
        for (index, view) in ordered.enumerated() {
            if stack.arrangedSubviews.firstIndex(of: view) != index {
                if view.superview === stack { stack.removeArrangedSubview(view) }
                stack.insertArrangedSubview(view, at: min(index, stack.arrangedSubviews.count))
            }
        }
        tabViews = ordered
        for (item, document) in zip(tabViews, tabs) {
            item.configure(document: document, isActive: document === active, isPreview: document === preview)
        }
        if animate {
            for view in added { view.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.allowsImplicitAnimation = true
                for view in added { view.animator().alphaValue = 1 }
                stack.layoutSubtreeIfNeeded()
            }
        }
        updateToolButtons(active: active)
        if let active, let view = tabViews.first(where: { $0.document === active }) {
            DispatchQueue.main.async { view.scrollToVisible(view.bounds) }
        }
    }

    /// Enables/highlights the Markdown preview button for the active tab.
    func updateToolButtons(active: TextDocument?) {
        let canPreview = active?.language.family == .markdown
        let showing = active?.editor?.isShowingPreview == true
        previewButton.isEnabled = canPreview || showing
        previewButton.contentTintColor = showing ? Theme.current(for: effectiveAppearance).accent : .secondaryLabelColor
        previewButton.toolTip = canPreview ? "Markdown Preview (⇧⌘M)" : "Markdown Preview — open a Markdown file"
    }

    private static func toolButton(_ symbol: String, help: String, action: Selector) -> NSButton {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.target = nil
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 28),
            button.heightAnchor.constraint(equalToConstant: 26),
        ])
        return button
    }

    private static func divider() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return line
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
    private let fileIcon = NSImageView()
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
        let row = NSStackView(views: [fileIcon, titleField, pinIcon, closeButton])
        row.orientation = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(lessThanOrEqualToConstant: 230),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            fileIcon.widthAnchor.constraint(equalToConstant: 15),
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
        fileIcon.image = FileIcon.image(for: document.fileURL ?? URL(fileURLWithPath: "/\(title).\(document.language.extensions.sorted().first ?? "txt")"), size: 11)
        fileIcon.alphaValue = isActive ? 1 : 0.75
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

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        let rect = bounds.insetBy(dx: 0.5, dy: 1.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if isActive {
            // A raised pill: soft shadow, hairline border, the editor's background colour.
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(theme.isDark ? 0.45 : 0.10)
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
            theme.activeTabBackground.setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            theme.separator.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(theme.isDark ? 0.08 : 0.05).setFill()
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
