import AppKit
import InterPilotCore
import SwiftUI

@main
struct InterPilotApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Menu-bar-only agent (matches LSUIElement = YES)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private lazy var coordinator = InterviewSessionCoordinator(settings: settings)
    private var overlayPanel: StealthOverlayPanel?
    private var enrollmentWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusBarController: StatusBarController?
    private let regionSelector = ScreenRegionSelectorController()
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        SessionCacheCleaner.configureZeroDiskCaching()
        ProcessInfo.processInfo.disableSuddenTermination() // Ensure applicationWillTerminate always stops llama-server
        WindowStealthGuard.shared.install()
        setupOverlayPanel()
        setupMenuBar()
        setupHotkeys()

        Task {
            await coordinator.bootstrap()
            if !coordinator.isEnrolled {
                showEnrollmentWizard()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        regionSelector.cancel()
        GlobalHotkeyManager.shared.unregisterAll()
        let coord = coordinator
        Task { @MainActor in
            await coord.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        regionSelector.cancel()
        GlobalHotkeyManager.shared.unregisterAll()
    }

    private func setupOverlayPanel() {
        let panel = StealthOverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 470, height: 520))
        let rootView = OverlayRootView(
            coordinator: coordinator,
            settings: settings,
            onCaptureScreen: { [weak self] in self?.triggerPresetScreenCapture() },
            onOpenEnrollment: { [weak self] in self?.showEnrollmentWizard() },
            onOpenSettings: { [weak self] in self?.showSettings() },
            onHideStealth: { [weak self] in self?.toggleStealthVisibility() },
            onToggleClickThrough: { [weak self] in self?.toggleClickThrough() }
        )
        panel.contentView = NSHostingView(rootView: rootView)
        panel.positionTopRightDefault()
        WindowStealthGuard.shared.harden(panel)
        panel.orderFrontRegardless()
        overlayPanel = panel
    }

    private func setupMenuBar() {
        statusBarController = StatusBarController(
            coordinator: coordinator,
            onToggleStealth: { [weak self] in self?.toggleStealthVisibility() },
            onToggleClickThrough: { [weak self] in self?.toggleClickThrough() },
            onCaptureScreen: { [weak self] in self?.triggerPresetScreenCapture() },
            onSelectScreenRegion: { [weak self] in self?.startRegionPresetSelection() },
            onOpenEnrollment: { [weak self] in self?.showEnrollmentWizard() },
            onOpenSettings: { [weak self] in self?.showSettings() },
            onQuit: { NSApp.terminate(nil) }
        )
    }

    private func setupHotkeys() {
        GlobalHotkeyManager.shared.registerAll { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleStealth:
                self.toggleStealthVisibility()
            case .toggleListening:
                self.coordinator.toggleListening()
            case .forceAnswer, .forceAnswerKeypad:
                self.coordinator.forceAnswerLatestInterviewer()
            case .opacityDown:
                self.settings.overlayOpacity = max(0.20, self.settings.overlayOpacity - 0.10)
            case .opacityUp:
                self.settings.overlayOpacity = min(1.00, self.settings.overlayOpacity + 0.10)
            case .nudgeLeft:
                self.overlayPanel?.nudge(dx: -24, dy: 0)
            case .nudgeRight:
                self.overlayPanel?.nudge(dx: 24, dy: 0)
            case .nudgeUp:
                self.overlayPanel?.nudge(dx: 0, dy: 24)
            case .nudgeDown:
                self.overlayPanel?.nudge(dx: 0, dy: -24)
            case .toggleClickThrough:
                self.toggleClickThrough()
            case .clearMemory:
                self.coordinator.clearMemory()
            case .expandTopAnswer:
                self.coordinator.expandAnswer()
            case .capturePresetScreen:
                self.triggerPresetScreenCapture()
            case .selectScreenPresetRegion:
                self.startRegionPresetSelection()
            }
        }
    }

    private func triggerPresetScreenCapture() {
        if coordinator.isStealthHidden, let panel = overlayPanel {
            coordinator.isStealthHidden = false
            WindowStealthGuard.shared.harden(panel)
            panel.orderFrontRegardless()
        }
        coordinator.captureAndSolvePresetScreen()
    }

    private func startRegionPresetSelection() {
        let wasSettingsVisible = settingsWindow?.isVisible ?? false
        if wasSettingsVisible {
            settingsWindow?.orderOut(nil)
        }
        regionSelector.beginSelection { [weak self] mode, displayID, displayName, region in
            guard let self else { return }
            self.settings.screenPresetMode = mode
            self.settings.presetDisplayID = displayID
            self.settings.presetDisplayName = displayName
            if let region {
                self.settings.presetRegion = region
            }
            self.coordinator.presetTestPreview = "Preset saved: \(self.settings.screenPresetSummary)"
            if wasSettingsVisible {
                self.showSettings()
            }
        }
    }

    private func toggleStealthVisibility() {
        guard let panel = overlayPanel else { return }
        if coordinator.isStealthHidden {
            coordinator.isStealthHidden = false
            WindowStealthGuard.shared.harden(panel)
            panel.orderFrontRegardless()
        } else {
            regionSelector.cancel()
            coordinator.isStealthHidden = true
            panel.orderOut(nil)
            settingsWindow?.orderOut(nil)
            enrollmentWindow?.orderOut(nil)
        }
    }

    private func toggleClickThrough() {
        coordinator.isClickThrough.toggle()
        overlayPanel?.ignoresMouseEvents = coordinator.isClickThrough
    }

    private func showEnrollmentWizard() {
        if let existing = enrollmentWindow {
            WindowStealthGuard.shared.harden(existing)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Voice Calibration"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: VoiceEnrollmentWizardView(
                coordinator: coordinator,
                settings: settings,
                onClose: { [weak window] in window?.orderOut(nil) }
            )
        )
        window.center()
        WindowStealthGuard.shared.harden(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        enrollmentWindow = window
    }

    private func showSettings() {
        if let existing = settingsWindow {
            WindowStealthGuard.shared.harden(existing)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Preferences"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: SettingsView(
                coordinator: coordinator,
                settings: settings,
                onOpenEnrollment: { [weak self] in self?.showEnrollmentWizard() },
                onSelectScreenRegion: { [weak self] in self?.startRegionPresetSelection() },
                onClose: { [weak window] in window?.orderOut(nil) }
            )
        )
        window.center()
        WindowStealthGuard.shared.harden(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }
}
