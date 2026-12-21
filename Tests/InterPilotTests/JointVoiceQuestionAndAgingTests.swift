import Foundation
@testable import InterPilotCore
import Testing

@Suite("Joint Voice + Interviewer Verification & 20-Min Background Pruning")
struct JointVoiceQuestionAndAgingTests {
    @Test("Same-accent YouTube interviewer technical questions are NOT misclassified as candidate")
    func jointCheckCatchesSameAccentInterviewer() {
        let q = "Can you explain how transactional propagation works in Spring Boot microservices?"

        // Same-gender / same-accent YouTube interviewer scoring 0.48 or 0.62 vs threshold 0.58
        let decision048 = SpeakerRouter.verifyWithTranscript(
            source: .systemAudio,
            similarityScore: 0.48,
            threshold: 0.58,
            transcript: q
        )
        #expect(decision048.role == .interviewer)
        #expect(decision048.shouldTriggerLLM == true)
        #expect(decision048.shouldAppendToMemory == true)

        let decision062 = SpeakerRouter.verifyWithTranscript(
            source: .systemAudio,
            similarityScore: 0.62,
            threshold: 0.58,
            transcript: q
        )
        #expect(decision062.role == .interviewer)
        #expect(decision062.shouldTriggerLLM == true)

        // Only a near-exact self-recording (>= 0.74) suppresses a strong interviewer question
        let selfRecording = SpeakerRouter.verifyWithTranscript(
            source: .systemAudio,
            similarityScore: 0.78,
            threshold: 0.58,
            transcript: q
        )
        #expect(selfRecording.role == .candidate)
        #expect(selfRecording.shouldTriggerLLM == false)
    }

    @Test("Third-party mock candidate answer narratives never trigger bogus LLM cards or pollute candidate memory")
    func mockCandidateNarrativeRejected() {
        let narrative = "Yeah so in my current project we have used Spring Boot with Kafka and PostgreSQL for 3 years to process orders asynchronously."
        let profile = InterviewerRoleVerifier.analyze(narrative)
        if case .candidateAnswerNarrative = profile {
            // expected
        } else {
            Issue.record("Expected candidateAnswerNarrative, got \(profile)")
        }

        let decision = SpeakerRouter.verifyWithTranscript(
            source: .systemAudio,
            similarityScore: 0.25,
            threshold: 0.58,
            transcript: narrative
        )
        #expect(decision.shouldTriggerLLM == false)
        #expect(decision.shouldAppendToMemory == false)

        // QuestionDetector also rejects narrative even if routed directly
        #expect(QuestionDetector().evaluate(text: narrative).shouldTrigger == false)
    }

    @Test("Default voiceprint similarity threshold is recalibrated to 0.58")
    @MainActor
    func recalibratedDefaultThreshold() {
        let suiteName = "com.local.interPilot.threshTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(abs(settings.speakerSimilarityThreshold - 0.58) < 1e-5)
    }

    @Test("RollingConversationMemory prunes turns and summaries older than 20 minutes while keeping recent context")
    func rollingMemoryPrunesOlderThan20Minutes() {
        let base = Date(timeIntervalSince1970: 100_000)
        let memory = RollingConversationMemory(maxRecentTurns: 4, maxTotalPromptTokens: 1850, maxSummaryTokens: 300, maxTurnAgeSeconds: 20 * 60)

        // Old turns (25+ minutes ago) - enough to spill into summaryEntries
        for i in 1...6 {
            memory.append(
                role: i.isMultiple(of: 2) ? .candidate : .interviewer,
                text: "Old topic \(i) about legacy SOAP XML marshalling and servlets.",
                timestamp: base.addingTimeInterval(TimeInterval(i * 10))
            )
        }
        #expect(memory.recentTurns.count == 4)
        #expect(!memory.earlierTopicsSummary.isEmpty)

        // Advance clock > 20 minutes and explicitly prune old turns + summaries
        let now = base.addingTimeInterval(25 * 60)
        let removed = memory.pruneExpired(olderThan: 20 * 60, now: now)
        #expect(removed == 6)
        #expect(memory.recentTurns.isEmpty)
        #expect(memory.earlierTopicsSummary.isEmpty)

        // Recent turns stay intact under 20-minute window
        memory.append(role: .interviewer, text: "How does Kafka rebalance partitions?", timestamp: now.addingTimeInterval(-120))
        memory.append(role: .candidate, text: "Consumers coordinate via the group coordinator.", timestamp: now.addingTimeInterval(-60))
        #expect(memory.pruneExpired(olderThan: 20 * 60, now: now) == 0)
        #expect(memory.recentTurns.count == 2)
        #expect(memory.recentTurns.allSatisfy { $0.text.contains("Kafka") || $0.text.contains("coordinator") })
    }

    @MainActor
    @Test("Coordinator pruneStaleSessionChats drops >20-minute chats and keeps recent cards and voiceprint intact")
    func coordinatorPrunesStaleChatsOver20Minutes() throws {
        let suiteName = "com.local.interPilot.pruneTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ip_prune_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vpURL = tempDir.appendingPathComponent("voiceprint.bin")
        let store = VoiceprintStore(fileURL: vpURL)
        try store.save(embedding: [0.6, 0.8, 0.0, 0.0], sampleCount: 3)

        let coordinator = InterviewSessionCoordinator(settings: settings, voiceprintStore: store)
        let now = Date()
        let oldTime = now.addingTimeInterval(-22 * 60)
        let recentTime = now.addingTimeInterval(-3 * 60)

        coordinator.memory.append(role: .interviewer, text: "Old question", timestamp: oldTime)
        coordinator.memory.append(role: .interviewer, text: "Recent question", timestamp: recentTime)

        coordinator.transcriptEntries = [
            TranscriptEntry(role: .interviewer, text: "Old transcript", triggeredAnswer: true, timestamp: oldTime),
            TranscriptEntry(role: .interviewer, text: "Recent transcript", triggeredAnswer: true, timestamp: recentTime)
        ]
        coordinator.answers = [
            AnswerCardModel(question: "Recent question", answerMarkdown: "Recent answer", timestamp: recentTime, isStreaming: false),
            AnswerCardModel(question: "Old question", answerMarkdown: "Old answer", timestamp: oldTime, isStreaming: false)
        ]

        let removed = coordinator.pruneStaleSessionChats(maxAgeSeconds: 20 * 60, now: now)
        #expect(removed == 3)
        #expect(coordinator.memory.recentTurns.count == 1)
        #expect(coordinator.memory.recentTurns.first?.text == "Recent question")
        #expect(coordinator.transcriptEntries.count == 1)
        #expect(coordinator.transcriptEntries.first?.text == "Recent transcript")
        #expect(coordinator.answers.count == 1)
        #expect(coordinator.answers.first?.question == "Recent question")
        #expect(FileManager.default.fileExists(atPath: vpURL.path))
    }
}
