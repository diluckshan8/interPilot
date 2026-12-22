import AppKit
import CoreGraphics
import InterPilotCore

@MainActor
public final class ScreenRegionSelectorController {
    private var panels: [NSPanel] = []
    private var completion: ((ScreenCapturePresetMode, UInt32, String, NormalizedScreenRect?) -> Void)?
    private var cancelHandler: (() -> Void)?

    public init() {}

    public func beginSelection(
        onComplete: @escaping (ScreenCapturePresetMode, UInt32, String, NormalizedScreenRect?) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        cancel()
        completion = onComplete
        cancelHandler = onCancel

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion = nil
            return
        }

        for (index, screen) in screens.enumerated() {
            let displayID = Self.displayID(for: screen)
            let w = Int(screen.frame.width.rounded())
            let h = Int(screen.frame.height.rounded())
            let displayName = index == 0 ? "Main Display (\(w)×\(h))" : "Display \(index + 1) (\(w)×\(h))"

            let panel = RegionSelectorPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.setFrame(screen.frame, display: true)
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.isRestorable = false
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

            let view = RegionSelectorCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onRegionSelected = { [weak self] normalizedTopLeft in
                self?.finish(mode: .region, displayID: displayID, displayName: displayName, region: normalizedTopLeft)
            }
            view.onFullDisplaySelected = { [weak self] in
                self?.finish(mode: .display, displayID: displayID, displayName: displayName, region: nil)
            }
            view.onCancel = { [weak self] in
                self?.handleUserCancel()
            }

            panel.contentView = view
            WindowStealthGuard.shared.harden(panel)
            panel.makeKeyAndOrderFront(nil)
            panels.append(panel)
        }

        NSApp.activate(ignoringOtherApps: true)
        panels.first?.makeKey()
    }

    public func cancel() {
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        completion = nil
        cancelHandler = nil
    }

    private func handleUserCancel() {
        let onCancel = cancelHandler
        cancel()
        onCancel?()
    }

    private func finish(
        mode: ScreenCapturePresetMode,
        displayID: UInt32,
        displayName: String,
        region: NormalizedScreenRect?
    ) {
        let cb = completion
        cancel()
        cb?(mode, displayID, displayName, region)
    }

    private static func displayID(for screen: NSScreen) -> UInt32 {
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return num.uint32Value
        }
        return 0
    }
}

private final class RegionSelectorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class RegionSelectorCanvasView: NSView {
    var onRegionSelected: ((NormalizedScreenRect) -> Void)?
    var onFullDisplaySelected: (() -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Dim overlay slightly so selection stands out
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()

        if let rect = currentSelectionRect() {
            // Clear cutout inside the dragged selection
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .copy
            NSColor.clear.setFill()
            rect.fill()
            NSGraphicsContext.current?.restoreGraphicsState()

            NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.98, alpha: 0.10).setFill()
            rect.fill()

            let border = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
            border.lineWidth = 2.0
            NSColor(calibratedRed: 0.36, green: 0.82, blue: 0.98, alpha: 0.95).setStroke()
            border.stroke()

            let labelText = "\(Int(rect.width)) × \(Int(rect.height))"
            drawBadge(text: labelText, centeredAbove: rect)
        } else {
            let banner = "Drag to preset capture region   •   Enter: Full Display   •   Esc: Cancel"
            drawCenteredBanner(text: banner)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        defer {
            dragStart = nil
            dragCurrent = nil
        }

        guard let rect = currentSelectionRect(), rect.width >= 40, rect.height >= 40,
              bounds.width > 0, bounds.height > 0 else {
            needsDisplay = true
            return
        }

        // Convert AppKit bottom-left coordinates into normalized top-left coordinates.
        let normX = Double(rect.minX / bounds.width)
        let normY = Double((bounds.height - rect.maxY) / bounds.height)
        let normW = Double(rect.width / bounds.width)
        let normH = Double(rect.height / bounds.height)

        let normalized = NormalizedScreenRect(x: normX, y: normY, width: normW, height: normH)
        onRegionSelected?(normalized)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
        } else if event.keyCode == 36 || event.keyCode == 76 { // Return / Keypad Enter
            onFullDisplaySelected?()
        }
    }

    private func currentSelectionRect() -> NSRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        let minX = min(start.x, current.x)
        let maxX = max(start.x, current.x)
        let minY = min(start.y, current.y)
        let maxY = max(start.y, current.y)
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(bounds)
    }

    private func drawCenteredBanner(text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 16
        let padY: CGFloat = 10
        let boxRect = NSRect(
            x: (bounds.width - size.width) / 2 - padX,
            y: bounds.height - 96,
            width: size.width + padX * 2,
            height: size.height + padY * 2
        )
        let bg = NSBezierPath(roundedRect: boxRect, xRadius: 10, yRadius: 10)
        NSColor(calibratedWhite: 0.08, alpha: 0.88).setFill()
        bg.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        bg.lineWidth = 1.0
        bg.stroke()

        (text as NSString).draw(
            at: NSPoint(x: boxRect.minX + padX, y: boxRect.minY + padY),
            withAttributes: attrs
        )
    }

    private func drawBadge(text: String, centeredAbove rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        var y = rect.maxY + 8
        if y + size.height + padY * 2 > bounds.height - 8 {
            y = max(8, rect.minY - size.height - padY * 2 - 8)
        }
        let x = min(max(8, rect.midX - (size.width + padX * 2) / 2), bounds.width - size.width - padX * 2 - 8)
        let boxRect = NSRect(x: x, y: y, width: size.width + padX * 2, height: size.height + padY * 2)
        let bg = NSBezierPath(roundedRect: boxRect, xRadius: 6, yRadius: 6)
        NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.13, alpha: 0.90).setFill()
        bg.fill()
        (text as NSString).draw(at: NSPoint(x: boxRect.minX + padX, y: boxRect.minY + padY), withAttributes: attrs)
    }
}
