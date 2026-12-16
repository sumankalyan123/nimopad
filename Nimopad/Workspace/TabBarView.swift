import AppKit
import SwiftUI

/// Right side of the workspace: tab bar on top, the active editor, status bar at the bottom.
@MainActor
final class WorkspaceContentViewController: NSViewController {
    let toolStrip = ToolStripView()
    /// Find in Files results, under the editor (hidden until ⇧⌘F).
    let findPanel = FindInFilesPanel()
    private let findPanelHandle = PanelResizeHandle()
    private var findPanelHeight: NSLayoutConstraint!
    /// The editor ends at the panel while it shows, at the status bar while it's hidden.
    /// (Squeezing the hidden panel to 0 pt broke its own constraints — 14 Xcode warnings.)
    private var editorAbovePanel: NSLayoutConstraint!
    private var editorAboveStatusBar: NSLayoutConstraint!
    var isShowingFindPanel: Bool { !findPanel.isHidden }
    let tabBar = TabBarView()
    let statusBar = StatusBarView()
    /// The editor area: one side, or two side by side.
    let editorArea = EditorAreaView()
    private var editorHost: NSView { editorArea }
    private let welcome = NSHostingView(rootView: WelcomeView(recent: []))
    /// The editor on the side that has the focus.
    private(set) weak var visibleEditor: EditorViewController?
    /// The side with the focus (0 left, 1 right).
    private(set) var focusedPane = 0
    var isSplit: Bool { editorArea.isSplit }
    /// The tool strip sits in the title bar row with the tabs below it; when it's hidden
    /// (View ▸ Hide Toolbar) the tabs move up into the title bar row.
    private var toolStripHeight: NSLayoutConstraint!
    private var tabBarHeight: NSLayoutConstraint!
    /// The editor starts under the tab row, or right under the toolbar while the tab row is
    /// hidden. (Squeezing the hidden row to 0 pt fought its 30 pt tabs: 200+ warnings.)
    private var editorBelowTabs: NSLayoutConstraint!
    private var editorBelowToolbar: NSLayoutConstraint!
    var tabsInTitleBar: Bool { toolStrip.isHidden }
    /// With no tab open (and the toolbar showing) the tab row is hidden: the start screen
    /// sits right under the toolbar instead of under an empty strip.
    var showsTabRow: Bool { !tabBar.isHidden }
    /// True when no tab is open and the welcome screen is showing.
    var isShowingWelcome: Bool { !welcome.isHidden }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        for subview in [toolStrip, tabBar, editorHost, findPanel, findPanelHandle, statusBar] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        welcome.translatesAutoresizingMaskIntoConstraints = false
        // The start screen fits itself to the space; it must never hold the window wide.
        welcome.sizingOptions = []
        welcome.isHidden = true
        editorHost.addSubview(welcome)
        // Visible: the strip's own height (one row, or more in a narrow window). Hidden: 0.
        toolStripHeight = toolStrip.heightAnchor.constraint(equalToConstant: 0)
        tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: TabBarView.belowToolbarHeight)
        NSLayoutConstraint.activate([
            toolStrip.topAnchor.constraint(equalTo: root.topAnchor),
            toolStrip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolStrip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: toolStrip.bottomAnchor),
            tabBarHeight,
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            editorHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            editorHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findPanel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            findPanel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findPanel.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            findPanelHandle.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            findPanelHandle.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findPanelHandle.centerYAnchor.constraint(equalTo: findPanel.topAnchor),
            findPanelHandle.heightAnchor.constraint(equalToConstant: 7),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26),
            welcome.topAnchor.constraint(equalTo: editorHost.topAnchor),
            welcome.bottomAnchor.constraint(equalTo: editorHost.bottomAnchor),
            welcome.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor),
            welcome.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
        ])
        editorBelowTabs = editorHost.topAnchor.constraint(equalTo: tabBar.bottomAnchor)
        editorBelowToolbar = editorHost.topAnchor.constraint(equalTo: toolStrip.bottomAnchor)
        editorBelowTabs.isActive = true
        findPanelHeight = findPanel.heightAnchor.constraint(equalToConstant: 260)
        findPanelHeight.isActive = true
        editorAbovePanel = editorHost.bottomAnchor.constraint(equalTo: findPanel.topAnchor)
        editorAboveStatusBar = editorHost.bottomAnchor.constraint(equalTo: statusBar.topAnchor)
        editorAboveStatusBar.isActive = true
        findPanel.isHidden = true
        findPanelHandle.isHidden = true
        findPanelHandle.onDrag = { [weak self] delta in
            guard let self else { return }
            let maxHeight = max(160, self.view.bounds.height - 220)
            let height = min(max(self.findPanelHeight.constant + delta, 120), maxHeight)
            self.findPanelHeight.constant = height
            UserDefaults.standard.set(Double(height), forKey: "findPanelHeight")
        }
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(toolStripConfigDidChange),
                                               name: ToolStripConfig.didChange, object: nil)
        applyToolStripVisibility()
    }

    @objc private func toolStripConfigDidChange() { applyToolStripVisibility() }

    /// Where the tab bar is (bottom edge measured from the window top, its height, and
    /// whether it's up in the title bar), so the sidebar can line its filter box up with it.
    var onTabBarLayout: ((CGFloat, CGFloat, Bool) -> Void)?
    private var lastTabBarLayout: (CGFloat, CGFloat, Bool)?

    /// The first layout can run before the window exists (and nothing may change after
    /// that, e.g. with no tabs open): report again once the window is on screen.
    override func viewDidAppear() {
        super.viewDidAppear()
        lastTabBarLayout = nil
        view.needsLayout = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let window = view.window, let contentHeight = window.contentView?.bounds.height else { return }
        // A hidden tab row counts as no row: its place is the toolbar's bottom edge.
        let layout: (CGFloat, CGFloat, Bool)
        if tabBar.isHidden {
            let strip = toolStrip.convert(toolStrip.bounds, to: nil)
            layout = (contentHeight - strip.minY, 0, false)
        } else {
            let frame = tabBar.convert(tabBar.bounds, to: nil)
            layout = (contentHeight - frame.minY, frame.height, tabsInTitleBar)
        }
        if let last = lastTabBarLayout, abs(last.0 - layout.0) < 0.5, abs(last.1 - layout.1) < 0.5, last.2 == layout.2 { return }
        lastTabBarLayout = layout
        onTabBarLayout?(layout.0, layout.1, layout.2)
    }

    /// Shows or hides the Find in Files panel (its height is remembered).
    func setFindPanelVisible(_ visible: Bool) {
        _ = view
        if visible { findPanel.showFadingIn() } else { findPanel.isHidden = true }
        findPanelHandle.isHidden = !visible
        let saved = UserDefaults.standard.double(forKey: "findPanelHeight")
        if visible { findPanelHeight.constant = saved >= 120 ? saved : 260 }
        // Deactivate first so the two never fight.
        (visible ? editorAboveStatusBar : editorAbovePanel).isActive = false
        (visible ? editorAbovePanel : editorAboveStatusBar).isActive = true
    }

    private func applyToolStripVisibility() {
        let visible = ToolStripConfig.isVisible
        toolStrip.isHidden = !visible
        toolStripHeight.isActive = !visible
        updateTabRow()
    }

    /// The tab row shows when there are tabs, or when it's the title bar (toolbar hidden).
    private func updateTabRow() {
        let toolbar = ToolStripConfig.isVisible
        let hidden = toolbar && visibleEditor == nil
        tabBar.isHidden = hidden
        tabBarHeight.constant = toolbar ? TabBarView.belowToolbarHeight : TabBarView.height
        // Deactivate first so the two never fight.
        (hidden ? editorBelowTabs : editorBelowToolbar).isActive = false
        (hidden ? editorBelowToolbar : editorBelowTabs).isActive = true
        toolStrip.drawsBottomLine = hidden
        tabBar.needsLayout = true
    }

    /// Shows `editor` on the side that has the focus (nil = no tabs open: the start screen).
    func show(editor: EditorViewController?) {
        _ = view
        guard let editor else {
            for pane in editorArea.panes { if let shown = pane.editor { detach(shown, from: pane) } }
            editorArea.setSplit(false)
            focusedPane = 0
            didChangeEditors()
            return
        }
        place(editor, in: editorArea.panes[focusedPane])
        didChangeEditors()
        editorHost.layoutSubtreeIfNeeded()
    }

    /// Shows one editor, or two side by side, and gives one side the focus.
    func arrange(left: EditorViewController, right: EditorViewController?, focusedPane: Int) {
        _ = view
        let staying = [left, right].compactMap { $0 }
        for pane in editorArea.panes {
            if let shown = pane.editor, !staying.contains(where: { $0 === shown }) { detach(shown, from: pane) }
            pane.editor = nil
        }
        editorArea.setSplit(right != nil)
        place(left, in: editorArea.panes[0])
        if let right { place(right, in: editorArea.panes[1]) }
        self.focusedPane = right == nil ? 0 : focusedPane
        didChangeEditors()
        editorHost.layoutSubtreeIfNeeded()
    }

    /// Moves the focus to the other side (the editors stay where they are).
    func focus(pane index: Int) {
        guard editorArea.isSplit, index != focusedPane else { return }
        focusedPane = index
        didChangeEditors()
    }

    /// The editor shown on a side.
    func editor(inPane index: Int) -> EditorViewController? {
        index == 1 && !editorArea.isSplit ? nil : editorArea.panes[index].editor
    }

    /// Whether the side (0 or 1) is dimmed (tests).
    func isPaneDimmed(_ index: Int) -> Bool { editorArea.panes[index].isDimmed }

    private func place(_ editor: EditorViewController, in pane: EditorPaneView) {
        if let current = pane.editor, current !== editor { detach(current, from: pane) }
        // (From the other side: it moves.)
        for other in editorArea.panes where other !== pane && other.editor === editor { other.editor = nil }
        pane.editor = editor
        if editor.parent !== self { addChild(editor) }
        if editor.view.superview !== pane { pane.install(editor.view) }
    }

    private func detach(_ editor: EditorViewController, from pane: EditorPaneView) {
        if pane.editor === editor { pane.editor = nil }
        editor.view.removeFromSuperview()
        editor.removeFromParent()
    }

    private func didChangeEditors() {
        visibleEditor = editorArea.panes[focusedPane].editor
        for (index, pane) in editorArea.panes.enumerated() { pane.isDimmed = editorArea.isSplit && index != focusedPane }
        welcome.isHidden = visibleEditor != nil
        statusBar.showsContent = visibleEditor != nil
        updateTabRow()
        if visibleEditor == nil { refreshWelcome() }
    }

    /// Whether the start screen offers folders (tests).
    var welcomeShowsFolders: Bool { welcome.rootView.showsFolders }

    /// Redraws the start screen if it's showing (the sidebar came or went, a folder opened…).
    func refreshWelcomeIfShowing() {
        if !welcome.isHidden { refreshWelcome() }
    }

    private func refreshWelcome() {
        // (Its own window's: the start screen of a new window may be built before it's in front.)
        guard let workspace = tabBar.workspace ?? WorkspaceWindowController.sharedIfCreated else { return }
        welcome.rootView = WelcomeView(
            recent: NSDocumentController.shared.recentDocumentURLs,
            // The sidebar's "Open a folder" card already offers folders.
            showsFolders: !(workspace.isSidebarVisible && workspace.folders.isEmpty),
            onNewTab: { NSDocumentController.shared.newDocument(nil) },
            onOpenFile: { NSDocumentController.shared.openDocument(nil) },
            onOpenFolder: { workspace.openFolderPanel(nil) },
            onOpenRecent: { workspace.open($0) },
            onCommandPalette: { workspace.showCommandPalette(nil) },
            onWhatsNew: { WhatsNewWindowController.shared.showAll() })
    }
}

/// The thin strip on the Find in Files panel's top edge: drag it to resize the panel.
final class PanelResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var last: NSPoint?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) {
        guard let start = last else { return }
        let point = event.locationInWindow
        onDrag?(point.y - start.y)      // window coordinates: up is positive = taller panel
        last = point
    }
    override func mouseUp(with event: NSEvent) { last = nil }
}

/// The horizontal tab bar. Pinned tabs come first and show a pin. The preview tab's title
/// is in italics. Unsaved tabs show ● (which turns into × on hover).
@MainActor
final class TabBarView: NSView {
    /// In the title bar row (toolbar hidden) / under the toolbar.
    static let height: CGFloat = 44
    static let belowToolbarHeight: CGFloat = 36
    weak var workspace: WorkspaceWindowController?
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let addButton = NSButton()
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
        addButton.toolTip = String(localized: "New Tab (⌘N)")
        addButton.contentTintColor = .secondaryLabelColor
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(addButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            leadingInset,
            // + follows the last tab (as in browsers) and stops at the right edge; the tabs
            // scroll when they don't fit.
            addButton.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 2),
            addButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            fitTabs,
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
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
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(String(localized: "Tabs"))
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// The tabs' area is as wide as the tabs (weaker than the right-edge limit).
    private lazy var fitTabs: NSLayoutConstraint = {
        let constraint = scrollView.widthAnchor.constraint(equalTo: scrollView.documentView!.widthAnchor)
        constraint.priority = .init(200)
        return constraint
    }()

    /// Where the + button is (for tests).
    var addButtonFrame: NSRect { addButton.frame }

    /// Room for the traffic lights when the sidebar is hidden.
    private lazy var leadingInset = scrollView.leadingAnchor.constraint(equalTo: leadingAnchor)

    override func layout() {
        super.layout()
        // When the tab bar reaches the window's left edge (sidebar hidden), keep clear of
        // the close/minimise/zoom buttons.
        guard let window, let zoom = window.standardWindowButton(.zoomButton) else { return }
        let buttons = zoom.convert(zoom.bounds, to: self)
        // Only when the buttons are actually in our row (not when a toolbar sits above us).
        let sharesRow = buttons.maxY > bounds.minY && buttons.minY < bounds.maxY
        let inset = sharesRow ? max(0, buttons.maxX + 10) : 0
        // Constraint changes made during a layout pass are only picked up by the next one.
        if abs(leadingInset.constant - inset) > 0.5 { DispatchQueue.main.async { [self] in leadingInset.constant = inset } }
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
        // Put arranged subviews in tab order (insert new ones, move moved ones). Usually
        // nothing moved: check that in one pass first (300 tabs × a search each was slow).
        if stack.arrangedSubviews != ordered {
            for (index, view) in ordered.enumerated() {
                let arranged = stack.arrangedSubviews
                if index >= arranged.count || arranged[index] !== view {
                    if view.superview === stack { stack.removeArrangedSubview(view) }
                    stack.insertArrangedSubview(view, at: min(index, stack.arrangedSubviews.count))
                }
            }
        }
        tabViews = ordered
        for (item, document) in zip(tabViews, tabs) {
            item.configure(document: document, isActive: document === active, isPreview: document === preview,
                           isOtherSide: document === workspace?.otherSideDocument,
                           isSelected: workspace?.isTabSelected(document) ?? false)
        }
        // Animate a tab or two coming in; hundreds at once (a restore) just appear.
        if animate, !added.isEmpty, added.count <= 4 {
            for view in added { view.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.allowsImplicitAnimation = true
                for view in added { view.animator().alphaValue = 1 }
                stack.layoutSubtreeIfNeeded()
            }
        }
        if let active, let view = tabViews.first(where: { $0.document === active }) {
            DispatchQueue.main.async { view.scrollToVisible(view.bounds) }
        }
    }

    /// Only the active tab changed (switching tabs): restyle the two tabs involved instead
    /// of every tab.
    func updateActive(_ active: TextDocument?, preview: TextDocument?) {
        let otherSide = workspace?.otherSideDocument
        for view in tabViews {
            guard let document = view.document else { continue }
            let shouldBeActive = document === active
            let selected = workspace?.isTabSelected(document) ?? false
            if view.isActiveTab != shouldBeActive || view.isPreviewTab != (document === preview)
                || view.isOtherSideTab != (document === otherSide) || view.isSelectedTab != selected {
                view.configure(document: document, isActive: shouldBeActive, isPreview: document === preview,
                               isOtherSide: document === otherSide, isSelected: selected)
            }
        }
        if let active, let view = tabViews.first(where: { $0.document === active }) {
            DispatchQueue.main.async { view.scrollToVisible(view.bounds) }
        }
    }

    // MARK: Drag to reorder

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .move }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .move }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = sender.draggingPasteboard.string(forType: TabItemView.dragType) else { return false }
        let point = stack.convert(sender.draggingLocation, from: nil)
        let index = tabViews.firstIndex { point.x < $0.frame.midX } ?? tabViews.count
        guard let dragged = tabViews.first(where: { $0.document?.sessionID.uuidString == id })?.document else {
            // A tab from another window: it moves here, where it was dropped.
            guard let workspace, let document = WorkspaceWindowController.allTabs.first(where: { $0.sessionID.uuidString == id }),
                  let owner = WorkspaceWindowController.owner(of: document), owner !== workspace else { return false }
            owner.move([document], to: workspace, at: index)
            workspace.window?.makeKeyAndOrderFront(nil)
            return true
        }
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
    /// Showing on the side of a split view that doesn't have the focus.
    private var isOtherSide = false
    /// Picked with ⌘-click or ⇧-click, with others, for closing or pinning together.
    private var isSelected = false
    var isActiveTab: Bool { isActive }
    var isPreviewTab: Bool { isPreview }
    var isOtherSideTab: Bool { isOtherSide }
    var isSelectedTab: Bool { isSelected }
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
        closeButton.setAccessibilityLabel(String(localized: "Close tab"))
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
        // VoiceOver: each tab is a "radio button" in the tab group — press to switch to it,
        // and a "Close Tab" action (VO-Command-Space) closes it.
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let document else { return false }
        bar?.workspace?.activate(document)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard document != nil else { return nil }
        return [NSAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let document = self.document else { return false }
                self.bar?.workspace?.close(document)
                return true
            }
        }]
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func configure(document: TextDocument, isActive: Bool, isPreview: Bool, isOtherSide: Bool = false, isSelected: Bool = false) {
        self.document = document
        self.isActive = isActive
        self.isPreview = isPreview
        self.isOtherSide = isOtherSide
        self.isSelected = isSelected
        let title = document.displayName ?? "Untitled"
        let font = NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular)
        titleField.font = isPreview ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
        titleField.stringValue = title
        titleField.textColor = isActive || isOtherSide || isSelected ? .labelColor : .secondaryLabelColor
        let icon = document.isPrivate ? Self.privateImage
            : FileIcon.image(for: document.fileURL ?? URL(fileURLWithPath: "/\(title).\(document.language.extensions.sorted().first ?? "txt")"), size: 11)
        if fileIcon.image !== icon { fileIcon.image = icon }   // (setting an image is slow)
        fileIcon.alphaValue = isActive || isOtherSide ? 1 : 0.75
        pinIcon.isHidden = !document.isPinned
        toolTip = document.fileURL?.path ?? title
        setAccessibilityLabel(title + (document.isDocumentEdited ? ", unsaved" : "") + (document.isPinned ? ", pinned" : "")
                              + (document.isPrivate ? ", private" : ""))
        setAccessibilityValue(isActive)
        if isOtherSide { setAccessibilityHelp(String(localized: "Showing on the other side")) }
        else if isSelected { setAccessibilityHelp(String(localized: "Selected")) }
        else { setAccessibilityHelp(nil) }
        updateCloseButton()
        needsDisplay = true
    }

    private static let privateImage = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Private")?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
    private static let unsavedImage = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unsaved")?
        .withSymbolConfiguration(.init(pointSize: 7, weight: .regular))
    private static let closeImage = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))

    var title: String { titleField.stringValue }
    var showsPin: Bool { !pinIcon.isHidden }
    var isItalic: Bool { titleField.font?.fontDescriptor.symbolicTraits.contains(.italic) ?? false }

    private func updateCloseButton() {
        guard let document else { return }
        let edited = document.isDocumentEdited
        let image = edited && !isHovered ? Self.unsavedImage : Self.closeImage
        if closeButton.image !== image { closeButton.image = image }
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
        } else if isSelected {
            // Picked with ⌘-click: tinted with the accent colour.
            NSColor.controlAccentColor.withAlphaComponent(theme.isDark ? 0.24 : 0.14).setFill()
            shape.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.45).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        } else if isOtherSide {
            // Showing on the other side: the same pill, flat and fainter.
            theme.activeTabBackground.withAlphaComponent(isHovered ? 0.85 : 0.6).setFill()
            shape.fill()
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
        guard let document, let workspace = bar?.workspace else { return }
        // ⌘-click picks tabs one by one, ⇧-click a run of them (the active tab stays).
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) { workspace.toggleTabSelection(document); return }
        if modifiers.contains(.shift) { workspace.selectTabs(through: document); return }
        workspace.activate(document)
        if event.clickCount == 2 { workspace.makePermanent(document) }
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

    /// Let go outside every Nimopad window: the tab gets a window of its own, there.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == [], let document, let workspace = bar?.workspace, workspace.tabs.count > 1,
              !NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }),
              let window = workspace.moveToNewWindow([document])?.window else { return }
        // The tab bar's top left where the tab was let go.
        window.setFrameTopLeftPoint(NSPoint(x: screenPoint.x - 120, y: screenPoint.y + 14))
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
        // Right-click on one of several picked tabs: a menu for all of them. On any other
        // tab, the picks are dropped (as in Finder).
        let picked = workspace.selectedTabs
        if picked.count > 1, picked.contains(where: { $0 === document }) {
            return TabMenu.menu(forSelection: picked, workspace: workspace)
        }
        workspace.clearTabSelection()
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
        if let editor = document.editor, let kind = editor.previewKind {
            let name = EditorViewController.previewName(kind)
            add(editor.isShowingPreview ? String(localized: "Hide \(name)") : String(localized: "Show \(name)")) {
                workspace.activate(document)
                editor.setPreviewVisible(!editor.isShowingPreview)
            }
            menu.addItem(.separator())
        }
        add(document.isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab")) { workspace.togglePin(document) }
        if workspace.isPreview(document) { add(String(localized: "Keep Open")) { workspace.makePermanent(document) } }
        if document.isTextTab {
            add(document.isPrivate ? String(localized: "Stop Keeping Private") : String(localized: "Make Private")) {
                document.isPrivate.toggle()
            }
        }
        if document.isTextTab, !document.isPrivate {
            add(String(localized: "Version History…")) { HistoryWindowController.shared.show(for: document) }
        }
        menu.addItem(.separator())
        if let active = workspace.activeDocument, active !== document, active.isTextTab, document.isTextTab {
            add("Compare with “\(active.displayName ?? "Active Tab")”") {
                CompareWindowController.shared.compare(.tab(document.sessionID), with: .tab(active.sessionID))
            }
            menu.addItem(.separator())
        }
        // Split view: this tab beside the one you're working in.
        if workspace.isSplit {
            if workspace.isOnScreen(document) {
                add(String(localized: "Swap Sides")) { workspace.swapSides() }
            } else {
                add(String(localized: "Open on Other Side")) { workspace.showOnOtherSide(document) }
            }
            add(String(localized: "Close Split View")) { workspace.closeSplit() }
            menu.addItem(.separator())
        } else if workspace.tabs.count > 1 {
            add(String(localized: "Open to the Side")) { workspace.showOnOtherSide(document) }
            menu.addItem(.separator())
        }
        if addWindowItems(to: menu, for: [document], workspace: workspace) { menu.addItem(.separator()) }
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

    /// The menu for several tabs picked with ⌘-click or ⇧-click.
    static func menu(forSelection documents: [TextDocument], workspace: WorkspaceWindowController) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ handler: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, handler: handler))
        }
        let count = documents.count
        if count == 2 {
            add(String(localized: "Show Side by Side")) { workspace.showSideBySide(documents[0], documents[1]) }
            if documents.allSatisfy(\.isTextTab) {
                add(String(localized: "Compare These Tabs")) {
                    CompareWindowController.shared.compare(.tab(documents[0].sessionID), with: .tab(documents[1].sessionID))
                }
            }
            menu.addItem(.separator())
        }
        let allPinned = documents.allSatisfy(\.isPinned)
        add(allPinned ? String(localized: "Unpin \(count) Tabs") : String(localized: "Pin \(count) Tabs")) {
            workspace.setPinned(!allPinned, documents)
        }
        let files = documents.compactMap(\.fileURL)
        if !files.isEmpty {
            menu.addItem(.separator())
            add(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting(files) }
            add(files.count == 1 ? String(localized: "Copy Path") : String(localized: "Copy \(files.count) Paths")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(files.map(\.path).joined(separator: "\n"), forType: .string)
            }
        }
        menu.addItem(.separator())
        if addWindowItems(to: menu, for: documents, workspace: workspace) { menu.addItem(.separator()) }
        add(String(localized: "Close \(count) Tabs")) { workspace.closeSelectedTabs(force: true) }
        add(String(localized: "Close Other Tabs")) { workspace.closeAll(except: documents) }
        return menu
    }
}

extension TabMenu {
    /// Move to New Window, and Move to Window ▸ (the other windows). Returns whether it added any.
    @discardableResult
    static func addWindowItems(to menu: NSMenu, for documents: [TextDocument], workspace: WorkspaceWindowController) -> Bool {
        var added = false
        // (Not every tab of a window: that window would just be left empty.)
        if documents.count < workspace.tabs.count {
            let title = documents.count == 1 ? String(localized: "Move to New Window") : String(localized: "Move \(documents.count) Tabs to New Window")
            menu.addItem(ClosureMenuItem(title: title) { workspace.moveToNewWindow(documents) })
            added = true
        }
        let others = WorkspaceWindowController.windowsInOrder.filter { $0 !== workspace }
        if !others.isEmpty {
            let submenu = NSMenu()
            for other in others {
                let name = other.activeDocument?.displayName ?? String(localized: "Empty Window")
                let count = other.tabs.count
                let title = count == 1 ? name : String(localized: "\(name) and \(count - 1) More")
                submenu.addItem(ClosureMenuItem(title: title) { [weak other] in
                    guard let other else { return }
                    workspace.move(documents, to: other)
                    other.window?.makeKeyAndOrderFront(nil)
                })
            }
            let item = NSMenuItem(title: String(localized: "Move to Window"), action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
            added = true
        }
        return added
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
