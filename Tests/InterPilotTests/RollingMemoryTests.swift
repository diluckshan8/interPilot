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

    @Test("SessionCacheCleaner keeps URLCache at zero disk/memory and preserves voiceprint/settings")
    func cacheCleanerPurgesTransientWithoutTouchingVoiceprint() throws {
        SessionCacheCleaner.configureZeroDiskCaching()
        #expect(URLCache.shared.memoryCapacity == 0)
        #expect(URLCache.shared.diskCapacity == 0)

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ip_vp_keep_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let vpURL = tempRoot.appendingPathComponent("voiceprint.bin")
        let store = VoiceprintStore(fileURL: vpURL)
        try store.save(embedding: [0.5, 0.5, 0.5, 0.5], sampleCount: 3)

        // Create a temporary app-prefixed cache file and verify purge removes it
        let tempStale = FileManager.default.temporaryDirectory.appendingPathComponent("interPilot-stale-test-\(UUID().uuidString).tmp")
        try Data("stale".utf8).write(to: tempStale)

        SessionCacheCleaner.purgeTransientSessionData(isAppQuitting: false)
        SessionCacheCleaner.purgeTransientSessionData(isAppQuitting: true)

        #expect(!FileManager.default.fileExists(atPath: tempStale.path))
        #expect(FileManager.default.fileExists(atPath: vpURL.path))
        #expect(URLCache.shared.currentMemoryUsage == 0)
    }

    @MainActor
    @Test("Coordinator clearMemory wipes all session state while preserving voiceprint and settings")
    func coordinatorClearMemoryWipesSessionOnly() throws {
        let suiteName = "com.local.interPilot.clearTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.speakerSimilarityThreshold = 0.52

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ip_coord_clear_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = VoiceprintStore(fileURL: tempDir.appendingPathComponent("voiceprint.bin"))
        try store.save(embedding: [0.6, 0.8, 0.0, 0.0], sampleCount: 3)

        let coordinator = InterviewSessionCoordinator(settings: settings, voiceprintStore: store)
        coordinator.memory.append(role: .interviewer, text: "Explain Kafka rebalancing.")
        coordinator.memory.append(role: .candidate, text: "Consumers coordinate via the group coordinator.")
        coordinator.answers.append(AnswerCardModel(question: "Explain Kafka rebalancing.", answerMarkdown: "Direct answer.", isStreaming: false))
        coordinator.transcriptEntries.append(TranscriptEntry(role: .interviewer, text: "Explain Kafka rebalancing.", triggeredAnswer: true))
        coordinator.latestSimilarityScore = 0.65
        coordinator.latestMatchedRole = .candidate
        coordinator.lastTTFTMs = 82
        coordinator.statusBanner = "Some warning"

        coordinator.clearMemory()

        #expect(coordinator.answers.isEmpty)
        #expect(coordinator.transcriptEntries.isEmpty)
        #expect(coordinator.memory.recentTurns.isEmpty)
        #expect(coordinator.memory.earlierTopicsSummary.isEmpty)
        #expect(coordinator.latestSimilarityScore == nil)
        #expect(coordinator.latestMatchedRole == nil)
        #expect(coordinator.lastTTFTMs == nil)
        #expect(coordinator.statusBanner == nil)
        #expect(coordinator.isEnrolled == true)
        #expect(coordinator.settings.speakerSimilarityThreshold == 0.52)
    }
}
