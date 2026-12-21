import Foundation
@testable import InterPilotCore
import Testing

@Suite("Question Detection & 85% Similarity Deduplication")
struct QuestionDeduplicationTests {
    @Test("Blocks near-duplicate re-decoded prompts (>85% similarity) within 10 seconds")
    func deduplicatesWithinTenSeconds() {
        let detector = QuestionDetector(dedupWindowSeconds: 10.0, similarityThreshold: 0.85)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let first = detector.evaluate(
            text: "How does Spring Boot handle transactional propagation across microservices?",
            now: t0
        )
        #expect(first.shouldTrigger == true)

        // Slight pause / stutter / Whisper punctuation tweak (>90% similarity)
        let duplicate = detector.evaluate(
            text: "How does Spring Boot handle transactional propagation across microservice?",
            now: t0.addingTimeInterval(4.0)
        )
        if case .duplicate(let similarity) = duplicate {
            #expect(similarity > 0.85)
        } else {
            Issue.record("Expected duplicate suppression, got \(duplicate)")
        }
    }

    @Test("Allows distinct follow-up question within 10 seconds")
    func allowsDistinctFollowUp() {
        let detector = QuestionDetector(dedupWindowSeconds: 10.0, similarityThreshold: 0.85)
        let t0 = Date(timeIntervalSince1970: 2_000)

        #expect(detector.evaluate(text: "What is the difference between HashMap and ConcurrentHashMap?", now: t0).shouldTrigger == true)
        #expect(detector.evaluate(text: "How do PostgreSQL B-tree indexes handle composite queries?", now: t0.addingTimeInterval(3.0)).shouldTrigger == true)
    }

    @Test("Allows identical question again after 10-second deduplication window expires")
    func expiresAfterTenSeconds() {
        let detector = QuestionDetector(dedupWindowSeconds: 10.0, similarityThreshold: 0.85)
        let t0 = Date(timeIntervalSince1970: 3_000)

        #expect(detector.evaluate(text: "Explain Kafka consumer group rebalancing.", now: t0).shouldTrigger == true)
        #expect(detector.evaluate(text: "Explain Kafka consumer group rebalancing.", now: t0.addingTimeInterval(11.0)).shouldTrigger == true)
    }

    @Test("Ignores backchannels and triggers technical prompts; forceTrigger overrides both")
    func intentHeuristicsAndForceOverride() {
        let detector = QuestionDetector()
        #expect(detector.evaluate(text: "Okay, got it.").shouldTrigger == false)
        #expect(detector.evaluate(text: "Thank you so much").shouldTrigger == false)
        #expect(detector.evaluate(text: "Sounds good").shouldTrigger == false)

        #expect(detector.evaluate(text: "Walk me through Kafka partition rebalancing").shouldTrigger == true)
        #expect(detector.evaluate(text: "How does Python GIL affect asyncio throughput?").shouldTrigger == true)
        #expect(detector.evaluate(text: "Design a rate limiter in Redis using AWS API Gateway").shouldTrigger == true)

        // Manual Cmd+Shift+Enter override bypasses backchannel & dedup checks
        let forced = detector.evaluate(text: "Okay, got it.", forceTrigger: true)
        #expect(forced.shouldTrigger == true)
    }
}
