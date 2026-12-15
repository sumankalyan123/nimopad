import AppKit

/// One side of the editor area: holds a tab's editor, a veil that dims it while the other
/// side has the focus, and the highlight shown while a tab is dragged over it.
@MainActor
final class EditorPaneView: NSView {
    /// The editor shown here (the content controller adds and removes its view).
    weak var editor: EditorViewController?
    private let veil = VeilView()
    private let dropHighlight = DropHighlightView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for overlay in [veil, dropHighlight] as [NSView] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: topAnchor),
                overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        veil.alphaValue = 0
        dropHighlight.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Puts an editor's view under the overlays, filling the side.
    func install(_ editorView: NSView) {
        editorView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(editorView, positioned: .below, relativeTo: veil)
        NSLayoutConstraint.activate([
            editorView.topAnchor.constraint(equalTo: topAnchor),
            editorView.leadingAnchor.constraint(equalTo: leadingAnchor),
            editorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            editorView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// The side without focus is dimmed a little, so it's clear where typing goes.
    var isDimmed = false {
        didSet {
            guard isDimmed != oldValue else { return }
            let target: CGFloat = isDimmed ? 1 : 0
            if window == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                veil.alphaValue = target
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    veil.animator().alphaValue = target
                }
            }
        }
    }

    var isDropTarget = false {
        didSet { dropHighlight.isHidden = !isDropTarget }
    }

}

/// Laid over the side without focus: a little darker in Ink, paler in Paper. Never takes
/// clicks (they go to the editor).
final class VeilView: NSView {
    // Its own layer: drawn into the parent's, it would sit under the editor's layers.
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current(for: effectiveAppearance)
        (theme.isDark ? NSColor.black.withAlphaComponent(0.34) : NSColor.white.withAlphaComponent(0.5)).setFill()
        dirtyRect.intersection(bounds).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The accent-tinted outline shown on the side a dragged tab will land on.
final class DropHighlightView: NSView {
    // Its own layer: drawn into the parent's, it would sit under the editor's layers.
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 6, dy: 6)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
        shape.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
        shape.lineWidth = 2
        shape.stroke()
    }
}

/// The editor area: one side, or two side by side. Tabs dragged from the tab bar can be
/// dropped here — on the right half to open them beside the current tab.
@MainActor
final class EditorAreaView: NSView, NSSplitViewDelegate {
    let panes = [EditorPaneView(), EditorPaneView()]
    let splitView = EditorSplitView()
    /// A dragged tab was dropped on a side (0 left, 1 right).
    var onDropTab: ((String, Int) -> Void)?
    /// Whether the right side is showing.
    private(set) var isSplit = false
    static let minimumSideWidth: CGFloat = 220
    private static let fractionKey = "editorSplitFraction"

    override init(frame: NSRect) {
        super.init(frame: frame)
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: topAnchor),
            splitView.bottomAnchor.constraint(equalTo: bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        splitView.addArrangedSubview(panes[0])
        splitView.onEqualize = { [weak self] in self?.setFraction(0.5) }
        registerForDraggedTypes([TabItemView.dragType])
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Shows or hides the right side (at the width it had last time).
    func setSplit(_ split: Bool) {
        guard split != isSplit else { return }
        isSplit = split
        if split {
            splitView.addArrangedSubview(panes[1])
            layoutSubtreeIfNeeded()
            let saved = UserDefaults.standard.double(forKey: Self.fractionKey)
            setFraction(saved > 0.1 && saved < 0.9 ? saved : 0.5)
        } else {
            splitView.removeArrangedSubview(panes[1])
            panes[1].removeFromSuperview()
            panes[1].isDimmed = false
        }
        panes[0].isDimmed = false
    }

    /// Where the divider is, as a share of the width (0.5: halves).
    var fraction: CGFloat {
        guard isSplit, bounds.width > 0 else { return 1 }
        return panes[0].frame.width / max(1, bounds.width - splitView.dividerThickness)
    }

    func setFraction(_ fraction: CGFloat) {
        guard isSplit else { return }
        let width = bounds.width - splitView.dividerThickness
        splitView.setPosition((width * fraction).rounded(), ofDividerAt: 0)
    }

    /// The side (0 or 1) that holds `view`, if any.
    func pane(containing view: NSView) -> Int? {
        panes.firstIndex { pane in pane.superview != nil && view.isDescendant(of: pane) }
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, Self.minimumSideWidth)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, splitView.bounds.width - Self.minimumSideWidth)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    /// Window resizes keep the sides' proportions.
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool { true }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // Remember only a drag of the divider, not the squeeze of a window resize.
        guard isSplit, NSApp.currentEvent?.type == .leftMouseDragged,
              let event = NSApp.currentEvent, event.window === window else { return }
        UserDefaults.standard.set(Double(fraction), forKey: Self.fractionKey)
    }

    // MARK: Dropping a tab

    /// The side a drop at `point` (in this view) lands on: when not split, the right half
    /// opens the right side; the left half just shows the tab.
    func side(at point: NSPoint) -> Int {
        if isSplit { return point.x < panes[0].frame.maxX ? 0 : 1 }
        return point.x > bounds.midX ? 1 : 0
    }

    private func highlight(_ side: Int?) {
        if isSplit {
            for (index, pane) in panes.enumerated() { pane.isDropTarget = index == side }
            dropPreview.isHidden = true
        } else {
            panes[0].isDropTarget = side == 0
            // Not split yet: outline the half the new side would take.
            if side == 1 {
                if dropPreview.superview == nil { addSubview(dropPreview) }
                dropPreview.frame = NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)
                dropPreview.isHidden = false
            } else {
                dropPreview.isHidden = true
            }
        }
    }

    private let dropPreview = DropHighlightView()

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard panes[0].editor != nil else { return [] }
        highlight(side(at: convert(sender.draggingLocation, from: nil)))
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlight(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let side = side(at: convert(sender.draggingLocation, from: nil))
        highlight(nil)
        guard let id = sender.draggingPasteboard.string(forType: TabItemView.dragType) else { return false }
        onDropTab?(id, side)
        return true
    }
}

/// The line between the two sides: the theme's line colour; double-click it to make the
/// sides equal.
final class EditorSplitView: NSSplitView {
    var onEqualize: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isVertical = true
        dividerStyle = .thin
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override var dividerColor: NSColor { Theme.current(for: effectiveAppearance).separator }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, arrangedSubviews.count == 2 {
            let point = convert(event.locationInWindow, from: nil)
            let divider = NSRect(x: arrangedSubviews[0].frame.maxX - 3, y: 0, width: dividerThickness + 6, height: bounds.height)
            if divider.contains(point) { onEqualize?(); return }
        }
        super.mouseDown(with: event)
    }
}
