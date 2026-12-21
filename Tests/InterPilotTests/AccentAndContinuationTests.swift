import Foundation
@testable import InterPilotCore
import Testing

@Suite("Multi-Accent Transcript Normalization & Interviewer Add-On Reload")
struct AccentAndContinuationTests {
    @Test("AccentTranscriptNormalizer repairs Indian, UK, EU, and US technical homophones without corrupting normal speech")
    func normalizesAccentedHomophonesSafely() {
        #expect(AccentTranscriptNormalizer.normalize("How do you ensure item potency in spring boat?")
                == "How do you ensure idempotency in Spring Boot?")
        #expect(AccentTranscriptNormalizer.normalize("Explain virtual threats and post grace indexing")
                == "Explain virtual threads and PostgreSQL indexing")
        #expect(AccentTranscriptNormalizer.normalize("Compare my sequel and no sequel in cuber netties")
                == "Compare MySQL and NoSQL in Kubernetes")
        #expect(AccentTranscriptNormalizer.normalize("Write a sequel query using transaction box pattern")
                == "Write a SQL query using transactional outbox pattern")
        #expect(AccentTranscriptNormalizer.normalize("Explain coffee partition rebalancing in microservices")
                == "Explain Kafka partition rebalancing in microservices")
        #expect(AccentTranscriptNormalizer.normalize("How do you handle reddish cash invalidation with TTL?")
                == "How do you handle Redis cache invalidation with TTL?")
        #expect(AccentTranscriptNormalizer.normalize("In React hooks, how does use effect differ from use memo?")
                == "In React hooks, how does useEffect differ from useMemo?")

        // Non-technical "coffee" and "cash" must stay untouched
        #expect(AccentTranscriptNormalizer.normalize("Let's grab a coffee and pay cash")
                == "Let's grab a coffee and pay cash")
    }

    @Test("AccentTranscriptNormalizer expands regional idioms and Indian scale units")
    func normalizesRegionalIdiomsAndScales() {
        #expect(AccentTranscriptNormalizer.normalize("Suppose if we get 50 lakh requests per day")
                == "suppose we get 50 lakh (5,000,000) requests per day")
        #expect(AccentTranscriptNormalizer.normalize("We serve 2 crore active users")
                == "We serve 2 crore (20,000,000) active users")
        #expect(AccentTranscriptNormalizer.normalize("How does it work under the bonnet?")
                == "How does it work under the hood?")
        #expect(AccentTranscriptNormalizer.normalize("Can you precise the isolation level?")
                == "Can you specify the isolation level?")
        #expect(AccentTranscriptNormalizer.normalize("Let's double-click on retry backoff")
                == "Let's dive deeper into retry backoff")
        #expect(AccentTranscriptNormalizer.normalize("Double-click on the button to open")
                == "Double-click on the button to open")
    }

    @Test("QuestionDetector triggers on Indian, European, British, and American interview phrasings")
    func detectsRegionalQuestionStyles() {
        let detector = QuestionDetector()
        #expect(detector.evaluate(text: "Kindly brief how Spring Boot actuator works").shouldTrigger == true)
        #expect(detector.evaluate(text: "Can you specify how Kafka consumer groups rebalance").shouldTrigger == true)
        #expect(detector.evaluate(text: "Give us a rundown of virtual threads").shouldTrigger == true)
        #expect(detector.evaluate(text: "Let's double click on Redis cache stampede").shouldTrigger == true)
    }

    @Test("InterviewerContinuationMerger appends added facts/constraints and chains multiple reloads")
    func mergesAddedFactsAndChains() {
        let memory = RollingConversationMemory(maxRecentTurns: 10)
        memory.append(role: .interviewer, text: "How would you design a rate limiter?")

        let first = InterviewerContinuationMerger.evaluate(
            newUtterance: "Assume 50,000 requests per second across multi-region AWS and Redis failover",
            existingParts: ["How would you design a rate limiter?"],
            timeSinceLastInterviewerPart: 4.5,
            hasCandidateAnsweredSinceTopCard: false
        )

        guard case .mergeIntoActiveCard(let combined1, let parts1, let count1) = first else {
            Issue.record("Expected mergeIntoActiveCard, got \(first)")
            return
        }
        #expect(count1 == 1)
        #expect(parts1.count == 2)
        #expect(combined1.contains("How would you design a rate limiter?"))
        #expect(combined1.contains("Assume 50,000 requests per second"))

        memory.correctLatestInterviewerTurn(with: combined1)
        #expect(memory.recentTurns.count == 1)
        #expect(memory.recentTurns.last?.text == combined1)

        // Second added constraint
        let second = InterviewerContinuationMerger.evaluate(
            newUtterance: "Also keep p99 latency under 10 milliseconds",
            existingParts: parts1,
            timeSinceLastInterviewerPart: 6.0,
            hasCandidateAnsweredSinceTopCard: false
        )
        guard case .mergeIntoActiveCard(let combined2, let parts2, let count2) = second else {
            Issue.record("Expected chained mergeIntoActiveCard, got \(second)")
            return
        }
        #expect(count2 == 2)
        #expect(parts2.count == 3)
        #expect(combined2.contains("10 milliseconds"))
    }

    @Test("InterviewerContinuationMerger refuses merge after candidate answers, timeout, topic switch, duplicate, or backchannel")
    func refusesInvalidMerges() {
        let parts = ["How would you design a rate limiter?"]

        // Candidate already started answering
        #expect(InterviewerContinuationMerger.evaluate(
            newUtterance: "Assume 10,000 requests per second",
            existingParts: parts,
            timeSinceLastInterviewerPart: 3.0,
            hasCandidateAnsweredSinceTopCard: true
        ) == .handleAsStandaloneUtterance)

        // Exceeded 25s continuation window
        #expect(InterviewerContinuationMerger.evaluate(
            newUtterance: "Assume 10,000 requests per second",
            existingParts: parts,
            timeSinceLastInterviewerPart: 30.0,
            hasCandidateAnsweredSinceTopCard: false
        ) == .handleAsStandaloneUtterance)

        // Explicit topic switch
        #expect(InterviewerContinuationMerger.evaluate(
            newUtterance: "Next question: explain React reconciliation",
            existingParts: parts,
            timeSinceLastInterviewerPart: 5.0,
            hasCandidateAnsweredSinceTopCard: false
        ) == .handleAsStandaloneUtterance)

        // >85% duplicate stutter
        #expect(InterviewerContinuationMerger.evaluate(
            newUtterance: "How would you design a rate limiter",
            existingParts: parts,
            timeSinceLastInterviewerPart: 2.0,
            hasCandidateAnsweredSinceTopCard: false
        ) == .handleAsStandaloneUtterance)

        // Pure backchannel
        #expect(InterviewerContinuationMerger.evaluate(
            newUtterance: "Okay",
            existingParts: parts,
            timeSinceLastInterviewerPart: 2.0,
            hasCandidateAnsweredSinceTopCard: false
        ) == .handleAsStandaloneUtterance)
    }

    @Test("WhisperTranscriber audio preprocessing removes DC offset, boosts quiet speech, and pads 80ms boundaries")
    func audioPreprocessBoostsAndPads() {
        var quiet = [Float](repeating: 0, count: 16_000)
        for i in 0..<quiet.count {
            quiet[i] = 0.05 + 0.05 * sin(2 * .pi * 440 * Float(i) / 16_000)
        }
        let processed = WhisperTranscriber.preprocessAudio(quiet, padBoundaries: true)
        #expect(processed.count == quiet.count + 2_560)
        let peak = processed.map { abs($0) }.max() ?? 0
        #expect(peak > 0.25 && peak <= 1.0)
        #expect(processed.prefix(1_280).allSatisfy { $0 == 0 })
        #expect(processed.suffix(1_280).allSatisfy { $0 == 0 })
    }
}
