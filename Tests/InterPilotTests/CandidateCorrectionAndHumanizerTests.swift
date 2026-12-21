import Foundation
@testable import InterPilotCore
import Testing

@Suite("Audio Ducking Default, Candidate Question Correction & Academic Humanizer")
struct CandidateCorrectionAndHumanizerTests {
    @MainActor
    @Test("Hardware VoiceProcessingIO defaults to OFF so macOS never ducks YouTube/system audio")
    func voiceProcessingDisabledByDefault() {
        let suiteName = "com.local.interPilot.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.enableHardwareVoiceProcessing == false)
    }

    @Test("Explicit clarification wrapper extracts clean question and replaces active top card")
    func explicitClarificationReplacesTopCard() {
        let intent = CandidateQuestionCorrectionDetector.evaluate(
            candidateText: "Just to clarify, you're asking how Kafka partition rebalancing works, right?",
            topCardQuestion: "How does coffee partial balancing work?",
            topCardAgeSeconds: 8.0,
            hasCandidateAnsweredSinceTopCard: false
        )

        #expect(intent == .correctedQuestion(
            cleanQuestion: "How Kafka partition rebalancing works?",
            replaceTopCard: true,
            reason: "Explicit clarification prefix"
        ))
    }

    @Test("Direct repeated question replaces misheard unanswered top card")
    func directRepeatReplacesTopCard() {
        let intent = CandidateQuestionCorrectionDetector.evaluate(
            candidateText: "What is the difference between HashMap and ConcurrentHashMap in Java 21?",
            topCardQuestion: "What is the difference between hash and concurrent map?",
            topCardAgeSeconds: 12.0,
            hasCandidateAnsweredSinceTopCard: false
        )

        if case .correctedQuestion(let clean, let replaceTop, _) = intent {
            #expect(replaceTop == true)
            #expect(clean.contains("ConcurrentHashMap"))
            #expect(clean.hasSuffix("?"))
        } else {
            Issue.record("Expected correctedQuestion, got \(intent)")
        }
    }

    @Test("Missed question repeated without recent card creates a new answer card")
    func missedQuestionCreatesNewCard() {
        let intent = CandidateQuestionCorrectionDetector.evaluate(
            candidateText: "So you're asking how Spring Boot handles transactional propagation",
            topCardQuestion: nil,
            topCardAgeSeconds: nil,
            hasCandidateAnsweredSinceTopCard: false
        )

        if case .correctedQuestion(let clean, let replaceTop, _) = intent {
            #expect(replaceTop == false)
            #expect(clean == "How Spring Boot handles transactional propagation?")
        } else {
            Issue.record("Expected correctedQuestion with replaceTopCard=false, got \(intent)")
        }
    }

    @Test("Normal declarative candidate answers never trigger question correction")
    func normalDeclarativeAnswerIgnored() {
        let answer1 = CandidateQuestionCorrectionDetector.evaluate(
            candidateText: "In my previous role we used Kafka with twelve partitions and transactional outbox because it prevented dual writes.",
            topCardQuestion: "How did you prevent dual writes?",
            topCardAgeSeconds: 6.0,
            hasCandidateAnsweredSinceTopCard: false
        )
        #expect(answer1 == .normalCandidateAnswer)

        let answer2 = CandidateQuestionCorrectionDetector.evaluate(
            candidateText: "I would use Redis sorted sets for sliding window rate limiting.",
            topCardQuestion: "How would you design a rate limiter?",
            topCardAgeSeconds: 10.0,
            hasCandidateAnsweredSinceTopCard: false
        )
        #expect(answer2 == .normalCandidateAnswer)
    }

    @Test("RollingConversationMemory replaces the latest interviewer turn in-place")
    func memoryCorrectsLatestInterviewerTurn() {
        let memory = RollingConversationMemory(maxRecentTurns: 10)
        memory.append(role: .candidate, text: "I built Java microservices on AWS EKS.")
        memory.append(role: .interviewer, text: "How does coffee partition balancing work?")
        memory.correctLatestInterviewerTurn(with: "How does Kafka partition rebalancing work?")

        let turns = memory.recentTurns
        #expect(turns.count == 2)
        #expect(turns.last?.role == .interviewer)
        #expect(turns.last?.text == "How does Kafka partition rebalancing work?")
    }

    @Test("AnswerHumanizer removes AI-tell words, em-dashes, and openers while preserving code verbatim")
    func humanizerCleansProseAndPreservesCode() {
        let raw = """
**Direct Answer:** In recent years, `ConcurrentHashMap` serves as a lock-striped map — it leverages bucket-level locking in order to avoid full-table contention.

**Key Points:**
- It is worth noting that `HashMap` utilizes no synchronization -- it is not thread-safe.
- Moreover, it seamlessly improves read throughput.
- Furthermore, it delves into fine-grained CAS updates.

```sql
SELECT a -- keep SQL comment verbatim
FROM orders WHERE id = 1;
```
Inline code `a--b` and `leverage()` must stay untouched.
"""

        let cleaned = AnswerHumanizer.humanize(raw, isFinal: true)

        #expect(!cleaned.contains("—"))
        let proseOnly = cleaned.components(separatedBy: "```sql").first ?? ""
        #expect(!proseOnly.contains(" -- "))
        #expect(!cleaned.lowercased().contains("in recent years"))
        #expect(!cleaned.lowercased().contains("it is worth noting that"))
        #expect(!cleaned.lowercased().contains("moreover,"))
        #expect(!cleaned.lowercased().contains("furthermore,"))
        #expect(!cleaned.lowercased().contains("serves as"))
        #expect(!cleaned.lowercased().contains("in order to"))
        #expect(!cleaned.lowercased().contains("seamlessly"))
        #expect(!cleaned.lowercased().contains("delves into"))
        #expect(cleaned.contains("uses bucket-level locking to avoid"))
        #expect(cleaned.contains("uses no synchronization"))

        // Code blocks and inline code MUST remain 100% verbatim
        #expect(cleaned.contains("SELECT a -- keep SQL comment verbatim"))
        #expect(cleaned.contains("`a--b`"))
        #expect(cleaned.contains("`leverage()`"))
    }
}
