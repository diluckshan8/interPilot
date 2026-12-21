import Foundation
@testable import InterPilotCore
import Testing

@Suite("Speaker Routing & Voiceprint Filtering")
struct SpeakerRoutingTests {
    @Test("Cosine similarity math handles identical, orthogonal, opposite, and zero vectors")
    func cosineSimilarityMath() {
        let a: [Float] = [1, 0, 0, 0]
        let b: [Float] = [0, 1, 0, 0]
        let c: [Float] = [-1, 0, 0, 0]
        let zero: [Float] = [0, 0, 0, 0]

        #expect(abs(SpeakerVerifier.cosineSimilarity(a, a) - 1.0) < 1e-5)
        #expect(abs(SpeakerVerifier.cosineSimilarity(a, b)) < 1e-5)
        #expect(abs(SpeakerVerifier.cosineSimilarity(a, c) + 1.0) < 1e-5)
        #expect(SpeakerVerifier.cosineSimilarity(a, zero) == 0)
        #expect(SpeakerVerifier.cosineSimilarity(a, [1, 0]) == 0)
    }

    @Test("Microphone stream always routes to Candidate and never triggers LLM")
    func microphoneAlwaysCandidate() {
        let lowSimDecision = SpeakerRouter.route(source: .microphone, similarityScore: 0.05, threshold: 0.40)
        #expect(lowSimDecision.role == .candidate)
        #expect(lowSimDecision.shouldAppendToMemory == true)
        #expect(lowSimDecision.shouldTriggerLLM == false)

        let nilSimDecision = SpeakerRouter.route(source: .microphone, similarityScore: nil, threshold: 0.40)
        #expect(nilSimDecision.role == .candidate)
        #expect(nilSimDecision.shouldAppendToMemory == true)
        #expect(nilSimDecision.shouldTriggerLLM == false)
    }

    @Test("System audio matching Candidate voiceprint updates memory without triggering LLM")
    func systemAudioCandidateMatchIgnored() {
        let match = SpeakerRouter.route(source: .systemAudio, similarityScore: 0.42, threshold: 0.40)
        #expect(match.role == .candidate)
        #expect(match.shouldAppendToMemory == true)
        #expect(match.shouldTriggerLLM == false)

        let exactBoundary = SpeakerRouter.route(source: .systemAudio, similarityScore: 0.40, threshold: 0.40)
        #expect(exactBoundary.role == .candidate)
        #expect(exactBoundary.shouldTriggerLLM == false)
    }

    @Test("System audio below threshold routes to Interviewer and allows LLM trigger")
    func systemAudioInterviewerTriggers() {
        let interviewer = SpeakerRouter.route(source: .systemAudio, similarityScore: 0.18, threshold: 0.40)
        #expect(interviewer.role == .interviewer)
        #expect(interviewer.shouldAppendToMemory == true)
        #expect(interviewer.shouldTriggerLLM == true)
    }

    @Test("VoiceprintStore binary round-trip and centroid normalization")
    func voiceprintBinaryRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ip_vp_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = VoiceprintStore(fileURL: tempDir.appendingPathComponent("voiceprint.bin"))
        let centroid = VoiceprintStore.computeCentroid(embeddings: [
            [1.0, 0.2, 0.0, 0.1],
            [0.9, 0.3, 0.1, 0.0],
            [1.1, 0.25, 0.05, 0.05]
        ])

        try store.save(embedding: centroid, sampleCount: 3)
        let loadedOpt = try store.load()
        let loaded = try #require(loadedOpt)

        #expect(loaded.version == 1)
        #expect(loaded.sampleCount == 3)
        #expect(loaded.dimension == 4)
        #expect(abs(SpeakerVerifier.cosineSimilarity(loaded.embedding, centroid) - 1.0) < 1e-5)
    }

    @Test("Candidate speech enters rolling memory while triggering zero LLM calls, enabling follow-up context")
    func candidateMemoryRetentionWithoutTrigger() {
        let memory = RollingConversationMemory(maxRecentTurns: 10)
        let detector = QuestionDetector()
        var llmTriggerCount = 0
        var lastPromptMessages: [ChatMessage] = []

        func process(source: AudioStreamSource, similarity: Float, text: String) {
            let decision = SpeakerRouter.route(source: source, similarityScore: similarity, threshold: 0.40)
            if decision.shouldAppendToMemory {
                memory.append(role: decision.role, text: text)
            }
            if decision.shouldTriggerLLM, detector.evaluate(text: text).shouldTrigger {
                llmTriggerCount += 1
                lastPromptMessages = PromptBuilder.buildAnswerMessages(question: text, memory: memory)
            }
        }

        // Candidate speaks on mic & also echoes back on system audio
        process(source: .microphone, similarity: 0.81, text: "I used Kafka with the transactional outbox pattern in Spring Boot to avoid dual writes.")
        process(source: .systemAudio, similarity: 0.56, text: "We also added idempotency keys in PostgreSQL for consumer retries.")

        #expect(llmTriggerCount == 0)
        #expect(memory.recentTurns.count == 2)
        #expect(memory.recentTurns.allSatisfy { $0.role == .candidate })

        // Now Interviewer asks a follow-up
        process(source: .systemAudio, similarity: 0.12, text: "What trade-offs did you face with that outbox polling approach?")

        #expect(llmTriggerCount == 1)
        let combinedUserPrompt = lastPromptMessages.last?.content ?? ""
        #expect(combinedUserPrompt.contains("[Candidate] I used Kafka with the transactional outbox pattern"))
        #expect(combinedUserPrompt.contains("[Candidate] We also added idempotency keys in PostgreSQL"))
        #expect(combinedUserPrompt.contains("What trade-offs did you face with that outbox polling approach?"))
    }
}
