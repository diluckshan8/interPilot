import AppKit

public final class StealthOverlayPanel: NSPanel {
    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.title = "interPilot"
        self.isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = true
        self.hidesOnDeactivate = false // Critical: remain visible over focused Zoom/Teams/Meet windows
        self.sharingType = .none       // Critical: exclude from ScreenCapture, Meet, Teams, OBS, QuickTime, Cmd+Shift+3/4/5
        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.minSize = NSSize(width: 420, height: 320)
        self.maxSize = NSSize(width: 960, height: 1100)
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.isReleasedWhenClosed = false
        self.isRestorable = false
        self.animationBehavior = .none // Instant stealth hide/show with zero fade delay
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public func nudge(dx: CGFloat, dy: CGFloat) {
        var nextOrigin = frame.origin
        nextOrigin.x += dx
        nextOrigin.y += dy
        if let screenFrame = (screen ?? NSScreen.main)?.visibleFrame {
            let maxX = screenFrame.maxX - 80
            let minX = screenFrame.minX - frame.width + 80
            let maxY = screenFrame.maxY - 60
            let minY = screenFrame.minY - frame.height + 60
            nextOrigin.x = max(minX, min(maxX, nextOrigin.x))
            nextOrigin.y = max(minY, min(maxY, nextOrigin.y))
        }
        setFrameOrigin(nextOrigin)
    }

    public func positionTopRightDefault() {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let x = visible.maxX - frame.width - 24
        let y = visible.maxY - frame.height - 24
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Scrolls the primary content `NSScrollView` (the main Answer Feed on Live, or main Settings/Voice scroll view)
    /// without stealing focus or requiring click-through mode to be disabled.
    /// Positive `deltaY` scrolls downward; negative `deltaY` scrolls upward.
    @discardableResult
    public func scrollPrimaryContent(deltaY: CGFloat) -> Bool {
        guard let contentView, let scrollView = findPrimaryScrollView(in: contentView),
              let docView = scrollView.documentView else {
            return false
        }
        docView.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let visible = clipView.documentVisibleRect
        let maxOffset = max(0, docView.bounds.height - visible.height)
        let targetY: CGFloat
        if docView.isFlipped {
            targetY = min(max(visible.origin.y + deltaY, 0), maxOffset)
        } else {
            targetY = min(max(visible.origin.y - deltaY, 0), maxOffset)
        }
        clipView.scroll(to: NSPoint(x: visible.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
        return true
    }

    public func scrollPrimaryContentToTop() {
        guard let contentView, let scrollView = findPrimaryScrollView(in: contentView),
              let docView = scrollView.documentView else {
            return
        }
        docView.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        let visible = clipView.documentVisibleRect
        let maxOffset = max(0, docView.bounds.height - visible.height)
        let topY: CGFloat = docView.isFlipped ? 0 : maxOffset
        clipView.scroll(to: NSPoint(x: visible.origin.x, y: topY))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func findPrimaryScrollView(in root: NSView) -> NSScrollView? {
        var candidates: [NSScrollView] = []
        func collect(_ view: NSView) {
            guard !view.isHidden else { return }
            if let sv = view as? NSScrollView {
                candidates.append(sv)
            }
            for sub in view.subviews {
                collect(sub)
            }
        }
        collect(root)
        let tall = candidates.filter { $0.frame.height > 120 }
        let pool = tall.isEmpty ? candidates : tall
        return pool.max(by: { $0.frame.height < $1.frame.height })
    }
}
