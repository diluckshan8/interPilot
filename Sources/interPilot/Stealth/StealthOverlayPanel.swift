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
        self.minSize = NSSize(width: 380, height: 260)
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
}
