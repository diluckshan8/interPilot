import AppKit

@MainActor
public final class WindowStealthGuard {
    public static let shared = WindowStealthGuard()

    private var observers: [NSObjectProtocol] = []
    private var isInstalled = false

    private init() {}

    public func install() {
        guard !isInstalled else { return }
        isInstalled = true

        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didExposeNotification,
            NSApplication.didUpdateNotification
        ]

        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    if let window = note.object as? NSWindow {
                        self?.harden(window)
                    } else {
                        self?.hardenAllWindows()
                    }
                }
            }
            observers.append(obs)
        }
        hardenAllWindows()
    }

    public func harden(_ window: NSWindow) {
        if window.sharingType != .none {
            window.sharingType = .none
        }
        // Keep popovers/sheets/alerts out of Cmd+Tab / Mission Control / screen capture
        if !(window is NSPanel) {
            if !window.collectionBehavior.contains(.ignoresCycle) {
                window.collectionBehavior.insert(.ignoresCycle)
            }
            if !window.collectionBehavior.contains(.fullScreenAuxiliary) {
                window.collectionBehavior.insert(.fullScreenAuxiliary)
            }
        }
    }

    public func hardenAllWindows() {
        for window in NSApp.windows {
            harden(window)
        }
    }
}
