import AppKit

extension NSView {
    /// Shows the view at once (layout and state change now) and fades it in over a moment,
    /// unless the Mac is set to reduce motion.
    func showFadingIn(duration: TimeInterval = 0.15) {
        let wasHidden = isHidden
        isHidden = false
        guard wasHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            alphaValue = 1
            return
        }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }
}
