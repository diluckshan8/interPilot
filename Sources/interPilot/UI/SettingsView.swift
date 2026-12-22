import InterPilotCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings
    public let onOpenEnrollment: () -> Void
    public let onSelectScreenRegion: () -> Void
    public let onClose: () -> Void

    @State private var displays: [ShareableDisplayOption] = []
    @State private var windows: [ShareableWindowOption] = []
    @State private var targetLoadError: String?
    @State private var isLoadingTargets = false

    public init(
        coordinator: InterviewSessionCoordinator,
        settings: AppSettings,
        onOpenEnrollment: @escaping () -> Void,
        onSelectScreenRegion: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onOpenEnrollment = onOpenEnrollment
        self.onSelectScreenRegion = onSelectScreenRegion
        self.onClose = onClose
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                screenCaptureCard
                voiceAndSTTCard
                llmAndAppearanceCard
                hotkeysCard
            }
            .padding(.vertical, 2)
        }
        .onAppear {
            Task { await refreshTargets() }
        }
        .onDisappear {
            coordinator.stopVoiceTest()
        }
    }

    // MARK: - Cards

    private var screenCaptureCard: some View {
        hudCard(title: "Preset Screen Capture", symbol: "viewfinder", accent: Color(red: 0.72, green: 0.65, blue: 1.0)) {
            Picker("Target Mode", selection: $settings.screenPresetMode) {
                ForEach(ScreenCapturePresetMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack {
                Text("Active Preset")
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.60))
                Spacer()
                Text(settings.screenPresetSummary)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(red: 0.72, green: 0.65, blue: 1.0))
                    .lineLimit(1)
            }

            if settings.screenPresetMode == .display || settings.screenPresetMode == .region {
                Picker(
                    "Display",
                    selection: Binding(
                        get: { settings.presetDisplayID },
                        set: { newID in
                            settings.presetDisplayID = newID
                            if let match = displays.first(where: { $0.id == newID }) {
                                settings.presetDisplayName = match.name
                            }
                        }
                    )
                ) {
                    if displays.isEmpty {
                        Text(settings.presetDisplayName.isEmpty ? "Main Display" : settings.presetDisplayName)
                            .tag(settings.presetDisplayID)
                    } else {
                        ForEach(displays) { display in
                            Text(display.name).tag(display.id)
                        }
                    }
                }
                .controlSize(.small)
            }

            if settings.screenPresetMode == .window {
                Picker(
                    "Window",
                    selection: Binding(
                        get: { settings.presetWindowID },
                        set: { newID in
                            settings.presetWindowID = newID
                            if let win = windows.first(where: { $0.id == newID }) {
                                settings.presetWindowAppBundleID = win.appBundleID
                                settings.presetWindowAppName = win.appName
                                settings.presetWindowTitle = win.title
                            }
                        }
                    )
                ) {
                    if windows.isEmpty {
                        Text(settings.presetWindowAppName.isEmpty ? "No open windows found" : settings.screenPresetSummary)
                            .tag(settings.presetWindowID)
                    } else {
                        ForEach(windows) { win in
                            Text(win.displayLabel).tag(win.id)
                        }
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                hudButton(
                    label: isLoadingTargets ? "Refreshing…" : "Refresh",
                    symbol: "arrow.clockwise",
                    disabled: isLoadingTargets
                ) {
                    Task { await refreshTargets() }
                }
                hudButton(
                    label: "Region (⌘⇧P)",
                    symbol: "crop"
                ) {
                    onSelectScreenRegion()
                }
                hudButton(
                    label: "Test OCR",
                    symbol: "text.viewfinder"
                ) {
                    Task { await coordinator.testPresetScreenOCR() }
                }
            }

            if let err = targetLoadError {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
            }

            if let preview = coordinator.presetTestPreview {
                Text(preview)
                    .font(.system(size: 9.8, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(5)
                    .textSelection(.enabled)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.32))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Text("Captures in RAM via ScreenCaptureKit, excludes this panel, and filters macOS/browser menus. Theory stays plain; coding/SQL adds complexity.")
                .font(.system(size: 9.8))
                .foregroundColor(.white.opacity(0.45))
        }
    }

    private var voiceAndSTTCard: some View {
        hudCard(title: "Voice Filtering & Speech-to-Text", symbol: "person.wave.2.fill", accent: Color(red: 0.35, green: 0.90, blue: 0.58)) {
            sliderRow(
                label: "Candidate Match Threshold",
                valueText: String(format: "%.2f", settings.speakerSimilarityThreshold),
                value: $settings.speakerSimilarityThreshold,
                range: 0.30...0.85,
                step: 0.01
            )

            HStack(spacing: 6) {
                hudButton(
                    label: coordinator.isTestingVoice ? "Stop Test" : "Test My Voice",
                    symbol: coordinator.isTestingVoice ? "stop.fill" : "mic.fill",
                    accent: coordinator.isTestingVoice ? .orange : nil,
                    disabled: !coordinator.isEnrolled
                ) {
                    if coordinator.isTestingVoice {
                        coordinator.stopVoiceTest()
                    } else {
                        coordinator.startVoiceTest()
                    }
                }

                hudButton(
                    label: "Voice Calibration →",
                    symbol: "waveform.badge.mic"
                ) {
                    onOpenEnrollment()
                }

                Spacer()

                if coordinator.isTestingVoice {
                    Text(String(format: "Sim %.2f", coordinator.liveTestSimilarity))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(coordinator.liveTestSimilarity >= settings.speakerSimilarityThreshold ? Color(red: 0.35, green: 0.90, blue: 0.58) : .orange)
                }
            }

            Divider().background(Color.white.opacity(0.08))

            sliderRow(
                label: "VAD Silence Endpoint",
                valueText: "\(settings.vadSilenceDurationMs) ms",
                value: Binding(
                    get: { Double(settings.vadSilenceDurationMs) },
                    set: {
                        settings.vadSilenceDurationMs = Int($0)
                        coordinator.applyVADSettings()
                    }
                ),
                range: 300...1500,
                step: 50
            )

            Picker("Whisper Model", selection: $settings.selectedWhisperModel) {
                ForEach(WhisperModelVariant.allCases) { variant in
                    Text(variant.displayName).tag(variant)
                }
            }
            .controlSize(.small)
            .onChange(of: settings.selectedWhisperModel) { _, _ in
                Task { await coordinator.reloadWhisperModel() }
            }

            Toggle("Hardware Echo Cancellation (VoiceProcessingIO)", isOn: $settings.enableHardwareVoiceProcessing)
                .font(.system(size: 10.8, weight: .medium))
                .foregroundColor(.white.opacity(0.84))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .onChange(of: settings.enableHardwareVoiceProcessing) { _, _ in
                    if coordinator.isListening {
                        Task {
                            await coordinator.stopListening()
                            await coordinator.startListening()
                        }
                    }
                }

            Text("Keep OFF so macOS never reduces YouTube or browser call volume while listening.")
                .font(.system(size: 9.8))
                .foregroundColor(.white.opacity(0.45))
        }
    }

    private var llmAndAppearanceCard: some View {
        hudCard(title: "Local LLM Engine & Appearance", symbol: "cpu.fill", accent: Color(red: 0.36, green: 0.82, blue: 0.98)) {
            Picker("Engine", selection: $settings.llmBackendMode) {
                ForEach(LLMBackendMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .controlSize(.small)
            .onChange(of: settings.llmBackendMode) { _, _ in
                Task { await coordinator.restartLLMForBackendChange() }
            }

            if settings.llmBackendMode == .localOllama {
                VStack(alignment: .leading, spacing: 5) {
                    TextField("Ollama Endpoint (loopback only)", text: $settings.ollamaEndpoint)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    TextField("Ollama Model", text: $settings.ollamaModelName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }

            sliderRow(
                label: "Default Max Tokens",
                valueText: "\(settings.defaultMaxTokens)",
                value: Binding(
                    get: { Double(settings.defaultMaxTokens) },
                    set: { settings.defaultMaxTokens = Int($0) }
                ),
                range: 120...400,
                step: 10
            )

            sliderRow(
                label: "Overlay Opacity",
                valueText: "\(Int(settings.overlayOpacity * 100))%",
                value: $settings.overlayOpacity,
                range: 0.20...1.00,
                step: 0.05
            )
        }
    }

    private var hotkeysCard: some View {
        hudCard(title: "Global Shortcuts", symbol: "keyboard", accent: Color.white.opacity(0.75)) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 5) {
                hotkeyCell("⌘⇧H", "Hide / Show")
                hotkeyCell("⌘⇧L", "Listen / Pause")
                hotkeyCell("⌘⇧S", "Capture Screen")
                hotkeyCell("⌘⇧P", "Preset Region")
                hotkeyCell("⌘⇧↵", "Force Answer")
                hotkeyCell("⌘⇧D", "Deep Dive")
                hotkeyCell("⌘⇧M", "Click-Through")
                hotkeyCell("⌘⇧K", "Clear Session")
                hotkeyCell("⌘⇧[ ]", "Opacity")
                hotkeyCell("⌘⇧Arrows", "Nudge Panel")
                hotkeyCell("⌘⌥↑ ↓", "Scroll Answers")
            }
        }
    }

    // MARK: - Helpers

    private func hudCard<Content: View>(
        title: String,
        symbol: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accent)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.90))
                Spacer()
            }
            content()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 0.7)
        )
    }

    private func sliderRow<T: BinaryFloatingPoint>(
        label: String,
        valueText: String,
        value: Binding<T>,
        range: ClosedRange<T>,
        step: T.Stride
    ) -> some View where T.Stride: BinaryFloatingPoint {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 10.8, weight: .medium))
                    .foregroundColor(.white.opacity(0.82))
                Spacer()
                Text(valueText)
                    .font(.system(size: 10.2, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }

    private func hudButton(
        label: String,
        symbol: String,
        accent: Color? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9.2, weight: .semibold))
                Text(label)
                    .font(.system(size: 9.8, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(disabled ? .white.opacity(0.32) : (accent ?? .white.opacity(0.86)))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(disabled ? 0.04 : 0.09))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke((accent ?? Color.white).opacity(disabled ? 0.05 : 0.14), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func hotkeyCell(_ keys: String, _ desc: String) -> some View {
        HStack(spacing: 5) {
            Text(keys)
                .font(.system(size: 9.2, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(red: 0.36, green: 0.82, blue: 0.98))
                .frame(minWidth: 50, alignment: .leading)
            Text(desc)
                .font(.system(size: 9.8))
                .foregroundColor(.white.opacity(0.62))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func refreshTargets() async {
        isLoadingTargets = true
        defer { isLoadingTargets = false }
        do {
            let targets = try await ScreenProblemCapturer.listTargets()
            displays = targets.displays
            windows = targets.windows
            targetLoadError = nil

            if settings.presetDisplayID == 0, let first = displays.first {
                settings.presetDisplayID = first.id
                settings.presetDisplayName = first.name
            } else if let matched = displays.first(where: { $0.id == settings.presetDisplayID }) {
                settings.presetDisplayName = matched.name
            }

            if settings.presetWindowID == 0, let firstWin = windows.first {
                settings.presetWindowID = firstWin.id
                settings.presetWindowAppBundleID = firstWin.appBundleID
                settings.presetWindowAppName = firstWin.appName
                settings.presetWindowTitle = firstWin.title
            }
        } catch {
            targetLoadError = "Could not list displays/windows: \(error.localizedDescription)"
        }
    }
}
