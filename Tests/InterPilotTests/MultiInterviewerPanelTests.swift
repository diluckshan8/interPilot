import Foundation
@testable import InterPilotCore
import Testing

@Suite("Multi-Interviewer Panel Diarization & Turn Isolation")
struct MultiInterviewerPanelTests {
    private static func makeBasisVector(dim: Int = 16, primaryIndex: Int, jitter: Float = 0.0) -> [Float] {
        var v = [Float](repeating: jitter, count: dim)
        v[primaryIndex % dim] = 1.0
        return VoiceprintStore.l2Normalize(v)
    }

    @Test("InterviewerPanelTracker clusters 3 distinct voices, tracks returns, ignores short clips, and resets cleanly")
    func clustersDistinctPanelistsAndHandlesShortClips() {
        let tracker = InterviewerPanelTracker(clusterMatchThreshold: 0.56, minSamplesForNewCluster: 14_400)
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

        let voice1A = Self.makeBasisVector(primaryIndex: 0)
        let voice1B = Self.makeBasisVector(primaryIndex: 0, jitter: 0.05)
        let voice2A = Self.makeBasisVector(primaryIndex: 4)
        let voice3A = Self.makeBasisVector(primaryIndex: 8)
        let noisyShort = Self.makeBasisVector(primaryIndex: 12)

        // First panelist registers as Interviewer 1
        let id1 = tracker.identifyOrRegister(embedding: voice1A, segmentSampleCount: 24_000, now: baseTime)
        #expect(id1.index == 1)
        #expect(id1.totalPanelists == 1)
        #expect(id1.shortTag == "INT 1")

        // Second distinct panelist registers as Interviewer 2
        let id2 = tracker.identifyOrRegister(embedding: voice2A, segmentSampleCount: 24_000, now: baseTime.addingTimeInterval(3))
        #expect(id2.index == 2)
        #expect(id2.totalPanelists == 2)

        // Third distinct panelist registers as Interviewer 3
        let id3 = tracker.identifyOrRegister(embedding: voice3A, segmentSampleCount: 24_000, now: baseTime.addingTimeInterval(6))
        #expect(id3.index == 3)
        #expect(id3.totalPanelists == 3)

        // Short < 0.90s noisy clip must NOT mint a phantom Interviewer 4
        let shortId = tracker.identifyOrRegister(embedding: noisyShort, segmentSampleCount: 8_000, now: baseTime.addingTimeInterval(8))
        #expect(shortId.totalPanelists == 3)
        #expect(tracker.detectedInterviewerCount == 3)
        #expect(shortId.index == 3) // falls back to most recent panelist

        // Returning Interviewer 1 resolves back to index 1
        let id1Return = tracker.identifyOrRegister(embedding: voice1B, segmentSampleCount: 24_000, now: baseTime.addingTimeInterval(12))
        #expect(id1Return.index == 1)
        #expect(id1Return.totalPanelists == 3)

        // Pruning expired clusters (>20m idle) resets cleanly
        let removed = tracker.pruneExpired(olderThan: 20 * 60, now: baseTime.addingTimeInterval(25 * 60))
        #expect(removed == 3)
        #expect(tracker.detectedInterviewerCount == 0)

        // After reset/prune, numbering restarts from 1
        let fresh = tracker.identifyOrRegister(embedding: voice2A, segmentSampleCount: 24_000, now: baseTime.addingTimeInterval(26 * 60))
        #expect(fresh.index == 1)
        tracker.reset()
        #expect(tracker.detectedInterviewerCount == 0)
    }

    @Test("Coordinator flushes buffered utterance on speaker change so two panelists produce separate cards")
    @MainActor
    func coordinatorSeparatesBackToBackPanelists() async throws {
        let suiteName = "com.local.interPilot.panelTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .localOllama
        settings.ollamaEndpoint = "invalid://test"

        let coordinator = InterviewSessionCoordinator(settings: settings)

        // Interviewer 1 asks a question (held briefly in pending buffer)
        coordinator.ingestLiveSpeechTranscript(
            role: .interviewer,
            text: "How does HashMap handle hash collisions in Java 8?",
            similarityScore: 0.12,
            interviewerIndex: 1,
            settleCompleteDelaySeconds: 1.5
        )
        try await Task.sleep(nanoseconds: 100_000_000)

        // Interviewer 2 jumps in 100 ms later with a completely different question
        coordinator.ingestLiveSpeechTranscript(
            role: .interviewer,
            text: "What indexes would you add on PostgreSQL orders table?",
            similarityScore: 0.08,
            interviewerIndex: 2,
            settleCompleteDelaySeconds: 0.08
        )
        try await Task.sleep(nanoseconds: 250_000_000)

        #expect(coordinator.detectedInterviewerCount == 2)
        #expect(coordinator.answers.count == 2)

        // Reverse-chronological: Interviewer 2 newest at index 0, Interviewer 1 at index 1
        let topCard = coordinator.answers[0]
        let prevCard = coordinator.answers[1]
        #expect(topCard.interviewerIndex == 2)
        #expect(topCard.question.contains("PostgreSQL"))
        #expect(!topCard.question.contains("HashMap"))
        #expect(prevCard.interviewerIndex == 1)
        #expect(prevCard.question.contains("HashMap"))
        #expect(!prevCard.question.contains("PostgreSQL"))

        // Verify speaker tags in TranscriptEntry
        let intEntries = coordinator.transcriptEntries.filter { $0.role == .interviewer }
        #expect(intEntries.contains { $0.speakerTag(totalPanelists: 2) == "[INT 1]" })
        #expect(intEntries.contains { $0.speakerTag(totalPanelists: 2) == "[INT 2]" })
        #expect(intEntries.first?.speakerTag(totalPanelists: 1) == "[INT]")

        coordinator.clearMemory()
        #expect(coordinator.detectedInterviewerCount == 0)
    }

    @Test("InterviewerContinuationMerger isolates separate panelist questions while allowing scale constraints")
    func crossSpeakerContinuationGuard() {
        // Different panelist asking a new "And ..." question must NOT overwrite Interviewer 1's card
        let separateQuestion = InterviewerContinuationMerger.evaluate(
            newUtterance: "And how do virtual threads interact with synchronized blocks?",
            existingParts: ["How does ConcurrentHashMap achieve thread safety?"],
            timeSinceLastInterviewerPart: 3.0,
            hasCandidateAnsweredSinceTopCard: false,
            isSameInterviewer: false
        )
        #expect(separateQuestion == .handleAsStandaloneUtterance)

        // Different panelist injecting a pure scale constraint merges into the active design question
        let constraintAdd = InterviewerContinuationMerger.evaluate(
            newUtterance: "Assume 50,000 requests per second across two AWS regions",
            existingParts: ["How would you design a distributed rate limiter?"],
            timeSinceLastInterviewerPart: 4.0,
            hasCandidateAnsweredSinceTopCard: false,
            isSameInterviewer: false
        )
        if case .mergeIntoActiveCard(let combined, let parts, let addedCount) = constraintAdd {
            #expect(parts.count == 2)
            #expect(addedCount == 1)
            #expect(combined.contains("50,000 requests per second"))
        } else {
            Issue.record("Expected cross-speaker pure scale constraint to merge into active card")
        }
    }

    @Test("QuestionDetector ignores panel handoffs and call logistics unless technical keywords appear")
    func ignoresPanelHandoffsAndLogistics() {
        let detector = QuestionDetector()

        let ignoredSamples = [
            "Sarah, do you want to go next?",
            "I'm good on my end, any questions from your side?",
            "You're on mute, Rahul.",
            "Can you see my screen?",
            "Over to you, Alex."
        ]
        for sample in ignoredSamples {
            let res = detector.evaluate(text: sample)
            #expect(!res.shouldTrigger, "Expected handoff/logistics sample to be ignored: \(sample)")
        }

        // Technical question after a handoff cue must still trigger
        let technicalHandoff = detector.evaluate(text: "Over to you: how does Kafka handle partition rebalancing?")
        #expect(technicalHandoff.shouldTrigger)
    }

    @Test("PromptBuilder labels panelists only in multi-interviewer mode and stays unchanged in 1-on-1 mode")
    func promptBuilderPanelFormatting() {
        // 1-on-1 mode stays byte-identical
        let singleMem = RollingConversationMemory(maxRecentTurns: 10)
        singleMem.append(role: .interviewer, text: "How does HashMap work in Java?", interviewerIndex: 1)
        singleMem.append(role: .candidate, text: "It uses buckets with linked lists and trees.")
        let singleMsgs = PromptBuilder.buildAnswerMessages(
            question: "What happens when two keys collide in that map?",
            memory: singleMem,
            interviewerIndex: 1,
            isMultiInterviewerPanel: false
        )
        let singleUser = singleMsgs.last?.content ?? ""
        #expect(singleUser.contains("[Interviewer] How does HashMap work in Java?"))
        #expect(singleUser.contains("Latest question to answer:\n[Interviewer] What happens when two keys collide in that map?"))
        #expect(!singleUser.contains("[Interviewer 1]"))

        // Multi-interviewer panel mode labels turns cleanly
        let panelMem = RollingConversationMemory(maxRecentTurns: 10)
        panelMem.append(role: .interviewer, text: "How does Kafka handle consumer rebalancing?", interviewerIndex: 1)
        panelMem.append(role: .candidate, text: "The group coordinator assigns partitions.")
        panelMem.append(role: .interviewer, text: "How do you avoid stop-the-world pauses during that rebalance?", interviewerIndex: 2)
        let panelMsgs = PromptBuilder.buildAnswerMessages(
            question: "How do you avoid stop-the-world pauses during that rebalance?",
            memory: panelMem,
            interviewerIndex: 2,
            isMultiInterviewerPanel: true
        )
        let panelUser = panelMsgs.last?.content ?? ""
        #expect(panelUser.contains("[Interviewer 1] How does Kafka handle consumer rebalancing?"))
        #expect(panelUser.contains("Latest question to answer:\n[Interviewer 2] How do you avoid stop-the-world pauses during that rebalance?"))
    }
}
