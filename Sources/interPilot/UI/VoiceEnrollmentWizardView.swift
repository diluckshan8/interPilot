import InterPilotCore
import SwiftUI

public struct VoiceEnrollmentWizardView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings
    public let onClose: () -> Void

    private let prompts: [String] = [
        "In Java twenty-one, virtual threads dramatically improve throughput for I/O-bound microservices by avoiding platform thread exhaustion.",
        "To prevent duplicate writes in distributed systems, I combine idempotency keys with the transactional outbox pattern and Kafka.",
        "When optimizing slow SQL queries, I inspect the execution plan, verify composite B-tree index coverage, and eliminate N-plus-one joins."
    ]

    @State private var stepIndex: Int = 0
    @State private var isRecording: Bool = false
    @State private var recorder = MicrophoneAudioCapture()
    @State private var recordedSamples: [Float] = []
    @State private var liveLevel: Float = 0
    @State private var embeddings: [[Float]] = []
    @State private var statusMessage: String = "Read each technical sentence clearly at your normal speaking volume."
    @State private var errorMessage: String?
    @State private var isProcessing: Bool = false
    @State private var isComplete: Bool = false

    public init(
        coordinator: InterviewSessionCoordinator,
        settings: AppSettings,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onClose = onClose
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voice Calibration")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white.opacity(0.94))
                        Text("100% local · Saved to Application Support/interPilot/voiceprint.bin")
                            .font(.system(size: 9.8))
                            .foregroundColor(.white.opacity(0.50))
                    }
                    Spacer()
                    if coordinator.isEnrolled {
                        Label("Enrolled", systemImage: "checkmark.seal.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Color(red: 0.35, green: 0.90, blue: 0.58))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.35, green: 0.90, blue: 0.58).opacity(0.14))
                            .clipShape(Capsule())
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    if !isComplete {
                        enrollmentStepView
                    } else {
                        calibrationView
                    }

                    if let err = errorMessage {
                        Text(err)
                            .font(.system(size: 10.5))
                            .foregroundColor(Color(red: 1.0, green: 0.48, blue: 0.48))
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 0.7)
                )

                HStack {
                    if isComplete {
                        Button("Re-Record 3 Sentences") {
                            resetEnrollment()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                    Button(isComplete ? "Done" : "Back to Live") {
                        cleanup()
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        }
        .onDisappear {
            cleanup()
        }
    }

    private var enrollmentStepView: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                ForEach(0..<prompts.count, id: \.self) { idx in
                    Capsule()
                        .fill(
                            idx < embeddings.count
                                ? Color(red: 0.35, green: 0.90, blue: 0.58)
                                : (idx == stepIndex ? Color(red: 0.36, green: 0.82, blue: 0.98) : Color.white.opacity(0.16))
                        )
                        .frame(height: 5)
                }
            }

            Text("Sentence \(stepIndex + 1) of \(prompts.count)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.60))

            Text("\"\(prompts[stepIndex])\"")
                .font(.system(size: 12.8, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.32))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                )

            HStack(spacing: 10) {
                Button {
                    if isRecording {
                        stopAndCaptureEmbedding()
                    } else {
                        startRecording()
                    }
                } label: {
                    Label(
                        isRecording ? "Stop & Save Sample" : "Record Sentence \(stepIndex + 1)",
                        systemImage: isRecording ? "stop.circle.fill" : "mic.circle.fill"
                    )
                    .frame(minWidth: 158)
                }
                .buttonStyle(.borderedProminent)
                .tint(isRecording ? .red : Color(red: 0.36, green: 0.82, blue: 0.98))
                .controlSize(.small)
                .disabled(isProcessing)

                if isProcessing {
                    ProgressView()
                        .scaleEffect(0.65)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(liveLevel > 0.25 ? Color(red: 0.35, green: 0.90, blue: 0.58) : Color(red: 0.36, green: 0.82, blue: 0.98))
                            .frame(width: geo.size.width * CGFloat(liveLevel))
                    }
                }
                .frame(height: 8)
            }

            Text(statusMessage)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.62))

            if coordinator.isEnrolled {
                Divider().background(Color.white.opacity(0.08))
                Button("Skip to Test My Voice Meter →") {
                    isComplete = true
                }
                .buttonStyle(.link)
                .font(.system(size: 10.8))
            }
        }
    }

    private var calibrationView: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Voiceprint Saved Locally", systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.35, green: 0.90, blue: 0.58))

            Text("Speak normally to verify your match threshold. Audio above the line is labeled [YOU] and kept only in rolling memory.")
                .font(.system(size: 10.8))
                .foregroundColor(.white.opacity(0.65))

            HStack {
                Button {
                    if coordinator.isTestingVoice {
                        coordinator.stopVoiceTest()
                    } else {
                        coordinator.startVoiceTest()
                    }
                } label: {
                    Label(
                        coordinator.isTestingVoice ? "Stop Test" : "Test My Voice",
                        systemImage: coordinator.isTestingVoice ? "stop.fill" : "waveform.badge.mic"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                let sim = coordinator.liveTestSimilarity
                let matched = sim >= settings.speakerSimilarityThreshold
                Text(String(format: "Sim %.2f (%@)", sim, matched ? "MATCH" : "Below"))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(matched ? Color(red: 0.35, green: 0.90, blue: 0.58) : .orange)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(coordinator.liveTestSimilarity >= settings.speakerSimilarityThreshold ? Color(red: 0.35, green: 0.90, blue: 0.58) : .orange)
                        .frame(width: geo.size.width * CGFloat(min(1.0, max(0.0, coordinator.liveTestSimilarity))))
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2)
                        .offset(x: geo.size.width * CGFloat(settings.speakerSimilarityThreshold))
                }
            }
            .frame(height: 15)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Match Threshold")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.84))
                    Spacer()
                    Text(String(format: "%.2f (default 0.58)", settings.speakerSimilarityThreshold))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.62))
                }
                Slider(value: $settings.speakerSimilarityThreshold, in: 0.30...0.85, step: 0.01)
                    .controlSize(.small)
            }
        }
    }

    private func startRecording() {
        errorMessage = nil
        recordedSamples.removeAll()
        coordinator.stopVoiceTest()

        Task {
            let granted = await MicrophoneAudioCapture.requestPermissionIfNeeded()
            guard granted else {
                errorMessage = "Microphone permission denied. Allow interPilot in System Settings."
                return
            }
            recorder.onSamples16k = { samples, level in
                DispatchQueue.main.async {
                    self.recordedSamples.append(contentsOf: samples)
                    self.liveLevel = level
                }
            }
            do {
                try recorder.start()
                isRecording = true
                statusMessage = "Recording… read the sentence aloud, then click Stop & Save Sample."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func stopAndCaptureEmbedding() {
        recorder.stop()
        isRecording = false
        liveLevel = 0

        let samples = recordedSamples
        guard samples.count >= SpeakerVerifier.minimumSamples else {
            errorMessage = "Recording was too short. Please read the full sentence (at least 2 seconds)."
            return
        }

        isProcessing = true
        statusMessage = "Computing speaker embedding locally…"
        Task {
            let emb = await coordinator.computeEmbeddingFromSamples(samples)
            await MainActor.run {
                isProcessing = false
                guard let emb else {
                    errorMessage = "Could not extract speaker embedding. Ensure wespeaker model is bundled and mic audio is audible."
                    return
                }
                embeddings.append(emb)
                if stepIndex + 1 < prompts.count {
                    stepIndex += 1
                    statusMessage = "Captured sample \(embeddings.count)/\(prompts.count). Ready for the next sentence."
                } else {
                    do {
                        try coordinator.saveEnrolledEmbeddings(embeddings)
                        isComplete = true
                        statusMessage = "Voiceprint saved!"
                        coordinator.startVoiceTest()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func resetEnrollment() {
        coordinator.stopVoiceTest()
        embeddings.removeAll()
        stepIndex = 0
        isComplete = false
        errorMessage = nil
        statusMessage = "Read each technical sentence clearly at your normal speaking volume."
    }

    private func cleanup() {
        recorder.stop()
        isRecording = false
        coordinator.stopVoiceTest()
    }
}
