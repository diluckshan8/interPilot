import AppKit
import Combine
import InterPilotCore

@MainActor
public final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem
    private let coordinator: InterviewSessionCoordinator
    private let onToggleStealth: () -> Void
    private let onToggleClickThrough: () -> Void
    private let onCaptureScreen: () -> Void
    private let onSelectScreenRegion: () -> Void
    private let onOpenEnrollment: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    private var cancellables = Set<AnyCancellable>()
    private var listeningMenuItem: NSMenuItem?
    private var stealthMenuItem: NSMenuItem?
    private var clickThroughMenuItem: NSMenuItem?

    public init(
        coordinator: InterviewSessionCoordinator,
        onToggleStealth: @escaping () -> Void,
        onToggleClickThrough: @escaping () -> Void,
        onCaptureScreen: @escaping () -> Void,
        onSelectScreenRegion: @escaping () -> Void,
        onOpenEnrollment: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onToggleStealth = onToggleStealth
        self.onToggleClickThrough = onToggleClickThrough
        self.onCaptureScreen = onCaptureScreen
        self.onSelectScreenRegion = onSelectScreenRegion
        self.onOpenEnrollment = onOpenEnrollment
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupIcon()
        setupMenu()
        observeState()
    }

    private func setupIcon() {
        guard let button = statusItem.button else { return }
        let symbol = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Layout")
        symbol?.isTemplate = true
        button.image = symbol
        button.toolTip = nil
    }

    private func setupMenu() {
        let menu = NSMenu()

        let stealth = NSMenuItem(title: "Hide Panel", action: #selector(handleToggleStealth), keyEquivalent: "h")
        stealth.keyEquivalentModifierMask = [.command, .shift]
        stealth.target = self
        stealthMenuItem = stealth
        menu.addItem(stealth)

        let listen = NSMenuItem(title: "Start Capture", action: #selector(handleToggleListening), keyEquivalent: "l")
        listen.keyEquivalentModifierMask = [.command, .shift]
        listen.target = self
        listeningMenuItem = listen
        menu.addItem(listen)

        let captureScreen = NSMenuItem(title: "Capture Preset Screen", action: #selector(handleCaptureScreen), keyEquivalent: "s")
        captureScreen.keyEquivalentModifierMask = [.command, .shift]
        captureScreen.target = self
        menu.addItem(captureScreen)

        let presetRegion = NSMenuItem(title: "Preset Screen Region…", action: #selector(handleSelectScreenRegion), keyEquivalent: "p")
        presetRegion.keyEquivalentModifierMask = [.command, .shift]
        presetRegion.target = self
        menu.addItem(presetRegion)

        let force = NSMenuItem(title: "Run Latest", action: #selector(handleForceAnswer), keyEquivalent: "\r")
        force.keyEquivalentModifierMask = [.command, .shift]
        force.target = self
        menu.addItem(force)

        let expand = NSMenuItem(title: "Expand Details", action: #selector(handleExpand), keyEquivalent: "d")
        expand.keyEquivalentModifierMask = [.command, .shift]
        expand.target = self
        menu.addItem(expand)

        let clickThrough = NSMenuItem(title: "Enable Click-Through", action: #selector(handleToggleClickThrough), keyEquivalent: "m")
        clickThrough.keyEquivalentModifierMask = [.command, .shift]
        clickThrough.target = self
        clickThroughMenuItem = clickThrough
        menu.addItem(clickThrough)

        let clear = NSMenuItem(title: "Clear Session", action: #selector(handleClearMemory), keyEquivalent: "k")
        clear.keyEquivalentModifierMask = [.command, .shift]
        clear.target = self
        menu.addItem(clear)

        menu.addItem(.separator())

        let enroll = NSMenuItem(title: "Voice Calibration…", action: #selector(handleEnrollment), keyEquivalent: "")
        enroll.target = self
        menu.addItem(enroll)

        let settings = NSMenuItem(title: "Preferences…", action: #selector(handleSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit", action: #selector(handleQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func observeState() {
        coordinator.$isListening
            .receive(on: RunLoop.main)
            .sink { [weak self] listening in
                self?.listeningMenuItem?.title = listening ? "Pause Capture" : "Start Capture"
            }
            .store(in: &cancellables)

        coordinator.$isStealthHidden
            .receive(on: RunLoop.main)
            .sink { [weak self] hidden in
                self?.stealthMenuItem?.title = hidden ? "Show Panel" : "Hide Panel"
            }
            .store(in: &cancellables)

        coordinator.$isClickThrough
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.clickThroughMenuItem?.title = enabled ? "Disable Click-Through" : "Enable Click-Through"
            }
            .store(in: &cancellables)
    }

    @objc private func handleToggleStealth() { onToggleStealth() }
    @objc private func handleToggleListening() { coordinator.toggleListening() }
    @objc private func handleCaptureScreen() { onCaptureScreen() }
    @objc private func handleSelectScreenRegion() { onSelectScreenRegion() }
    @objc private func handleForceAnswer() { coordinator.forceAnswerLatestInterviewer() }
    @objc private func handleExpand() { coordinator.expandAnswer() }
    @objc private func handleToggleClickThrough() { onToggleClickThrough() }
    @objc private func handleClearMemory() { coordinator.clearMemory() }
    @objc private func handleEnrollment() { onOpenEnrollment() }
    @objc private func handleSettings() { onOpenSettings() }
    @objc private func handleQuit() { onQuit() }
}
