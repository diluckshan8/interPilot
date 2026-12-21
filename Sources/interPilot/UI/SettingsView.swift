import InterPilotCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings
    public let onOpenEnrollment: () -> Void
    public let onClose: () -> Void

    public init(
        coordinator: InterviewSessionCoordinator,
        settings: AppSettings,
        onOpenEnrollment: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onOpenEnrollment = onOpenEnrollment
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
                    hotkeyRow("⌘⇧Enter", "Force Answer Latest Utterance")
                    hotkeyRow("⌘⇧[ / ]", "Decrease / Increase Opacity")
                    hotkeyRow("⌘⇧Arrows", "Nudge Overlay Position")
                    hotkeyRow("⌘⇧M", "Toggle Click-Through Mode")
                    hotkeyRow("⌘⇧D", "Expand / Deep Dive Top Answer")
                    hotkeyRow("⌘⇧K", "Clear Memory / New Interview")
                }
                .padding(.top, 2)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 500)
        .onDisappear {
            coordinator.stopVoiceTest()
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onClose)
            }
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
