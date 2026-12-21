import Foundation
@testable import InterPilotCore
import Testing

@Suite("Rolling Conversation Memory & Compaction")
struct RollingMemoryTests {
    @Test("Retains only the last 10 turns and folds evicted turns into compact summary")
    func slidingWindowAndSummaryCompaction() {
        let memory = RollingConversationMemory(maxRecentTurns: 10, maxTotalPromptTokens: 1850, maxSummaryTokens: 300)
        let sysTokens = PromptBuilder.systemPromptTokenEstimate

        for i in 1...14 {
            memory.append(
                role: .interviewer,
                text: "Question \(i): How do you scale Kafka microservices partition strategy with Spring Boot?",
                systemPromptTokens: sysTokens
            )
            memory.append(
                role: .candidate,
                text: "Answer \(i): I shard by tenant key, enable idempotent producers, and monitor consumer lag on AWS CloudWatch.",
                systemPromptTokens: sysTokens
            )
        }

        let snapshot = memory.snapshot()
        #expect(snapshot.turns.count == 10)
        #expect(!snapshot.summary.isEmpty)
        #expect(snapshot.summary.contains("kafka") || snapshot.summary.contains("microservices") || snapshot.summary.contains("spring"))
        #expect(memory.totalPromptTokens(systemPromptTokens: sysTokens) < 2000)

        // Most recent turn must remain intact
        #expect(snapshot.turns.last?.text.contains("Answer 14") == true)
    }

    @Test("Strict token budget keeps prompt strictly under 2,000 tokens even for verbose answers")
    func tokenBudgetCapEnforced() {
        let memory = RollingConversationMemory(maxRecentTurns: 10, maxTotalPromptTokens: 1850, maxSummaryTokens: 300)
        let sysTokens = PromptBuilder.systemPromptTokenEstimate
        let verboseBlock = String(repeating: "PostgreSQL MVCC vacuum index selectivity B-tree write-ahead log replication latency. ", count: 18)

        for i in 1...12 {
            memory.append(role: i.isMultiple(of: 2) ? .candidate : .interviewer, text: verboseBlock, systemPromptTokens: sysTokens)
        }

        let total = memory.totalPromptTokens(systemPromptTokens: sysTokens)
        #expect(total < 2000)
        #expect(!memory.earlierTopicsSummary.isEmpty)
    }

    @Test("Clear resets both recent turns and earlier topics summary")
    func clearResetsState() {
        let memory = RollingConversationMemory(maxRecentTurns: 4)
        for i in 1...8 {
            memory.append(role: .interviewer, text: "Topic \(i) about React reconciliation and hooks.")
        }
        #expect(!memory.recentTurns.isEmpty)
        #expect(!memory.earlierTopicsSummary.isEmpty)

        memory.clear()
        #expect(memory.recentTurns.isEmpty)
        #expect(memory.earlierTopicsSummary.isEmpty)
    }
}
