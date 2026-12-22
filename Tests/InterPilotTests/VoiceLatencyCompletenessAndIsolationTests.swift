import Foundation
@testable import InterPilotCore
import Testing

@Suite("Voice Latency, Question Completeness & Strict Topic Isolation")
struct VoiceLatencyCompletenessAndIsolationTests {
    @Test("UtteranceCompletenessEvaluator holds dangling connectors, premise setups, and short lead-in fragments")
    func evaluatesIncompleteVsCompleteUtterances() {
        if case .incomplete = UtteranceCompletenessEvaluator.evaluate("Can you explain the difference between") {
            // expected
        } else {
            Issue.record("Expected dangling 'between' to be incomplete")
        }

        if case .incomplete = UtteranceCompletenessEvaluator.evaluate("Suppose we have a Spring Boot payment service handling 10k RPS") {
            // expected
        } else {
            Issue.record("Expected premise setup without question clause to be incomplete")
        }

        if case .incomplete = UtteranceCompletenessEvaluator.evaluate("Tell me about") {
            // expected
        } else {
            Issue.record("Expected short lead-in fragment to be incomplete")
        }

        #expect(UtteranceCompletenessEvaluator.evaluate("What is the difference between HashMap and ConcurrentHashMap?") == .complete)
        #expect(UtteranceCompletenessEvaluator.evaluate("Explain optimistic locking vs pessimistic locking in JPA.") == .complete)
        #expect(UtteranceCompletenessEvaluator.evaluate("Suppose we have 10k RPS, how would you design a rate limiter?") == .complete)
    }

    @Test("Coordinator holds incomplete interviewer question and merges second half into one answer card")
    @MainActor
    func coordinatorWaitsForCompleteQuestionBeforeAnswering() async throws {
        let suiteName = "com.local.interPilot.holdTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        // Use invalid loopback URL to avoid launching llama-server during unit test while still verifying card creation count
        settings.llmBackendMode = .localOllama
        settings.ollamaEndpoint = "invalid://test"

        let coordinator = InterviewSessionCoordinator(settings: settings)

        // First half is syntactically incomplete -> must hold without creating an answer card
        coordinator.ingestLiveSpeechTranscript(
            role: .interviewer,
            text: "Can you explain the difference between",
            similarityScore: 0.12,
            settleCompleteDelaySeconds: 0.08
        )
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(coordinator.answers.isEmpty)
        #expect(coordinator.partialTranscript?.text.contains("difference between") == true)

        // Second half completes the question -> must merge and produce exactly ONE card
        coordinator.ingestLiveSpeechTranscript(
            role: .interviewer,
            text: "optimistic and pessimistic locking in JPA?",
            similarityScore: 0.11,
            settleCompleteDelaySeconds: 0.08
        )
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(coordinator.answers.count == 1)
        let cardQuestion = coordinator.answers.first?.question ?? ""
        #expect(cardQuestion.contains("difference between"))
        #expect(cardQuestion.contains("optimistic and pessimistic locking"))

        coordinator.clearMemory()
    }

    @Test("InterviewerContinuationMerger refuses to merge unrelated standalone technical questions")
    func refusesUnrelatedStandaloneQuestionMerge() {
        let decision = InterviewerContinuationMerger.evaluate(
            newUtterance: "What are the ACID properties in PostgreSQL?",
            existingParts: ["How does HashMap work internally in Java?"],
            timeSinceLastInterviewerPart: 5.0,
            hasCandidateAnsweredSinceTopCard: false
        )
        #expect(decision == .handleAsStandaloneUtterance)

        // Also refuses when only broad umbrella words like "Java" or "Spring Boot" match
        let umbrellaDecision = InterviewerContinuationMerger.evaluate(
            newUtterance: "Explain garbage collection tuning in Java",
            existingParts: ["How does HashMap work internally in Java?"],
            timeSinceLastInterviewerPart: 6.0,
            hasCandidateAnsweredSinceTopCard: false
        )
        #expect(umbrellaDecision == .handleAsStandaloneUtterance)
    }

    @Test("PromptBuilder isolates unrelated topics while keeping relevant follow-up context")
    func isolatesUnrelatedTopicsInPrompt() {
        let memory = RollingConversationMemory(maxRecentTurns: 10)
        memory.append(role: .interviewer, text: "How does HashMap work internally in Java?")
        memory.append(role: .candidate, text: "HashMap uses an array of buckets with linked lists and red-black trees in Java 8.")
        memory.append(role: .interviewer, text: "Explain Kafka partition rebalancing in microservices.")
        memory.append(role: .candidate, text: "Consumers coordinate offsets through the group coordinator.")

        // Completely unrelated standalone new question -> zero prior turns/summary injected
        let acidMessages = PromptBuilder.buildAnswerMessages(
            question: "What are the ACID properties in PostgreSQL?",
            memory: memory
        )
        let acidUser = acidMessages.last?.content ?? ""
        #expect(acidUser == "[Interviewer] What are the ACID properties in PostgreSQL?")
        #expect(!acidUser.contains("HashMap"))
        #expect(!acidUser.contains("Kafka"))

        // Explicit back-reference follow-up -> keeps immediate preceding context
        let followUpMessages = PromptBuilder.buildAnswerMessages(
            question: "What trade-offs did you face with that rebalancing strategy?",
            memory: memory
        )
        let followUpUser = followUpMessages.last?.content ?? ""
        #expect(followUpUser.contains("Kafka"))
        #expect(followUpUser.contains("group coordinator"))
        #expect(!followUpUser.contains("HashMap"))

        // Same specific subject without back-reference -> includes only matching Kafka turns, not HashMap
        let sameTopicMessages = PromptBuilder.buildAnswerMessages(
            question: "How does Kafka handle consumer lag alerts?",
            memory: memory
        )
        let sameTopicUser = sameTopicMessages.last?.content ?? ""
        #expect(sameTopicUser.contains("Kafka"))
        #expect(!sameTopicUser.contains("HashMap"))
    }

    @Test("AppSettings defaults vadSilenceDurationMs to 780 ms")
    @MainActor
    func defaultVADSilenceIs780Ms() {
        let suiteName = "com.local.interPilot.vadTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.vadSilenceDurationMs == 780)
    }
}
