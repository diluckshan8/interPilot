import AppKit
import Combine
import InterPilotCore
import SwiftUI

@main
struct InterPilotApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // No Dock icon and no macOS top menu-bar icon (matches LSUIElement = YES)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private let navState = OverlayNavigationState()
    private lazy var coordinator = InterviewSessionCoordinator(settings: settings)
    private var overlayPanel: StealthOverlayPanel?
    private let regionSelector = ScreenRegionSelectorController()
    private var cancellables = Set<AnyCancellable>()
    private var lastTopCardID: UUID?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        SessionCacheCleaner.configureZeroDiskCaching()
        ProcessInfo.processInfo.disableSuddenTermination() // Ensure clean shutdown always stops llama-server
        installHiddenMainMenu()
        WindowStealthGuard.shared.install()
        setupOverlayPanel()
        setupHotkeys()

        Task {
            await coordinator.bootstrap()
            if !coordinator.isEnrolled {
                navState.activeTab = .voice
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOverlayPanel()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        regionSelector.cancel()
        GlobalHotkeyManager.shared.unregisterAll()
        overlayPanel?.orderOut(nil)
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
        let panel = StealthOverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 560))
        let rootView = OverlayRootView(
            coordinator: coordinator,
            settings: settings,
            navState: navState,
            onCaptureScreen: { [weak self] in self?.triggerPresetScreenCapture() },
            onSelectScreenRegion: { [weak self] in self?.startRegionPresetSelection() },
            onHideStealth: { [weak self] in self?.toggleStealthVisibility() },
            onQuitApp: { [weak self] in self?.quitApplication() }
        )
        panel.contentView = NSHostingView(rootView: rootView)
        panel.positionTopRightDefault()
        WindowStealthGuard.shared.harden(panel)
        panel.orderFrontRegardless()
        overlayPanel = panel

        coordinator.$answers
            .receive(on: RunLoop.main)
            .sink { [weak self] answers in
                guard let self else { return }
                let newTopID = answers.first?.id
                if newTopID != self.lastTopCardID {
                    self.lastTopCardID = newTopID
                    if newTopID != nil {
                        self.overlayPanel?.scrollPrimaryContentToTop()
                    }
                }
            }
            .store(in: &cancellables)
    }

    /// Installs a standard Edit/App menu (invisible in `.accessory` / `LSUIElement` mode)
    /// so Cmd+C/V/X/A work inside Settings text fields and Cmd+Q cleanly terminates the app.
    private func installHiddenMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let quitItem = NSMenuItem(title: "Quit", action: #selector(handleQuitShortcut), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleQuitShortcut() {
        quitApplication()
    }

    private func quitApplication() {
        overlayPanel?.orderOut(nil)
        regionSelector.cancel()
        NSApp.terminate(nil)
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
            case .scrollUp:
                if !self.coordinator.isStealthHidden {
                    self.overlayPanel?.scrollPrimaryContent(deltaY: -140)
                }
            case .scrollDown:
                if !self.coordinator.isStealthHidden {
                    self.overlayPanel?.scrollPrimaryContent(deltaY: 140)
                }
            case .scrollPageUp, .scrollPageUpShift:
                if !self.coordinator.isStealthHidden {
                    self.overlayPanel?.scrollPrimaryContent(deltaY: -300)
                }
            case .scrollPageDown, .scrollPageDownShift:
                if !self.coordinator.isStealthHidden {
                    self.overlayPanel?.scrollPrimaryContent(deltaY: 300)
                }
            }
        }
    }

    private func showOverlayPanel() {
        guard let panel = overlayPanel else { return }
        coordinator.isStealthHidden = false
        coordinator.isClickThrough = false
        panel.ignoresMouseEvents = false
        WindowStealthGuard.shared.harden(panel)
        panel.orderFrontRegardless()
    }

    private func triggerPresetScreenCapture() {
        navState.activeTab = .live
        if coordinator.isStealthHidden, let panel = overlayPanel {
            coordinator.isStealthHidden = false
            WindowStealthGuard.shared.harden(panel)
            panel.orderFrontRegardless()
        }
        coordinator.captureAndSolvePresetScreen()
    }

    private func startRegionPresetSelection() {
        let wasHidden = coordinator.isStealthHidden
        if !wasHidden {
            overlayPanel?.orderOut(nil)
        }
        regionSelector.beginSelection(
            onComplete: { [weak self] mode, displayID, displayName, region in
                guard let self else { return }
                self.settings.screenPresetMode = mode
                self.settings.presetDisplayID = displayID
                self.settings.presetDisplayName = displayName
                if let region {
                    self.settings.presetRegion = region
                }
                self.coordinator.presetTestPreview = "Preset saved: \(self.settings.screenPresetSummary)"
                if !wasHidden, let panel = self.overlayPanel {
                    WindowStealthGuard.shared.harden(panel)
                    panel.orderFrontRegardless()
                }
            },
            onCancel: { [weak self] in
                guard let self else { return }
                if !wasHidden, let panel = self.overlayPanel {
                    WindowStealthGuard.shared.harden(panel)
                    panel.orderFrontRegardless()
                }
            }
        )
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
        }
    }

    private func toggleClickThrough() {
        coordinator.isClickThrough.toggle()
        overlayPanel?.ignoresMouseEvents = coordinator.isClickThrough
    }
}
