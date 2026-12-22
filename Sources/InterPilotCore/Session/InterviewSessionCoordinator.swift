import Darwin
import Foundation

public struct AnswerCardModel: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var question: String
    public var questionParts: [String]
    public var addedFactsCount: Int
    public var answerMarkdown: String
    public let timestamp: Date
    public var isStreaming: Bool
    public var isExpanded: Bool
    public var wasCorrectedByCandidate: Bool
    public var interviewerIndex: Int?
    public var screenCaptureBadge: String?
    public var screenProblemKind: ScreenProblemKind?
    public var isMultiScreenQuestion: Bool
    public var fullProblemContext: String?
    public var ttftMs: Int?
    public var totalMs: Int?
    public var errorText: String?

    public init(
        id: UUID = UUID(),
        question: String,
        questionParts: [String]? = nil,
        addedFactsCount: Int = 0,
        answerMarkdown: String = "",
        timestamp: Date = Date(),
        isStreaming: Bool = true,
        isExpanded: Bool = false,
        wasCorrectedByCandidate: Bool = false,
        interviewerIndex: Int? = nil,
        screenCaptureBadge: String? = nil,
        screenProblemKind: ScreenProblemKind? = nil,
        isMultiScreenQuestion: Bool = false,
        fullProblemContext: String? = nil,
        ttftMs: Int? = nil,
        totalMs: Int? = nil,
        errorText: String? = nil
    ) {
        self.id = id
        self.question = question
        self.questionParts = questionParts ?? [question]
        self.addedFactsCount = addedFactsCount
        self.answerMarkdown = answerMarkdown
        self.timestamp = timestamp
        self.isStreaming = isStreaming
        self.isExpanded = isExpanded
        self.wasCorrectedByCandidate = wasCorrectedByCandidate
        self.interviewerIndex = interviewerIndex
        self.screenCaptureBadge = screenCaptureBadge
        self.screenProblemKind = screenProblemKind
        self.isMultiScreenQuestion = isMultiScreenQuestion
        self.fullProblemContext = fullProblemContext
        self.ttftMs = ttftMs
        self.totalMs = totalMs
        self.errorText = errorText
    }
}

public struct TranscriptEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let role: SpeakerRole
    public let text: String
    public let similarityScore: Float?
    public let triggeredAnswer: Bool
    public let interviewerIndex: Int?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: SpeakerRole,
        text: String,
        similarityScore: Float? = nil,
        triggeredAnswer: Bool = false,
        interviewerIndex: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.similarityScore = similarityScore
        self.triggeredAnswer = triggeredAnswer
        self.interviewerIndex = interviewerIndex
        self.timestamp = timestamp
    }

    public func speakerTag(totalPanelists: Int) -> String {
        guard role == .interviewer else { return "[YOU]" }
        if totalPanelists > 1, let idx = interviewerIndex {
            return "[INT \(idx)]"
        }
        return "[INT]"
    }
}

@MainActor
public final class InterviewSessionCoordinator: ObservableObject {
    public let settings: AppSettings
    public let voiceprintStore: VoiceprintStore
    public let memory: RollingConversationMemory
    public let questionDetector: QuestionDetector
    public let panelTracker = InterviewerPanelTracker()
    public let whisper = WhisperTranscriber()
    public let llamaServer = LlamaServerManager()
    public let llmClient = LLMStreamingClient()

    private var speakerVerifier: SpeakerVerifier?
    private var enrolledVoiceprint: EnrolledVoiceprint?
    private var audioPipeline: DualAudioPipeline?
    private var activeGenerationTask: Task<Void, Never>?
    private var voiceTestCapture: MicrophoneAudioCapture?
    private final class VoiceTestState: @unchecked Sendable {
        var buffer: [Float] = []
        var lastEval: Date = .distantPast
    }
    private let voiceTestState = VoiceTestState()
    private let voiceTestQueue = DispatchQueue(label: "com.local.interPilot.voiceTest")

    public nonisolated static let sessionChatRetentionSeconds: TimeInterval = 20 * 60

    private var latestInterviewerTranscript: String?
    private var hasCandidateAnsweredSinceTopCard = false
    private var lastInterviewerSegmentAt: Date = .distantPast
    private var lastInterviewerRawText: String = ""
    private var recentSystemTranscripts: [(normalized: String, timestamp: Date)] = []
    private var answeredScreenQuestions: [(question: String, normalized: String, timestamp: Date)] = []
    private var pendingAnsweredQuestionsByCard: [UUID: [String]] = [:]
    private var backgroundPruneTask: Task<Void, Never>?

    // Coalescing priority STT queue: final segments drain first; partials occupy 1 overwriteable slot.
    private var finalSegmentQueue: [SpeechSegmentEvent] = []
    private var latestPartialEvent: SpeechSegmentEvent?
    private var sttConsumerTask: Task<Void, Never>?

    // Question-completion hold buffer: keeps unfinished interviewer utterances pending until speech completes.
    private var pendingInterviewerChunks: [String] = []
    private var pendingInterviewerSimilarity: Float?
    private var pendingInterviewerIndex: Int?
    private var lastCommittedInterviewerIndex: Int?
    private var pendingInterviewerFlushTask: Task<Void, Never>?
    private var pendingHoldStartedAt: Date = .distantPast
    private let maxPendingChunks = 4
    private let maxSpeechHoldSeconds: TimeInterval = 8.0

    // Multi-sentence gap buffer: connects setup sentences spoken before a pause to the final question clause.
    private var recentSetupSentences: [(text: String, timestamp: Date, interviewerIndex: Int?)] = []
    private let maxSetupSentenceAgeSeconds: TimeInterval = 22.0

    @Published public var isListening = false
    @Published public var isStealthHidden = false
    @Published public var isClickThrough = false
    @Published public var isModelWarm = false
    @Published public var modelStatusText = "Starting local engines…"
    @Published public var activeAudioBackend = "Idle"
    @Published public var micLevel: Float = 0
    @Published public var systemLevel: Float = 0
    @Published public var latestSimilarityScore: Float?
    @Published public var latestMatchedRole: SpeakerRole?
    @Published public var detectedInterviewerCount: Int = 0
    @Published public var latestInterviewerIndex: Int?
    @Published public var partialInterviewerIndex: Int?
    @Published public var lastTTFTMs: Int?
    @Published public var isEnrolled = false
    @Published public var answers: [AnswerCardModel] = []
    @Published public var transcriptEntries: [TranscriptEntry] = []
    @Published public var partialTranscript: (role: SpeakerRole, text: String)?
    @Published public var statusBanner: String?

    // Voice test / Enrollment live calibration state
    @Published public var liveTestSimilarity: Float = 0
    @Published public var liveTestMicLevel: Float = 0
    @Published public var isTestingVoice = false

    // Preset screen capture state
    @Published public var isCapturingScreen = false
    @Published public var presetTestPreview: String?

    public init(settings: AppSettings, voiceprintStore: VoiceprintStore = VoiceprintStore()) {
        self.settings = settings
        self.voiceprintStore = voiceprintStore
        self.memory = RollingConversationMemory(maxRecentTurns: settings.maxRecentTurns)
        self.questionDetector = QuestionDetector(dedupWindowSeconds: 10.0, similarityThreshold: 0.85)
        self.reloadVoiceprint()
    }

    public func bootstrap() async {
        modelStatusText = "Loading speaker & VAD…"
        do {
            speakerVerifier = try SpeakerVerifier()
        } catch {
            statusBanner = "Speaker verifier unavailable: \(error.localizedDescription)"
        }

        // Preload Whisper STT model in background
        let variant = settings.selectedWhisperModel
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await self.whisper.preload(variant: variant)
            } catch {
                await MainActor.run {
                    self.statusBanner = "Whisper warning: \(error.localizedDescription)"
                }
            }
        }

        await ensureLLMReady()
        startBackgroundMemoryPruner()
    }

    private func startBackgroundMemoryPruner() {
        backgroundPruneTask?.cancel()
        backgroundPruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                self?.pruneStaleSessionChats()
            }
        }
    }

    /// Removes session turns, summaries, transcript lines, and completed answer cards older than
    /// `maxAgeSeconds` (default 20 minutes) to keep RAM usage flat on long interviews.
    @discardableResult
    public func pruneStaleSessionChats(
        maxAgeSeconds: TimeInterval = sessionChatRetentionSeconds,
        now: Date = Date()
    ) -> Int {
        let memRemoved = memory.pruneExpired(olderThan: maxAgeSeconds, now: now)

        let beforeTranscripts = transcriptEntries.count
        transcriptEntries.removeAll { now.timeIntervalSince($0.timestamp) > maxAgeSeconds }
        let transcriptsRemoved = beforeTranscripts - transcriptEntries.count
        if transcriptsRemoved > 0 {
            transcriptEntries = transcriptEntries.isEmpty ? [] : Array(transcriptEntries)
        }

        let beforeAnswers = answers.count
        answers.removeAll { !$0.isStreaming && now.timeIntervalSince($0.timestamp) > maxAgeSeconds }
        let answersRemoved = beforeAnswers - answers.count
        if answersRemoved > 0 {
            answers = answers.isEmpty ? [] : Array(answers)
        }

        recentSystemTranscripts.removeAll { now.timeIntervalSince($0.timestamp) > 6.0 }
        recentSetupSentences.removeAll { now.timeIntervalSince($0.timestamp) > maxSetupSentenceAgeSeconds }
        let beforeScreenAnswered = answeredScreenQuestions.count
        answeredScreenQuestions.removeAll { now.timeIntervalSince($0.timestamp) > maxAgeSeconds }
        if answeredScreenQuestions.count != beforeScreenAnswered {
            answeredScreenQuestions = answeredScreenQuestions.isEmpty ? [] : Array(answeredScreenQuestions)
        }

        if latestInterviewerTranscript != nil,
           now.timeIntervalSince(lastInterviewerSegmentAt) > maxAgeSeconds {
            latestInterviewerTranscript = nil
            lastInterviewerRawText = ""
            hasCandidateAnsweredSinceTopCard = false
        }

        _ = panelTracker.pruneExpired(olderThan: maxAgeSeconds, now: now)
        if answers.isEmpty && transcriptEntries.isEmpty {
            detectedInterviewerCount = panelTracker.detectedInterviewerCount
            latestInterviewerIndex = panelTracker.latestActiveIndex
        }

        let totalRemoved = memRemoved + transcriptsRemoved + answersRemoved
        if totalRemoved > 0 {
            if answers.isEmpty && memory.recentTurns.isEmpty {
                Task { await self.llamaServer.clearSessionKVCache() }
            }
            _ = Darwin.malloc_zone_pressure_relief(nil, 0)
        }
        return totalRemoved
    }

    public func reloadVoiceprint() {
        do {
            enrolledVoiceprint = try voiceprintStore.load()
            isEnrolled = enrolledVoiceprint != nil
        } catch {
            enrolledVoiceprint = nil
            isEnrolled = false
            statusBanner = "Failed to load voiceprint: \(error.localizedDescription)"
        }
    }

    public func ensureLLMReady() async {
        if settings.llmBackendMode == .localOllama {
            modelStatusText = "Ollama (\(settings.ollamaModelName))"
            isModelWarm = true
            return
        }

        modelStatusText = "Warming Qwen2.5-Coder…"
        isModelWarm = false
        do {
            _ = try await llamaServer.startIfNeeded()
            isModelWarm = true
            modelStatusText = "Model Warm"
            statusBanner = nil
        } catch {
            isModelWarm = false
            modelStatusText = "LLM Offline"
            statusBanner = error.localizedDescription
        }
    }

    public func restartLLMForBackendChange() async {
        activeGenerationTask?.cancel()
        if settings.llmBackendMode == .localOllama {
            await llamaServer.stop()
            await ensureLLMReady()
        } else {
            await ensureLLMReady()
        }
    }

    public func reloadWhisperModel() async {
        let variant = settings.selectedWhisperModel
        do {
            try await whisper.preload(variant: variant)
            statusBanner = nil
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    public func toggleListening() {
        if isListening {
            Task { await stopListening() }
        } else {
            Task { await startListening() }
        }
    }

    public func startListening() async {
        guard !isListening else { return }
        stopVoiceTest()

        do {
            try await whisper.preload(variant: settings.selectedWhisperModel)
        } catch {
            statusBanner = "Whisper model missing: \(error.localizedDescription)"
        }

        do {
            let pipeline = try DualAudioPipeline(
                speechThreshold: settings.vadSpeechThreshold,
                silenceDurationMs: settings.vadSilenceDurationMs,
                enableVoiceProcessing: settings.enableHardwareVoiceProcessing
            )
            pipeline.onLevels = { [weak self] mic, sys in
                Task { @MainActor in
                    guard let self else { return }
                    self.micLevel = mic
                    self.systemLevel = sys
                }
            }
            pipeline.onStatusMessage = { [weak self] msg in
                Task { @MainActor in
                    self?.statusBanner = msg
                }
            }
            pipeline.onSpeechSegment = { [weak self] event in
                Task { @MainActor in
                    self?.enqueueSpeechSegment(event)
                }
            }
            try await pipeline.start()
            audioPipeline = pipeline
            activeAudioBackend = pipeline.activeSystemBackend
            isListening = true
            statusBanner = nil
        } catch {
            isListening = false
            activeAudioBackend = "Idle"
            statusBanner = "Audio capture failed: \(error.localizedDescription)"
        }
    }

    public func stopListening() async {
        guard isListening else { return }
        isListening = false
        clearSTTSchedulerAndPendingTurn()
        if let pipeline = audioPipeline {
            await pipeline.stop()
        }
        audioPipeline = nil
        activeAudioBackend = "Idle"
        partialTranscript = nil
        micLevel = 0
        systemLevel = 0
    }

    public func shutdown() async {
        backgroundPruneTask?.cancel()
        backgroundPruneTask = nil
        clearMemory(isAppQuitting: true)
        stopVoiceTest()
        await stopListening()
        await whisper.unload()
        await llamaServer.stop()
        llmClient.invalidate()
        SessionCacheCleaner.purgeTransientSessionData(isAppQuitting: true)
    }

    public func clearMemory(isAppQuitting: Bool = false) {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        clearSTTSchedulerAndPendingTurn()
        memory.clear()
        questionDetector.clear()
        panelTracker.reset()
        answers.removeAll(keepingCapacity: false)
        transcriptEntries.removeAll(keepingCapacity: false)
        partialTranscript = nil
        partialInterviewerIndex = nil
        latestInterviewerTranscript = nil
        latestInterviewerIndex = nil
        lastCommittedInterviewerIndex = nil
        detectedInterviewerCount = 0
        hasCandidateAnsweredSinceTopCard = false
        lastInterviewerSegmentAt = .distantPast
        lastInterviewerRawText = ""
        recentSystemTranscripts.removeAll(keepingCapacity: false)
        recentSetupSentences.removeAll(keepingCapacity: false)
        answeredScreenQuestions.removeAll(keepingCapacity: false)
        pendingAnsweredQuestionsByCard.removeAll(keepingCapacity: false)
        latestSimilarityScore = nil
        latestMatchedRole = nil
        lastTTFTMs = nil
        statusBanner = nil
        presetTestPreview = nil

        audioPipeline?.resetSessionBuffers()
        let testState = self.voiceTestState
        voiceTestQueue.async {
            testState.buffer.removeAll(keepingCapacity: false)
        }
        llmClient.flushSessionBuffers()
        if !isAppQuitting {
            Task { await self.llamaServer.clearSessionKVCache() }
            SessionCacheCleaner.purgeTransientSessionData(isAppQuitting: false)
        }
    }

    public func forceAnswerLatestInterviewer() {
        // Flush any held incomplete interviewer chunks immediately with zero delay
        if !pendingInterviewerChunks.isEmpty {
            pendingInterviewerFlushTask?.cancel()
            pendingInterviewerFlushTask = nil
            let combined = InterviewerContinuationMerger.joinParts(pendingInterviewerChunks)
            let sim = pendingInterviewerSimilarity
            let idx = pendingInterviewerIndex
            pendingInterviewerChunks.removeAll(keepingCapacity: false)
            pendingInterviewerSimilarity = nil
            pendingInterviewerIndex = nil
            partialInterviewerIndex = nil
            partialTranscript = nil
            if !combined.isEmpty {
                handleFinalTranscript(
                    role: .interviewer,
                    text: combined,
                    similarityScore: sim,
                    forceTrigger: true,
                    interviewerIndex: idx
                )
                return
            }
        }

        if let text = latestInterviewerTranscript ?? memory.latestTurn(for: .interviewer)?.text,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = questionDetector.evaluate(text: text, forceTrigger: true)
            triggerAnswerGeneration(for: text, interviewerIndex: lastCommittedInterviewerIndex ?? latestInterviewerIndex)
            return
        }

        // If interviewer is mid-utterance, transcribe active speech snapshot immediately
        if let activeSpeech = audioPipeline?.activeInterviewerSpeechSnapshot() {
            let fallbackIdx = pendingInterviewerIndex ?? latestInterviewerIndex
            Task {
                if let text = try? await whisper.transcribe(samples16k: activeSpeech, isPartial: false),
                   !text.isEmpty {
                    handleFinalTranscript(
                        role: .interviewer,
                        text: text,
                        similarityScore: nil,
                        forceTrigger: true,
                        interviewerIndex: fallbackIdx
                    )
                }
            }
        }
    }

    public func expandAnswer(id: UUID? = nil) {
        let targetID = id ?? answers.first?.id
        guard let targetID, let index = answers.firstIndex(where: { $0.id == targetID }) else { return }
        let card = answers[index]
        guard !card.answerMarkdown.isEmpty else { return }

        let messages: [ChatMessage]
        if let problemContext = card.fullProblemContext, !problemContext.isEmpty {
            messages = PromptBuilder.buildScreenDeepDiveMessages(
                problemContext: problemContext,
                kind: card.screenProblemKind ?? .coding,
                previousAnswer: card.answerMarkdown
            )
        } else {
            messages = PromptBuilder.buildDeepDiveMessages(
                question: card.question,
                previousAnswer: card.answerMarkdown,
                memory: memory,
                interviewerIndex: card.interviewerIndex,
                isMultiInterviewerPanel: detectedInterviewerCount > 1
            )
        }
        answers[index].isStreaming = true
        answers[index].isExpanded = true
        answers[index].answerMarkdown += "\n\n---\n**Deep Dive:**\n\n"
        streamIntoCard(cardID: targetID, messages: messages, maxTokens: settings.deepDiveMaxTokens, append: true)
    }

    // MARK: - Preset Screen Capture & Solve (Coding / SQL)

    public func captureAndSolvePresetScreen() {
        guard !isCapturingScreen else { return }
        isCapturingScreen = true

        let presetMode = settings.screenPresetMode
        let displayID = settings.presetDisplayID
        let windowID = settings.presetWindowID
        let windowBundleID = settings.presetWindowAppBundleID
        let region = settings.presetRegion
        let presetLabel = settings.screenPresetSummary

        let placeholder = AnswerCardModel(
            question: "Capturing \(presetLabel)…",
            isStreaming: true,
            screenCaptureBadge: "Screen"
        )
        let cardID = placeholder.id
        answers.insert(placeholder, at: 0)
        if answers.count > 25 {
            answers.removeLast(answers.count - 25)
        }

        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturingScreen = false }

            do {
                let captured = try await ScreenProblemCapturer.captureCGImage(
                    presetMode: presetMode,
                    displayID: displayID,
                    windowID: windowID,
                    windowBundleID: windowBundleID,
                    region: region
                )

                let effectiveMode = captured.effectiveMode
                let rawAnalysis = try await Task.detached(priority: .userInitiated) {
                    try ScreenProblemExtractor.analyze(cgImage: captured.image, presetMode: effectiveMode)
                }.value

                guard let rawAnalysis else {
                    self.finishCard(
                        cardID,
                        error: "No readable text found on \(captured.sourceLabel). Try adjusting the preset region or window."
                    )
                    return
                }

                // Cross-capture deduplication: skip questions already answered in earlier captures of this session
                let existingNorms = self.answeredScreenQuestions.map(\.normalized)
                let dedup = rawAnalysis.filteringOutAnsweredQuestions(existingNorms)
                guard let analysis = dedup.filtered else {
                    self.answers.removeAll { $0.id == cardID }
                    self.statusBanner = "All \(dedup.totalDetected) question(s) on this screen were already answered below. Scroll to new questions or press ⌘⇧K to reset."
                    return
                }
                if dedup.skippedCount > 0 {
                    self.statusBanner = "Skipped \(dedup.skippedCount) already-answered question(s); answering \(analysis.questionCount) new."
                } else {
                    self.statusBanner = nil
                }

                let questionsToRecord = analysis.uniqueQuestions.isEmpty ? [analysis.headline] : analysis.uniqueQuestions
                self.pendingAnsweredQuestionsByCard[cardID] = questionsToRecord

                if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                    self.answers[idx].question = analysis.headline
                    self.answers[idx].questionParts = questionsToRecord
                    self.answers[idx].screenCaptureBadge = analysis.badgeLabel
                    self.answers[idx].screenProblemKind = analysis.kind
                    self.answers[idx].isMultiScreenQuestion = analysis.isMultiQuestion
                    self.answers[idx].fullProblemContext = analysis.cleanedProblemText
                }

                self.hasCandidateAnsweredSinceTopCard = false
                self.memory.append(
                    role: .interviewer,
                    text: analysis.memorySummaryText,
                    similarityScore: nil,
                    systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
                )
                let entry = TranscriptEntry(
                    role: .interviewer,
                    text: "[\(analysis.badgeLabel)] \(analysis.headline.replacingOccurrences(of: "\n", with: " | "))",
                    similarityScore: nil,
                    triggeredAnswer: true
                )
                self.transcriptEntries.append(entry)
                if self.transcriptEntries.count > 60 {
                    self.transcriptEntries.removeFirst(self.transcriptEntries.count - 60)
                }

                let messages = PromptBuilder.buildScreenProblemMessages(
                    analysis: analysis,
                    memory: self.memory
                )
                let maxTokens: Int
                if analysis.isMultiQuestion {
                    maxTokens = min(1400, max(600, analysis.questionCount * 210))
                } else if analysis.kind == .theory {
                    maxTokens = max(280, self.settings.defaultMaxTokens + 60)
                } else {
                    maxTokens = max(560, self.settings.deepDiveMaxTokens)
                }
                self.streamIntoCard(cardID: cardID, messages: messages, maxTokens: maxTokens, append: false)
            } catch {
                self.finishCard(cardID, error: error.localizedDescription)
            }
        }
    }

    public func testPresetScreenOCR() async {
        presetTestPreview = "Capturing…"
        let presetMode = settings.screenPresetMode
        let displayID = settings.presetDisplayID
        let windowID = settings.presetWindowID
        let windowBundleID = settings.presetWindowAppBundleID
        let region = settings.presetRegion

        do {
            let captured = try await ScreenProblemCapturer.captureCGImage(
                presetMode: presetMode,
                displayID: displayID,
                windowID: windowID,
                windowBundleID: windowBundleID,
                region: region
            )
            let effectiveMode = captured.effectiveMode
            let analysis = try await Task.detached(priority: .userInitiated) {
                try ScreenProblemExtractor.analyze(cgImage: captured.image, presetMode: effectiveMode)
            }.value

            if let analysis {
                let previewLines = analysis.cleanedProblemText
                    .components(separatedBy: .newlines)
                    .prefix(5)
                    .joined(separator: "\n")
                presetTestPreview = "[\(analysis.badgeLabel) • \(analysis.detectedLanguage)] from \(captured.sourceLabel)\n\(previewLines)"
            } else {
                presetTestPreview = "Captured \(captured.sourceLabel), but no readable text was detected."
            }
        } catch {
            presetTestPreview = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: - Core Speech Routing Pipeline

    private func clearSTTSchedulerAndPendingTurn() {
        sttConsumerTask?.cancel()
        sttConsumerTask = nil
        finalSegmentQueue.removeAll(keepingCapacity: false)
        latestPartialEvent = nil
        pendingInterviewerFlushTask?.cancel()
        pendingInterviewerFlushTask = nil
        pendingInterviewerChunks.removeAll(keepingCapacity: false)
        pendingInterviewerSimilarity = nil
        pendingInterviewerIndex = nil
        partialInterviewerIndex = nil
        pendingHoldStartedAt = .distantPast
        recentSetupSentences.removeAll(keepingCapacity: false)
    }

    private func handleTopicTransitionReset() {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        pendingInterviewerFlushTask?.cancel()
        pendingInterviewerFlushTask = nil
        pendingInterviewerChunks.removeAll(keepingCapacity: false)
        pendingInterviewerSimilarity = nil
        pendingInterviewerIndex = nil
        partialInterviewerIndex = nil
        pendingHoldStartedAt = .distantPast
        recentSetupSentences.removeAll(keepingCapacity: false)
        latestInterviewerTranscript = nil
        lastInterviewerRawText = ""
        lastInterviewerSegmentAt = .distantPast
        hasCandidateAnsweredSinceTopCard = false
        partialTranscript = nil
        memory.clear()
        questionDetector.clear()
        answers.removeAll { $0.screenCaptureBadge == nil }
        Task { await self.llamaServer.clearSessionKVCache() }
    }

    private func enqueueSpeechSegment(_ event: SpeechSegmentEvent) {
        // Early pre-ONNX / pre-Whisper open-speaker bleed drop so echoes never stall real interviewer speech
        if event.source == .microphone,
           !settings.enableHardwareVoiceProcessing,
           (audioPipeline?.hasRecentSystemAudioActivity ?? false),
           !event.hadDirectMicDominance {
            return
        }

        if event.isPartial {
            // Never let partials build up ahead of final segments: keep only 1 latest overwriteable slot
            latestPartialEvent = event
        } else {
            if latestPartialEvent?.source == event.source {
                latestPartialEvent = nil
            }
            finalSegmentQueue.append(event)
            if finalSegmentQueue.count > 4 {
                finalSegmentQueue.removeFirst(finalSegmentQueue.count - 4)
            }
        }

        guard sttConsumerTask == nil else { return }
        sttConsumerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.sttConsumerTask = nil }
            while !Task.isCancelled {
                let nextEvent: SpeechSegmentEvent
                if !self.finalSegmentQueue.isEmpty {
                    nextEvent = self.finalSegmentQueue.removeFirst()
                } else if let partial = self.latestPartialEvent {
                    self.latestPartialEvent = nil
                    nextEvent = partial
                } else {
                    break
                }
                await self.processSpeechSegment(nextEvent)
            }
        }
    }

    private static let explicitTopicSwitchPrefixes: [String] = [
        "next question", "moving on", "let's move on", "lets move on",
        "let's switch gears", "lets switch gears", "switching gears",
        "different topic", "changing topics", "another question",
        "new question", "second question", "third question"
    ]

    /// Holds unfinished interviewer speech chunks briefly until the utterance looks complete
    /// and live system speech stops, then commits the combined question to `handleFinalTranscript`.
    public func ingestLiveSpeechTranscript(
        role: SpeakerRole,
        text: String,
        similarityScore: Float?,
        interviewerIndex: Int? = nil,
        settleCompleteDelaySeconds: TimeInterval = 0.22
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if role == .candidate {
            // Candidate began speaking -> commit any waiting interviewer turn immediately before recording candidate speech
            flushPendingInterviewerChunksNow()
            if !recentSetupSentences.isEmpty {
                let setupJoined = InterviewerContinuationMerger.joinParts(recentSetupSentences.map(\.text))
                let setupIdx = recentSetupSentences.last?.interviewerIndex
                recentSetupSentences.removeAll(keepingCapacity: false)
                if !setupJoined.isEmpty {
                    memory.append(
                        role: .interviewer,
                        text: setupJoined,
                        interviewerIndex: setupIdx,
                        systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
                    )
                }
            }
            handleFinalTranscript(
                role: .candidate,
                text: trimmed,
                similarityScore: similarityScore,
                forceTrigger: false
            )
            return
        }

        if let idx = interviewerIndex {
            detectedInterviewerCount = max(detectedInterviewerCount, panelTracker.detectedInterviewerCount, idx)
            latestInterviewerIndex = idx
        }

        // Speaker-change turn isolation: never concatenate two different interviewers' speech into one prompt.
        if !pendingInterviewerChunks.isEmpty,
           let activeIdx = pendingInterviewerIndex,
           let incomingIdx = interviewerIndex,
           activeIdx != incomingIdx {
            flushPendingInterviewerChunksNow()
        }

        let transition = TopicRelevanceFilter.detectTopicTransition(trimmed)
        let workingTrimmed: String
        if transition.isTransition {
            handleTopicTransitionReset()
            if transition.remainderQuestion.isEmpty {
                let entry = TranscriptEntry(
                    role: .interviewer,
                    text: trimmed,
                    similarityScore: similarityScore,
                    triggeredAnswer: false,
                    interviewerIndex: interviewerIndex ?? latestInterviewerIndex
                )
                transcriptEntries.append(entry)
                if transcriptEntries.count > 60 {
                    transcriptEntries.removeFirst(transcriptEntries.count - 60)
                }
                return
            }
            workingTrimmed = transition.remainderQuestion
        } else {
            workingTrimmed = trimmed
        }

        let normalized = QuestionDetector.normalize(workingTrimmed)

        // Ignore duplicate stutter inside active hold buffer
        if let last = pendingInterviewerChunks.last,
           QuestionDetector.normalizedSimilarity(normalized, QuestionDetector.normalize(last)) > 0.85 {
            schedulePendingInterviewerFlush(baseDelay: settleCompleteDelaySeconds)
            return
        }

        if pendingInterviewerChunks.isEmpty {
            pendingHoldStartedAt = Date()
        }
        pendingInterviewerChunks.append(workingTrimmed)
        pendingInterviewerSimilarity = similarityScore
        pendingInterviewerIndex = interviewerIndex ?? pendingInterviewerIndex
        partialInterviewerIndex = pendingInterviewerIndex

        let combined = InterviewerContinuationMerger.joinParts(pendingInterviewerChunks)
        partialTranscript = (role: .interviewer, text: combined + " …")

        let reachedMaxChunks = pendingInterviewerChunks.count >= maxPendingChunks
        let holdSeconds: TimeInterval
        if reachedMaxChunks {
            holdSeconds = 0.05
        } else {
            switch UtteranceCompletenessEvaluator.evaluate(combined) {
            case .complete:
                holdSeconds = settleCompleteDelaySeconds
            case .incomplete(_, let recommended):
                holdSeconds = recommended
            }
        }
        schedulePendingInterviewerFlush(baseDelay: holdSeconds)
    }

    private func schedulePendingInterviewerFlush(baseDelay: TimeInterval) {
        pendingInterviewerFlushTask?.cancel()
        let delayNs = UInt64(max(0, baseDelay) * 1_000_000_000)

        pendingInterviewerFlushTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard let self, !Task.isCancelled else { return }

            // Wait while the interviewer is still actively speaking (bounded by maxSpeechHoldSeconds)
            while self.audioPipeline?.isInterviewerCurrentlySpeaking == true,
                  Date().timeIntervalSince(self.pendingHoldStartedAt) < self.maxSpeechHoldSeconds {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { return }
                if self.audioPipeline?.isInterviewerCurrentlySpeaking == false {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                }
            }

            self.flushPendingInterviewerChunksNow()
        }
    }

    private func flushPendingInterviewerChunksNow() {
        pendingInterviewerFlushTask?.cancel()
        pendingInterviewerFlushTask = nil
        guard !pendingInterviewerChunks.isEmpty else { return }

        let combined = InterviewerContinuationMerger.joinParts(pendingInterviewerChunks)
        let sim = pendingInterviewerSimilarity
        let idx = pendingInterviewerIndex
        pendingInterviewerChunks.removeAll(keepingCapacity: false)
        pendingInterviewerSimilarity = nil
        pendingInterviewerIndex = nil
        partialInterviewerIndex = nil
        pendingHoldStartedAt = .distantPast
        partialTranscript = nil

        guard !combined.isEmpty else { return }
        handleFinalTranscript(
            role: .interviewer,
            text: combined,
            similarityScore: sim,
            forceTrigger: false,
            interviewerIndex: idx
        )
    }

    func processSpeechSegment(_ event: SpeechSegmentEvent) async {
        // 1. Speaker embedding extraction for candidate voiceprint filtering and multi-interviewer panel clustering
        var extractedEmbedding: [Float]?
        var similarity: Float?
        if let verifier = speakerVerifier,
           event.samples16k.count >= SpeakerVerifier.minimumSamples,
           (enrolledVoiceprint != nil || (event.source == .systemAudio && !event.isPartial)) {
            let embedding = await Task.detached(priority: .userInitiated) {
                verifier.extractEmbedding(samples16kMono: event.samples16k)
            }.value
            extractedEmbedding = embedding
            if let enrolled = enrolledVoiceprint, let embedding {
                similarity = SpeakerVerifier.cosineSimilarity(embedding, enrolled.embedding)
            }
        }

        // Software acoustic speaker-bleed guard when hardware VoiceProcessingIO is OFF (default).
        // Prevents loud YouTube / call audio playing over speakers from polluting [Candidate] memory or triggering false repeats.
        if event.source == .microphone,
           !settings.enableHardwareVoiceProcessing,
           (audioPipeline?.hasRecentSystemAudioActivity ?? false),
           enrolledVoiceprint != nil,
           let sim = similarity,
           sim < settings.speakerSimilarityThreshold {
            return
        }

        // 2. Transcribe via preloaded Whisper.
        // Only hint from the current in-progress interviewer turn so unrelated earlier questions never bias decoding.
        let contextHint: String? = (event.source == .systemAudio && !pendingInterviewerChunks.isEmpty)
            ? InterviewerContinuationMerger.joinParts(pendingInterviewerChunks)
            : nil
        guard let text = try? await whisper.transcribe(
            samples16k: event.samples16k,
            isPartial: event.isPartial,
            contextHint: contextHint
        ),
              !text.isEmpty else {
            return
        }

        let now = Date()
        recentSystemTranscripts.removeAll { now.timeIntervalSince($0.timestamp) > 6.0 }
        let normalizedText = QuestionDetector.normalize(text)

        // Open-speaker echo filter: drop mic segments mirroring system audio heard in the last 6 seconds
        if event.source == .microphone,
           !settings.enableHardwareVoiceProcessing,
           !normalizedText.isEmpty,
           recentSystemTranscripts.contains(where: {
               QuestionDetector.normalizedSimilarity(normalizedText, $0.normalized) > 0.70
           }) {
            return
        }

        // Joint voice + linguistic verification prevents same-accent interviewers (e.g. YouTube mock interviews)
        // from being misclassified as the candidate, and prevents third-party mock answers from spamming the LLM.
        let recentMicOverlap = audioPipeline?.hasRecentMicActivity ?? false
        let decision = SpeakerRouter.verifyWithTranscript(
            source: event.source,
            similarityScore: similarity,
            threshold: settings.speakerSimilarityThreshold,
            transcript: text,
            recentMicDirectSpeechOverlap: recentMicOverlap
        )

        if event.source == .systemAudio && !event.isPartial && !normalizedText.isEmpty {
            recentSystemTranscripts.append((normalized: normalizedText, timestamp: now))
        }

        var segmentInterviewerIndex: Int?
        if decision.role == .interviewer && !event.isPartial {
            let identity = panelTracker.identifyOrRegister(
                embedding: extractedEmbedding,
                segmentSampleCount: event.samples16k.count,
                now: now
            )
            segmentInterviewerIndex = identity.index
            detectedInterviewerCount = max(detectedInterviewerCount, identity.totalPanelists)
            latestInterviewerIndex = identity.index
        }

        latestSimilarityScore = similarity
        latestMatchedRole = decision.role

        if !decision.shouldAppendToMemory && !decision.shouldTriggerLLM {
            if !event.isPartial {
                let entry = TranscriptEntry(
                    role: decision.role,
                    text: text,
                    similarityScore: similarity,
                    triggeredAnswer: false,
                    interviewerIndex: segmentInterviewerIndex
                )
                transcriptEntries.append(entry)
                if transcriptEntries.count > 60 {
                    transcriptEntries.removeFirst(transcriptEntries.count - 60)
                }
            }
            return
        }

        if event.isPartial {
            partialInterviewerIndex = (decision.role == .interviewer) ? (pendingInterviewerIndex ?? latestInterviewerIndex) : nil
            partialTranscript = (role: decision.role, text: text)
            return
        }

        partialTranscript = nil
        partialInterviewerIndex = nil
        ingestLiveSpeechTranscript(
            role: decision.role,
            text: text,
            similarityScore: similarity,
            interviewerIndex: segmentInterviewerIndex
        )
    }

    public func handleFinalTranscript(
        role: SpeakerRole,
        text: String,
        similarityScore: Float?,
        forceTrigger: Bool,
        interviewerIndex: Int? = nil
    ) {
        if role == .candidate {
            let topAge = answers.first.map { Date().timeIntervalSince($0.timestamp) }
            let intent = CandidateQuestionCorrectionDetector.evaluate(
                candidateText: text,
                topCardQuestion: answers.first?.question,
                topCardAgeSeconds: topAge,
                hasCandidateAnsweredSinceTopCard: hasCandidateAnsweredSinceTopCard
            )
            if case .correctedQuestion(let cleanQuestion, let replaceTopCard, _) = intent {
                memory.correctLatestInterviewerTurn(
                    with: cleanQuestion,
                    systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
                )
                latestInterviewerTranscript = cleanQuestion
                questionDetector.recordTriggered(text: cleanQuestion)
                hasCandidateAnsweredSinceTopCard = false
                let canReplaceTopCard = replaceTopCard && (answers.first?.screenCaptureBadge == nil)
                applyCandidateCorrectedQuestion(cleanQuestion, replaceTopCard: canReplaceTopCard)

                let entry = TranscriptEntry(
                    role: .candidate,
                    text: "↻ Corrected Q: \(cleanQuestion)",
                    similarityScore: similarityScore,
                    triggeredAnswer: true
                )
                transcriptEntries.append(entry)
                if transcriptEntries.count > 60 {
                    transcriptEntries.removeFirst(transcriptEntries.count - 60)
                }
                return
            }

            hasCandidateAnsweredSinceTopCard = true
            memory.append(
                role: .candidate,
                text: text,
                similarityScore: similarityScore,
                systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
            )
            let entry = TranscriptEntry(
                role: .candidate,
                text: text,
                similarityScore: similarityScore,
                triggeredAnswer: false
            )
            transcriptEntries.append(entry)
            if transcriptEntries.count > 60 {
                transcriptEntries.removeFirst(transcriptEntries.count - 60)
            }
            return
        }

        // Interviewer utterance: prune expired/different-speaker setup sentences and detect topic transitions
        let now = Date()
        let effectiveInterviewerIndex = interviewerIndex ?? latestInterviewerIndex
        recentSetupSentences.removeAll { item in
            now.timeIntervalSince(item.timestamp) > maxSetupSentenceAgeSeconds
                || (effectiveInterviewerIndex != nil && item.interviewerIndex != nil && item.interviewerIndex != effectiveInterviewerIndex)
        }

        let transition = TopicRelevanceFilter.detectTopicTransition(text)
        let workingText: String
        if transition.isTransition {
            handleTopicTransitionReset()
            if transition.remainderQuestion.isEmpty {
                let entry = TranscriptEntry(
                    role: .interviewer,
                    text: text,
                    similarityScore: similarityScore,
                    triggeredAnswer: false,
                    interviewerIndex: effectiveInterviewerIndex
                )
                transcriptEntries.append(entry)
                if transcriptEntries.count > 60 {
                    transcriptEntries.removeFirst(transcriptEntries.count - 60)
                }
                return
            }
            workingText = transition.remainderQuestion
        } else {
            workingText = text
        }

        lastCommittedInterviewerIndex = effectiveInterviewerIndex
        let gapSinceLastInterviewer = now.timeIntervalSince(lastInterviewerSegmentAt)
        lastInterviewerSegmentAt = now
        lastInterviewerRawText = workingText

        if !forceTrigger,
           let topCard = answers.first,
           topCard.screenCaptureBadge == nil {
            let isSameInterviewer = (topCard.interviewerIndex == nil || effectiveInterviewerIndex == nil || topCard.interviewerIndex == effectiveInterviewerIndex)
            if case .mergeIntoActiveCard(let combinedQuestion, let updatedParts, let addedCount) = InterviewerContinuationMerger.evaluate(
                newUtterance: workingText,
                existingParts: topCard.questionParts,
                timeSinceLastInterviewerPart: gapSinceLastInterviewer,
                hasCandidateAnsweredSinceTopCard: hasCandidateAnsweredSinceTopCard,
                isSameInterviewer: isSameInterviewer
            ) {
                recentSetupSentences.removeAll(keepingCapacity: false)
                latestInterviewerTranscript = combinedQuestion
                memory.correctLatestInterviewerTurn(
                    with: combinedQuestion,
                    interviewerIndex: topCard.interviewerIndex ?? effectiveInterviewerIndex,
                    systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
                )
                questionDetector.recordTriggered(text: workingText)
                questionDetector.recordTriggered(text: combinedQuestion)

                let cardID = answers[0].id
                answers[0].question = combinedQuestion
                answers[0].questionParts = updatedParts
                answers[0].addedFactsCount = addedCount
                answers[0].answerMarkdown = ""
                answers[0].isStreaming = true
                answers[0].isExpanded = false
                answers[0].ttftMs = nil
                answers[0].totalMs = nil
                answers[0].errorText = nil

                let messages = PromptBuilder.buildAnswerMessages(
                    question: combinedQuestion,
                    memory: memory,
                    interviewerIndex: answers[0].interviewerIndex ?? effectiveInterviewerIndex,
                    isMultiInterviewerPanel: detectedInterviewerCount > 1
                )
                let reloadMaxTokens = min(340, settings.defaultMaxTokens + 60)
                streamIntoCard(cardID: cardID, messages: messages, maxTokens: reloadMaxTokens, append: false)

                let entry = TranscriptEntry(
                    role: .interviewer,
                    text: "+ Added: \(workingText)",
                    similarityScore: similarityScore,
                    triggeredAnswer: true,
                    interviewerIndex: effectiveInterviewerIndex
                )
                transcriptEntries.append(entry)
                if transcriptEntries.count > 60 {
                    transcriptEntries.removeFirst(transcriptEntries.count - 60)
                }
                return
            }
        }

        let eval = questionDetector.evaluate(text: workingText, forceTrigger: forceTrigger)
        if eval.shouldTrigger {
            let workingNorm = QuestionDetector.normalize(workingText)
            let keptSetup = recentSetupSentences.filter {
                QuestionDetector.normalizedSimilarity(QuestionDetector.normalize($0.text), workingNorm) <= 0.85
            }
            let allParts = keptSetup.map(\.text) + [workingText]
            let connectedQuestion = InterviewerContinuationMerger.joinParts(allParts)
            recentSetupSentences.removeAll(keepingCapacity: false)
            partialTranscript = nil
            questionDetector.recordTriggered(text: connectedQuestion)

            // Determine whether this is a brand-new unrelated topic vs follow-up or concurrent panelist
            let snapshotBeforeAppend = memory.snapshot()
            let relevantPrior = TopicRelevanceFilter.selectRelevantContext(
                for: connectedQuestion,
                historyTurns: snapshotBeforeAppend.turns,
                earlierTopicsSummary: snapshotBeforeAppend.summary
            )
            let isConcurrentDifferentPanelist: Bool = {
                guard let topCard = answers.first,
                      topCard.screenCaptureBadge == nil,
                      !hasCandidateAnsweredSinceTopCard,
                      now.timeIntervalSince(topCard.timestamp) <= 10.0,
                      let topIdx = topCard.interviewerIndex,
                      let curIdx = effectiveInterviewerIndex else {
                    return false
                }
                return topIdx != curIdx
            }()
            if relevantPrior.turns.isEmpty && relevantPrior.summary.isEmpty && !isConcurrentDifferentPanelist {
                answers.removeAll { $0.screenCaptureBadge == nil }
            }

            memory.append(
                role: role,
                text: connectedQuestion,
                similarityScore: similarityScore,
                interviewerIndex: effectiveInterviewerIndex,
                systemPromptTokens: PromptBuilder.systemPromptTokenEstimate
            )
            latestInterviewerTranscript = connectedQuestion
            hasCandidateAnsweredSinceTopCard = false
            triggerAnswerGeneration(
                for: connectedQuestion,
                questionParts: allParts,
                interviewerIndex: effectiveInterviewerIndex
            )

            let entry = TranscriptEntry(
                role: role,
                text: workingText,
                similarityScore: similarityScore,
                triggeredAnswer: true,
                interviewerIndex: effectiveInterviewerIndex
            )
            transcriptEntries.append(entry)
            if transcriptEntries.count > 60 {
                transcriptEntries.removeFirst(transcriptEntries.count - 60)
            }
            return
        }

        // Non-triggering utterance: hold substantive setup sentences briefly across pauses to connect with the upcoming question
        let workingNorm = QuestionDetector.normalize(workingText)
        let workingWordCount = workingNorm.split(separator: " ").count
        let isNarrative: Bool = {
            if case .candidateAnswerNarrative = InterviewerRoleVerifier.analyze(workingText) { return true }
            return false
        }()
        let isHandoff = QuestionDetector.isPanelHandoffOrLogistics(
            workingNorm,
            hasTechnicalKeyword: QuestionDetector.hasTechnicalKeyword(workingNorm)
        )
        let isBackchannel = QuestionDetector.isPureBackchannel(workingNorm)

        if isHandoff {
            recentSetupSentences.removeAll(keepingCapacity: false)
            if answers.first?.isStreaming == false {
                hasCandidateAnsweredSinceTopCard = true
            }
        }

        let isDifferentPanelistShortlyAfterTop: Bool = {
            guard let top = answers.first,
                  top.screenCaptureBadge == nil,
                  let topIdx = top.interviewerIndex,
                  let curIdx = effectiveInterviewerIndex else {
                return false
            }
            return topIdx != curIdx && now.timeIntervalSince(top.timestamp) < 45.0
        }()

        if workingWordCount >= 4 && workingWordCount <= 30 && !isBackchannel && !isHandoff && !isNarrative && !isDifferentPanelistShortlyAfterTop {
            recentSetupSentences.append((text: workingText, timestamp: now, interviewerIndex: effectiveInterviewerIndex))
            if recentSetupSentences.count > 3 {
                recentSetupSentences.removeFirst(recentSetupSentences.count - 3)
            }
            let joinedSetup = InterviewerContinuationMerger.joinParts(recentSetupSentences.map(\.text))
            latestInterviewerTranscript = joinedSetup
            partialInterviewerIndex = effectiveInterviewerIndex
            partialTranscript = (role: .interviewer, text: joinedSetup + " …")
        }

        let entry = TranscriptEntry(
            role: role,
            text: workingText,
            similarityScore: similarityScore,
            triggeredAnswer: false,
            interviewerIndex: effectiveInterviewerIndex
        )
        transcriptEntries.append(entry)
        if transcriptEntries.count > 60 {
            transcriptEntries.removeFirst(transcriptEntries.count - 60)
        }
    }

    private func applyCandidateCorrectedQuestion(_ cleanQuestion: String, replaceTopCard: Bool) {
        if replaceTopCard, !answers.isEmpty {
            let cardID = answers[0].id
            let targetInterviewerIndex = answers[0].interviewerIndex
            answers[0].question = cleanQuestion
            answers[0].questionParts = [cleanQuestion]
            answers[0].addedFactsCount = 0
            answers[0].wasCorrectedByCandidate = true
            answers[0].answerMarkdown = ""
            answers[0].isStreaming = true
            answers[0].isExpanded = false
            answers[0].ttftMs = nil
            answers[0].totalMs = nil
            answers[0].errorText = nil
            let messages = PromptBuilder.buildAnswerMessages(
                question: cleanQuestion,
                memory: memory,
                interviewerIndex: targetInterviewerIndex,
                isMultiInterviewerPanel: detectedInterviewerCount > 1
            )
            streamIntoCard(cardID: cardID, messages: messages, maxTokens: settings.defaultMaxTokens, append: false)
        } else {
            let card = AnswerCardModel(
                question: cleanQuestion,
                wasCorrectedByCandidate: true,
                interviewerIndex: latestInterviewerIndex
            )
            answers.insert(card, at: 0)
            if answers.count > 25 {
                answers.removeLast(answers.count - 25)
            }
            let messages = PromptBuilder.buildAnswerMessages(
                question: cleanQuestion,
                memory: memory,
                interviewerIndex: card.interviewerIndex,
                isMultiInterviewerPanel: detectedInterviewerCount > 1
            )
            streamIntoCard(cardID: card.id, messages: messages, maxTokens: settings.defaultMaxTokens, append: false)
        }
    }

    private func triggerAnswerGeneration(
        for question: String,
        questionParts: [String]? = nil,
        interviewerIndex: Int? = nil
    ) {
        let card = AnswerCardModel(
            question: question,
            questionParts: questionParts,
            interviewerIndex: interviewerIndex
        )
        answers.insert(card, at: 0) // Reverse-chronological: newest pinned at top
        if answers.count > 25 {
            answers.removeLast(answers.count - 25)
        }

        let messages = PromptBuilder.buildAnswerMessages(
            question: question,
            memory: memory,
            interviewerIndex: interviewerIndex,
            isMultiInterviewerPanel: detectedInterviewerCount > 1
        )
        streamIntoCard(cardID: card.id, messages: messages, maxTokens: settings.defaultMaxTokens, append: false)
    }

    private func streamIntoCard(cardID: UUID, messages: [ChatMessage], maxTokens: Int, append: Bool) {
        activeGenerationTask?.cancel()

        let mode = settings.llmBackendMode
        let ollamaEndpoint = settings.ollamaEndpoint
        let ollamaModel = settings.ollamaModelName
        let temp = settings.temperature
        let topP = settings.topP

        activeGenerationTask = Task { [weak self] in
            guard let self else { return }

            let baseURL: URL
            let modelParam: String?
            let cachePrompt: Bool

            if mode == .localOllama {
                guard let parsed = URL(string: ollamaEndpoint) else {
                    self.finishCard(cardID, error: "Invalid Ollama URL: \(ollamaEndpoint)")
                    return
                }
                baseURL = parsed
                modelParam = ollamaModel
                cachePrompt = false
            } else {
                do {
                    baseURL = try await self.llamaServer.startIfNeeded()
                    self.isModelWarm = true
                    self.modelStatusText = "Model Warm"
                    modelParam = nil
                    cachePrompt = true
                } catch {
                    if error is CancellationError && Task.isCancelled {
                        self.pendingAnsweredQuestionsByCard.removeValue(forKey: cardID)
                        if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                            self.answers[idx].isStreaming = false
                        }
                        return
                    }
                    self.pendingAnsweredQuestionsByCard.removeValue(forKey: cardID)
                    self.finishCard(cardID, error: error.localizedDescription)
                    return
                }
            }

            var attempts = 0
            while true {
                attempts += 1
                var emittedAnyToken = false
                var buffer = append ? self.currentCardText(cardID) : ""

                do {
                    let activeBaseURL: URL
                    if attempts > 1 && mode == .bundledLlamaServer {
                        await self.llamaServer.stop()
                        activeBaseURL = try await self.llamaServer.startIfNeeded()
                        self.isModelWarm = true
                        self.modelStatusText = "Model Warm"
                    } else {
                        activeBaseURL = baseURL
                    }

                    let stream = self.llmClient.streamChatCompletion(
                        baseURL: activeBaseURL,
                        model: modelParam,
                        messages: messages,
                        maxTokens: maxTokens,
                        temperature: temp,
                        topP: topP,
                        cachePrompt: cachePrompt
                    )

                    for try await event in stream {
                        if Task.isCancelled { break }
                        switch event {
                        case .token(let delta, let ttft):
                            emittedAnyToken = true
                            buffer.append(delta)
                            if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                                if let screenKind = self.answers[idx].screenProblemKind {
                                    self.answers[idx].answerMarkdown = AnswerHumanizer.humanizeScreenAnswer(
                                        buffer,
                                        kind: screenKind,
                                        isMultiQuestion: self.answers[idx].isMultiScreenQuestion,
                                        question: self.answers[idx].question,
                                        isFinal: false
                                    )
                                } else {
                                    self.answers[idx].answerMarkdown = AnswerHumanizer.humanizeVoiceAnswer(
                                        buffer,
                                        question: self.answers[idx].question,
                                        isFinal: false
                                    )
                                }
                                if let ttft {
                                    self.answers[idx].ttftMs = ttft
                                    self.lastTTFTMs = ttft
                                }
                            }
                        case .finished(_, let ttft, let totalMs):
                            if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                                let finalMarkdown: String
                                if let screenKind = self.answers[idx].screenProblemKind {
                                    finalMarkdown = AnswerHumanizer.humanizeScreenAnswer(
                                        buffer,
                                        kind: screenKind,
                                        isMultiQuestion: self.answers[idx].isMultiScreenQuestion,
                                        question: self.answers[idx].question,
                                        isFinal: true
                                    )
                                } else {
                                    finalMarkdown = AnswerHumanizer.humanizeVoiceAnswer(
                                        buffer,
                                        question: self.answers[idx].question,
                                        isFinal: true
                                    )
                                }
                                self.answers[idx].answerMarkdown = finalMarkdown
                                self.answers[idx].isStreaming = false
                                self.answers[idx].ttftMs = ttft ?? self.answers[idx].ttftMs
                                self.answers[idx].totalMs = totalMs
                                if let ttft {
                                    self.lastTTFTMs = ttft
                                }
                                // Only mark screen questions as answered once a non-empty answer finishes
                                if !finalMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   let pending = self.pendingAnsweredQuestionsByCard.removeValue(forKey: cardID) {
                                    let now = Date()
                                    for q in pending {
                                        let norm = ScreenProblemExtractor.canonicalQuestionNorm(q)
                                        if !norm.isEmpty {
                                            self.answeredScreenQuestions.append((question: q, normalized: norm, timestamp: now))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                        self.answers[idx].isStreaming = false
                    }
                    break
                } catch {
                    if error is CancellationError && Task.isCancelled {
                        self.pendingAnsweredQuestionsByCard.removeValue(forKey: cardID)
                        if let idx = self.answers.firstIndex(where: { $0.id == cardID }) {
                            self.answers[idx].isStreaming = false
                        }
                        break
                    }
                    let shouldRetryServer = mode == .bundledLlamaServer
                        && !emittedAnyToken
                        && attempts == 1
                        && !Task.isCancelled
                    if shouldRetryServer {
                        self.modelStatusText = "Restarting LLM…"
                        continue
                    }
                    self.pendingAnsweredQuestionsByCard.removeValue(forKey: cardID)
                    self.finishCard(cardID, error: error.localizedDescription)
                    break
                }
            }
        }
    }

    private func currentCardText(_ cardID: UUID) -> String {
        answers.first(where: { $0.id == cardID })?.answerMarkdown ?? ""
    }

    private func finishCard(_ cardID: UUID, error: String?) {
        guard let idx = answers.firstIndex(where: { $0.id == cardID }) else { return }
        answers[idx].isStreaming = false
        answers[idx].errorText = error
    }

    // MARK: - Voice Enrollment & Calibration Helpers

    public func computeEmbeddingFromSamples(_ samples: [Float]) async -> [Float]? {
        if speakerVerifier == nil {
            speakerVerifier = try? SpeakerVerifier()
        }
        guard let verifier = speakerVerifier else { return nil }
        return await Task.detached(priority: .userInitiated) {
            verifier.extractEmbedding(samples16kMono: samples)
        }.value
    }

    public func saveEnrolledEmbeddings(_ embeddings: [[Float]]) throws {
        let centroid = VoiceprintStore.computeCentroid(embeddings: embeddings)
        guard !centroid.isEmpty else {
            throw VoiceprintStoreError.emptyEmbedding
        }
        try voiceprintStore.save(embedding: centroid, sampleCount: embeddings.count)
        reloadVoiceprint()
    }

    public func startVoiceTest() {
        guard !isTestingVoice else { return }
        guard enrolledVoiceprint != nil else { return }
        if speakerVerifier == nil {
            speakerVerifier = try? SpeakerVerifier()
        }
        guard let verifier = speakerVerifier, let enrolled = enrolledVoiceprint else { return }

        let capture = MicrophoneAudioCapture()
        let testState = self.voiceTestState
        self.voiceTestQueue.sync {
            testState.buffer.removeAll()
            testState.lastEval = .distantPast
        }

        capture.onSamples16k = { [weak self] samples, level in
            guard let self else { return }
            Task { @MainActor in
                self.liveTestMicLevel = level
            }
            self.voiceTestQueue.async {
                testState.buffer.append(contentsOf: samples)
                let maxBuf = 24_000 // 1.5s sliding window
                if testState.buffer.count > maxBuf {
                    testState.buffer.removeFirst(testState.buffer.count - maxBuf)
                }
                let now = Date()
                if testState.buffer.count >= SpeakerVerifier.minimumSamples,
                   now.timeIntervalSince(testState.lastEval) >= 0.35 {
                    testState.lastEval = now
                    let window = testState.buffer
                    if let emb = verifier.extractEmbedding(samples16kMono: window) {
                        let sim = SpeakerVerifier.cosineSimilarity(emb, enrolled.embedding)
                        Task { @MainActor in
                            self.liveTestSimilarity = max(0, sim)
                        }
                    }
                }
            }
        }

        Task {
            let ok = await MicrophoneAudioCapture.requestPermissionIfNeeded()
            guard ok else { return }
            do {
                try capture.start()
                voiceTestCapture = capture
                isTestingVoice = true
            } catch {
                statusBanner = "Voice test mic error: \(error.localizedDescription)"
            }
        }
    }

    public func stopVoiceTest() {
        voiceTestCapture?.stop()
        voiceTestCapture = nil
        isTestingVoice = false
        liveTestMicLevel = 0
        let testState = self.voiceTestState
        voiceTestQueue.async {
            testState.buffer.removeAll()
        }
    }

    public func applyVADSettings() {
        audioPipeline?.reconfigureVAD(
            speechThreshold: settings.vadSpeechThreshold,
            silenceDurationMs: settings.vadSilenceDurationMs
        )
    }
}
