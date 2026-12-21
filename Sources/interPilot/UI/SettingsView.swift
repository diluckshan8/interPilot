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
        Form {
            Section("Speaker Verification & VAD") {
                HStack {
                    Text("Candidate Match Threshold")
                    Spacer()
                    Text(String(format: "%.2f", settings.speakerSimilarityThreshold))
                        .font(.system(.body, design: .monospaced))
                }
                Slider(value: $settings.speakerSimilarityThreshold, in: 0.30...0.85, step: 0.01)

                HStack {
                    Button(coordinator.isTestingVoice ? "Stop Voice Test" : "Test My Voice") {
                        if coordinator.isTestingVoice {
                            coordinator.stopVoiceTest()
                        } else {
                            coordinator.startVoiceTest()
                        }
                    }
                    .disabled(!coordinator.isEnrolled)

                    Button("Re-Enroll Voiceprint…") {
                        onOpenEnrollment()
                    }
                    Spacer()
                    if coordinator.isTestingVoice {
                        Text(String(format: "Sim %.2f", coordinator.liveTestSimilarity))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(coordinator.liveTestSimilarity >= settings.speakerSimilarityThreshold ? .green : .orange)
                    }
                }

                HStack {
                    Text("VAD Silence Endpoint")
                    Spacer()
                    Text("\(settings.vadSilenceDurationMs) ms")
                        .font(.system(.body, design: .monospaced))
                }
                Slider(
                    value: Binding(
                        get: { Double(settings.vadSilenceDurationMs) },
                        set: {
                            settings.vadSilenceDurationMs = Int($0)
                            coordinator.applyVADSettings()
                        }
                    ),
                    in: 300...1500,
                    step: 50
                )

                Toggle("Hardware Echo Cancellation (VoiceProcessingIO)", isOn: $settings.enableHardwareVoiceProcessing)
                    .onChange(of: settings.enableHardwareVoiceProcessing) { _, _ in
                        if coordinator.isListening {
                            Task {
                                await coordinator.stopListening()
                                await coordinator.startListening()
                            }
                        }
                    }
                Text("Keep OFF (recommended) so macOS never reduces YouTube or browser audio volume while listening.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Section("Local Speech-to-Text (whisper.cpp)") {
                Picker("Whisper Model", selection: $settings.selectedWhisperModel) {
                    ForEach(WhisperModelVariant.allCases) { variant in
                        Text(variant.displayName).tag(variant)
                    }
                }
                .onChange(of: settings.selectedWhisperModel) { _, _ in
                    Task { await coordinator.reloadWhisperModel() }
                }
            }

            Section("Local LLM Backend") {
                Picker("Engine", selection: $settings.llmBackendMode) {
                    ForEach(LLMBackendMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: settings.llmBackendMode) { _, _ in
                    Task { await coordinator.restartLLMForBackendChange() }
                }

                if settings.llmBackendMode == .localOllama {
                    TextField("Ollama Endpoint (loopback only)", text: $settings.ollamaEndpoint)
                    TextField("Ollama Model", text: $settings.ollamaModelName)
                }

                HStack {
                    Text("Default Max Tokens")
                    Spacer()
                    Text("\(settings.defaultMaxTokens)")
                        .font(.system(.body, design: .monospaced))
                }
                Slider(
                    value: Binding(
                        get: { Double(settings.defaultMaxTokens) },
                        set: { settings.defaultMaxTokens = Int($0) }
                    ),
                    in: 120...400,
                    step: 10
                )
            }

            Section("Preset Screen Capture (Coding & SQL — ⌘⇧S)") {
                Picker("Target Mode", selection: $settings.screenPresetMode) {
                    ForEach(ScreenCapturePresetMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                HStack {
                    Text("Active Preset")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(settings.screenPresetSummary)
                        .font(.system(size: 11, design: .monospaced))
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
                }

                if settings.screenPresetMode == .window {
                    Picker(
                        "Application Window",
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
                }

                HStack(spacing: 8) {
                    Button(isLoadingTargets ? "Refreshing…" : "Refresh Targets") {
                        Task { await refreshTargets() }
                    }
                    .disabled(isLoadingTargets)

                    Button("Select Region… (⌘⇧P)") {
                        onSelectScreenRegion()
                    }

                    Button("Test Preset OCR") {
                        Task { await coordinator.testPresetScreenOCR() }
                    }
                }

                if let err = targetLoadError {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundColor(.orange)
                }

                if let preview = coordinator.presetTestPreview {
                    Text(preview)
                        .font(.system(size: 10.2, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(6)
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                Text("Captures strictly in RAM via ScreenCaptureKit (excluding this overlay) and solves coding or SQL questions with Time & Space Complexity.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Section("Stealth Overlay") {
                HStack {
                    Text("Overlay Opacity")
                    Spacer()
                    Text("\(Int(settings.overlayOpacity * 100))%")
                        .font(.system(.body, design: .monospaced))
                }
                Slider(value: $settings.overlayOpacity, in: 0.20...1.00, step: 0.05)

                VStack(alignment: .leading, spacing: 3) {
                    hotkeyRow("⌘⇧H", "Instant Stealth Hide / Show")
                    hotkeyRow("⌘⇧L", "Start / Pause Listening")
                    hotkeyRow("⌘⇧S", "Capture Preset Screen (Coding / SQL)")
                    hotkeyRow("⌘⇧P", "Select Preset Screen Region")
                    hotkeyRow("⌘⇧Enter", "Force Answer Latest Utterance")
                    hotkeyRow("⌘⇧[ / ]", "Decrease / Increase Opacity")
                    hotkeyRow("⌘⇧Arrows", "Nudge Overlay Position")
                    hotkeyRow("⌘⇧M", "Toggle Click-Through Mode")
                    hotkeyRow("⌘⇧D", "Expand / Deep Dive Top Answer")
                    hotkeyRow("⌘⇧K", "Clear Memory / New Session")
                }
                .padding(.top, 2)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 600)
        .onAppear {
            Task { await refreshTargets() }
        }
        .onDisappear {
            coordinator.stopVoiceTest()
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onClose)
            }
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

    private func hotkeyRow(_ keys: String, _ desc: String) -> some View {
        HStack {
            Text(keys)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .frame(width: 88, alignment: .leading)
                .foregroundColor(.accentColor)
            Text(desc)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}
