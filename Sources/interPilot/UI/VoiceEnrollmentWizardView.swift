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
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Candidate Voiceprint Enrollment")
                        .font(.system(size: 16, weight: .bold))
                    Text("100% local · Stored in ~/Library/Application Support/interPilot/voiceprint.bin")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
                Spacer()
                if coordinator.isEnrolled {
                    Label("Enrolled", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.green)
                }
            }

            if !isComplete {
                enrollmentStepView
            } else {
                calibrationView
            }

            if let err = errorMessage {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundColor(.red)
            }

            Spacer()

            HStack {
                if isComplete {
                    Button("Re-Record 3 Sentences") {
                        resetEnrollment()
                    }
                }
                Spacer()
                Button(isComplete ? "Done" : "Close") {
                    cleanup()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 500, height: 420)
        .onDisappear {
            cleanup()
        }
    }

    private var enrollmentStepView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(0..<prompts.count, id: \.self) { idx in
                    Capsule()
                        .fill(idx < embeddings.count ? Color.green : (idx == stepIndex ? Color.accentColor : Color.gray.opacity(0.25)))
                        .frame(height: 5)
                }
            }

            Text("Sentence \(stepIndex + 1) of \(prompts.count)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)

            Text("\"\(prompts[stepIndex])\"")
                .font(.system(size: 14, weight: .medium))
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))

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
                    .frame(minWidth: 170)
                }
                .buttonStyle(.borderedProminent)
                .tint(isRecording ? .red : .accentColor)
                .disabled(isProcessing)

                if isProcessing {
                    ProgressView()
                        .scaleEffect(0.75)
                }

                // Live Mic Level Meter
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.gray.opacity(0.2))
                        Capsule()
                            .fill(liveLevel > 0.25 ? Color.green : Color.accentColor)
                            .frame(width: geo.size.width * CGFloat(liveLevel))
                    }
                }
                .frame(height: 10)
            }

            Text(statusMessage)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            if coordinator.isEnrolled {
                Divider().padding(.top, 4)
                Button("Skip to Test My Voice Meter →") {
                    isComplete = true
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
        }
    }

    private var calibrationView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Voiceprint Saved Locally", systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.green)

            Text("Speak normally while testing to calibrate your match threshold. Audio above the threshold is labeled [Candidate] and never triggers LLM answers.")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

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

                Spacer()

                let sim = coordinator.liveTestSimilarity
                let matched = sim >= settings.speakerSimilarityThreshold
                Text(String(format: "Cosine Similarity: %.2f (%@)", sim, matched ? "MATCH: Candidate" : "Below Threshold"))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(matched ? .green : .orange)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.gray.opacity(0.18))
                    RoundedRectangle(cornerRadius: 6)
                        .fill(coordinator.liveTestSimilarity >= settings.speakerSimilarityThreshold ? Color.green : Color.orange)
                        .frame(width: geo.size.width * CGFloat(min(1.0, max(0.0, coordinator.liveTestSimilarity))))
                    // Threshold marker line
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2)
                        .offset(x: geo.size.width * CGFloat(settings.speakerSimilarityThreshold))
                }
            }
            .frame(height: 18)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Match Threshold")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(String(format: "%.2f (default 0.58)", settings.speakerSimilarityThreshold))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Slider(value: $settings.speakerSimilarityThreshold, in: 0.30...0.85, step: 0.01)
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
