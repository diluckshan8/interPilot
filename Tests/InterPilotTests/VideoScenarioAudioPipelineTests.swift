import AVFoundation
import Foundation
@testable import InterPilotCore
import Testing

@Suite("Video Scenario Audio Pipeline, First-Person Voice & Gap Connection", .serialized)
struct VideoScenarioAudioPipelineTests {
    @Test("Multi-sentence scenario setup separated by pauses connects into one unified answer card")
    @MainActor
    func connectsMultiSentenceSetupAcrossPauses() {
        let suiteName = "com.local.interPilot.videoGapTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .localOllama
        settings.ollamaEndpoint = "invalid://test"

        let coordinator = InterviewSessionCoordinator(settings: settings)

        // Simulate TozN7z3Yif8 1:06 Startup Time Optimization asked across 3 paused chunks
        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "Suppose you have a Spring Boot application running in production.",
            similarityScore: 0.14,
            forceTrigger: false
        )
        #expect(coordinator.answers.isEmpty)

        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "After a recent release, the startup time jumped to 45 seconds.",
            similarityScore: 0.12,
            forceTrigger: false
        )
        #expect(coordinator.answers.isEmpty)

        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "How will you optimize it?",
            similarityScore: 0.11,
            forceTrigger: false
        )
        #expect(coordinator.answers.count == 1)
        let q = coordinator.answers[0].question
        #expect(q.contains("Spring Boot application"))
        #expect(q.contains("45 seconds"))
        #expect(q.contains("How will you optimize it?"))

        coordinator.clearMemory()
    }

    @Test("Topic transition phrases like 'let's move ahead' remove previous question card and clear stale context")
    @MainActor
    func topicTransitionRemovesPreviousCard() {
        let suiteName = "com.local.interPilot.transitionTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .localOllama
        settings.ollamaEndpoint = "invalid://test"

        let coordinator = InterviewSessionCoordinator(settings: settings)

        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "How will you optimize Spring Boot startup time?",
            similarityScore: 0.10,
            forceTrigger: false
        )
        #expect(coordinator.answers.count == 1)

        // Inline acknowledgment + transition
        let parsed = TopicRelevanceFilter.detectTopicTransition("Okay great, let's move ahead.")
        #expect(parsed.isTransition == true)
        #expect(parsed.remainderQuestion.isEmpty)

        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "Okay great, let's move ahead.",
            similarityScore: 0.10,
            forceTrigger: false
        )
        #expect(coordinator.answers.isEmpty)
        #expect(coordinator.memory.recentTurns.isEmpty)

        // Inline transition followed immediately by a new question
        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "Good answer. Let's move ahead. How do you handle stale Redis cache in REST APIs?",
            similarityScore: 0.10,
            forceTrigger: false
        )
        #expect(coordinator.answers.count == 1)
        #expect(coordinator.answers[0].question.contains("Redis cache"))
        #expect(!coordinator.answers[0].question.lowercased().contains("move ahead"))
        #expect(!coordinator.answers[0].question.lowercased().contains("startup"))

        coordinator.clearMemory()
    }

    @Test("Brand-new short or pronoun-containing questions drop previous card and avoid mixing earlier context")
    @MainActor
    func newUnrelatedQuestionsDoNotMixOrKeepOldCard() {
        let suiteName = "com.local.interPilot.newTopicTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .localOllama
        settings.ollamaEndpoint = "invalid://test"

        let coordinator = InterviewSessionCoordinator(settings: settings)

        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "How do you debug HikariCP database connection pool exhaustion?",
            similarityScore: 0.11,
            forceTrigger: false
        )
        #expect(coordinator.answers.count == 1)

        // Short 4-word new question must NOT be treated as a back-reference
        coordinator.handleFinalTranscript(
            role: .interviewer,
            text: "Explain Singleton design pattern",
            similarityScore: 0.10,
            forceTrigger: false
        )
        #expect(coordinator.answers.count == 1)
        #expect(coordinator.answers[0].question == "Explain Singleton design pattern")

        // Question with intra-sentence "that" / "it" on a brand-new subject (ShedLock / cron) must NOT pull in Singleton
        let msgs = PromptBuilder.buildAnswerMessages(
            question: "With a Scheduled job across pods, how do you make sure that it executes only once?",
            memory: coordinator.memory
        )
        let userPrompt = msgs.last?.content ?? ""
        #expect(!userPrompt.contains("Singleton"))
        #expect(!userPrompt.contains("HikariCP"))

        coordinator.clearMemory()
    }

    @Test("PromptBuilder and AnswerHumanizer enforce first-person candidate perspective")
    func enforcesFirstPersonCandidatePerspective() {
        #expect(PromptBuilder.systemPrompt.contains("first-person"))
        #expect(PromptBuilder.systemPrompt.contains("\"I will...\""))

        let raw = "You should inspect HikariCP metrics. You can enable leak detection and you need to set a timeout. Also check `you_should_keep` in SQL."
        let cleaned = AnswerHumanizer.humanize(raw, isFinal: true)
        #expect(cleaned.contains("I would inspect HikariCP metrics."))
        #expect(cleaned.contains("I can enable leak detection"))
        #expect(cleaned.contains("I will set a timeout."))
        #expect(cleaned.contains("`you_should_keep`"))
    }

    @Test("Core Java acronym and homophone normalization for TCS-style interviews")
    func normalizesCoreJavaAcronymsAndHomophones() {
        #expect(AccentTranscriptNormalizer.normalize("What is the difference between J D K, J R E, and J V M?")
                == "What is the difference between JDK, JRE, and JVM?")
        #expect(AccentTranscriptNormalizer.normalize("Compare JDK and gre in Java bytecode execution")
                == "Compare JDK and JRE in Java bytecode execution")
        #expect(AccentTranscriptNormalizer.normalize("Explain oops concepts and array list vs linked list")
                == "Explain OOPs concepts and ArrayList vs LinkedList")
        #expect(AccentTranscriptNormalizer.normalize("Use hikari cp with shed lock for scheduled jobs")
                == "Use HikariCP with ShedLock for scheduled jobs")
    }

    @Test("Rapid Core Java yes/no, intro, closing detection and definitional mock-candidate suppression")
    func detectsRapidCoreJavaAndSuppressesMockDefinitions() {
        let detector = QuestionDetector()
        #expect(detector.evaluate(text: "Can we overload main").shouldTrigger == true)
        #expect(detector.evaluate(text: "Please introduce yourself").shouldTrigger == true)
        #expect(detector.evaluate(text: "That's all from my side, do you have any questions for us?").shouldTrigger == true)

        // Definitional mock-candidate answers on system audio must be suppressed
        let mockDef1 = "Yes sir, JDK stands for Java Development Kit and includes the compiler."
        let mockDef2 = "The difference between JDK and JRE is that JDK includes compiler tools."
        #expect(detector.evaluate(text: mockDef1).shouldTrigger == false)
        #expect(detector.evaluate(text: mockDef2).shouldTrigger == false)
        if case .candidateAnswerNarrative = InterviewerRoleVerifier.analyze(mockDef1) {
            // expected
        } else {
            Issue.record("Expected candidateAnswerNarrative for mockDef1")
        }
        if case .candidateAnswerNarrative = InterviewerRoleVerifier.analyze(mockDef2) {
            // expected
        } else {
            Issue.record("Expected candidateAnswerNarrative for mockDef2")
        }
    }

    @Test("Short pronoun follow-up ('Can we overload it?') preserves immediately preceding main method turn")
    func shortPronounFollowUpPreservesContext() {
        let mem = RollingConversationMemory(maxRecentTurns: 10)
        mem.append(role: .interviewer, text: "Explain public static void main in Java.")
        mem.append(role: .candidate, text: "It is the JVM entry point method.")

        let msgs = PromptBuilder.buildAnswerMessages(question: "Can we overload it?", memory: mem)
        let userContent = msgs.last?.content ?? ""
        #expect(userContent.contains("public static void main"))
        #expect(userContent.contains("Can we overload it?"))
    }

    private static func synthesizeWav16k(voice: String, text: String, outURL: URL) throws -> [Float] {
        var lastStatus: Int32 = 0
        for attempt in 1...3 {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            proc.arguments = [
                "-v", voice,
                "--file-format=WAVE",
                "--data-format=LEF32@16000",
                "-o", outURL.path,
                text
            ]
            try proc.run()
            proc.waitUntilExit()
            lastStatus = proc.terminationStatus
            if lastStatus == 0 && FileManager.default.fileExists(atPath: outURL.path) {
                break
            }
            if attempt < 3 {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        guard lastStatus == 0 else {
            throw NSError(domain: "VideoScenarioTest", code: Int(lastStatus), userInfo: [
                NSLocalizedDescriptionKey: "say failed for voice \(voice)"
            ])
        }

        let audioFile = try AVAudioFile(forReading: outURL)
        let frameCount = AVAudioFrameCount(audioFile.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: frameCount) else {
            return []
        }
        try audioFile.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    private static func feedThroughVAD(_ samples: [Float], vad: SileroVADProcessor) -> [[Float]] {
        var collected: [[Float]] = []
        let chunkSize = 512
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + chunkSize)
            let result = vad.accept(samples: Array(samples[offset..<end]))
            collected.append(contentsOf: result.completedSegments)
            offset = end
        }
        return collected
    }

    @Test("Live audio-detection end-to-end test matching TozN7z3Yif8 chapters (VAD -> Whisper -> Coordinator -> Qwen2.5-Coder)")
    @MainActor
    func liveVideoScenarioAudioDetectionEndToEnd() async throws {
        guard ModelPaths.resolveSileroVADModel() != nil,
              ModelPaths.resolveWhisperModel(.smallMultilingualQ5_1) != nil,
              ModelPaths.resolveLlamaServerBinary() != nil,
              ModelPaths.resolveQwenModel() != nil else {
            print("SKIP liveVideoScenarioAudioDetectionEndToEnd: bundled models not present")
            return
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("interpilot_video_e2e_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let silence1_4s = [Float](repeating: 0, count: 22_400)

        // Build realistic TozN7z3Yif8 interview audio segments in Indian English:
        // Aman = interviewer, Rishi = mock candidate (Mahabhu)
        let ch2Part1 = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "Suppose you have a Spring Boot application running in production.",
            outURL: tempDir.appendingPathComponent("ch2_1.wav")
        )
        let ch2Part2 = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "After a recent release, the startup time jumped to forty five seconds.",
            outURL: tempDir.appendingPathComponent("ch2_2.wav")
        )
        let ch2Part3 = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "How will you optimize it?",
            outURL: tempDir.appendingPathComponent("ch2_3.wav")
        )
        let mockCandidate = try Self.synthesizeWav16k(
            voice: "Rishi",
            text: "Yeah so basically in my current project we have used lazy initialization and excluded unused auto configurations to reduce startup time.",
            outURL: tempDir.appendingPathComponent("cand_1.wav")
        )
        let transition = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "Okay great, let's move ahead.",
            outURL: tempDir.appendingPathComponent("trans.wav")
        )
        let ch3Part1 = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "In our REST API we use Redis cache, and after updates users still see stale data.",
            outURL: tempDir.appendingPathComponent("ch3_1.wav")
        )
        let ch3Part2 = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "How will you fix this caching issue?",
            outURL: tempDir.appendingPathComponent("ch3_2.wav")
        )

        let suiteName = "com.local.interPilot.videoE2E.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .bundledLlamaServer
        settings.selectedWhisperModel = .smallMultilingualQ5_1

        let coordinator = InterviewSessionCoordinator(settings: settings)
        await coordinator.bootstrap()
        defer {
            Task { @MainActor in
                await coordinator.shutdown()
            }
        }
        try await coordinator.whisper.preload(variant: .smallMultilingualQ5_1)

        let vad = try SileroVADProcessor(speechThreshold: 0.35, silenceDurationMs: 780)

        func pushAudio(_ samples: [Float]) async throws {
            let segs = Self.feedThroughVAD(samples + silence1_4s, vad: vad)
            for seg in segs {
                await coordinator.processSpeechSegment(
                    SpeechSegmentEvent(source: .systemAudio, samples16k: seg, isPartial: false)
                )
            }
            // Wait briefly for pending hold buffer to flush
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        func waitForAnswerComplete(timeoutSeconds: TimeInterval = 25.0) async throws {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if let card = coordinator.answers.first,
                   !card.isStreaming,
                   (!card.answerMarkdown.isEmpty || card.errorText != nil) {
                    return
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        // --- Chapter 2: Spring Boot Startup Time Optimization ---
        try await pushAudio(ch2Part1 + silence1_4s + ch2Part2 + silence1_4s + ch2Part3)
        try await waitForAnswerComplete()

        let ch2Count = coordinator.answers.count
        if ch2Count == 0 {
            print("=== CH2 DEBUG TRANSCRIPTS ===")
            for t in coordinator.transcriptEntries { print("  [\(t.role.rawValue)] trig=\(t.triggeredAnswer) :: \(t.text)") }
        }
        let ch2Card = try #require(coordinator.answers.first, "Expected Chapter 2 answer card from live audio")
        print("=== CH2 QUESTION ===\n\(ch2Card.question)\n=== CH2 ANSWER ===\n\(ch2Card.answerMarkdown)\n====================")
        #expect(ch2Count == 1)
        #expect(ch2Card.errorText == nil)
        #expect(ch2Card.question.lowercased().contains("spring boot"))
        #expect(ch2Card.question.lowercased().contains("startup") || ch2Card.question.lowercased().contains("start up"))
        let ch2Lower = ch2Card.answerMarkdown.lowercased()
        #expect(ch2Lower.contains("i will") || ch2Lower.contains("i would") || ch2Lower.contains("i'll") || ch2Lower.contains("i use") || ch2Lower.contains("i check") || ch2Lower.contains("i configure") || ch2Lower.contains("i enable"))
        #expect(ch2Lower.contains("lazy") || ch2Lower.contains("auto") || ch2Lower.contains("actuator") || ch2Lower.contains("startup") || ch2Lower.contains("bean") || ch2Lower.contains("config"))
        #expect(!ch2Lower.contains("to optimize the startup time"))
        #expect(!ch2Lower.contains("**additional information:**"))
        #expect(!ch2Lower.contains("helloworld"))

        // --- Mock Candidate Mahabhu speaks on system audio -> must NOT create a new card ---
        let beforeCandidateAnswers = coordinator.answers
        try await pushAudio(mockCandidate)
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(coordinator.answers.count == beforeCandidateAnswers.count)
        #expect(coordinator.answers.first?.id == ch2Card.id)

        // --- Transition: "Okay great, let's move ahead." -> must remove Chapter 2 card ---
        try await pushAudio(transition)
        try await Task.sleep(nanoseconds: 600_000_000)
        print("=== AFTER TRANSITION CARDS: \(coordinator.answers.count) ===")
        #expect(coordinator.answers.isEmpty)

        // --- Chapter 3: REST API Redis Stale Cache ---
        try await pushAudio(ch3Part1 + silence1_4s + ch3Part2)
        try await waitForAnswerComplete()

        let ch3Card = try #require(coordinator.answers.first, "Expected Chapter 3 answer card from live audio")
        print("=== CH3 QUESTION ===\n\(ch3Card.question)\n=== CH3 ANSWER ===\n\(ch3Card.answerMarkdown)\n====================")
        #expect(coordinator.answers.count == 1)
        #expect(ch3Card.errorText == nil)
        #expect(ch3Card.question.lowercased().contains("redis") || ch3Card.question.lowercased().contains("cach"))
        #expect(!ch3Card.question.lowercased().contains("catching"))
        #expect(!ch3Card.question.lowercased().contains("startup"))
        let ch3Lower = ch3Card.answerMarkdown.lowercased()
        #expect(ch3Lower.contains("i will") || ch3Lower.contains("i would") || ch3Lower.contains("i'll") || ch3Lower.contains("i use") || ch3Lower.contains("i evict") || ch3Lower.contains("i invalidate") || ch3Lower.contains("i configure"))
        #expect(ch3Lower.contains("cache") || ch3Lower.contains("evict") || ch3Lower.contains("ttl") || ch3Lower.contains("invalidat") || ch3Lower.contains("redis"))
        #expect(!ch3Lower.contains("lazy initialization") && !ch3Lower.contains("startup time"))
        #expect(!ch3Lower.contains("to fix the caching issue"))
        #expect(!ch3Lower.contains("**additional information:**"))

        await coordinator.shutdown()
    }

    @Test("Live 3-voice TCS panel audio end-to-end test matching 6XQKW-PjfAA (Aman Tech + Rishi Candidate + Daniel Manager)")
    @MainActor
    func liveTCSJavaAndManagerPanelAudioEndToEnd() async throws {
        guard ModelPaths.resolveSileroVADModel() != nil,
              ModelPaths.resolveWhisperModel(.smallMultilingualQ5_1) != nil,
              ModelPaths.resolveSpeakerModel() != nil,
              ModelPaths.resolveLlamaServerBinary() != nil,
              ModelPaths.resolveQwenModel() != nil else {
            print("SKIP liveTCSJavaAndManagerPanelAudioEndToEnd: bundled models not present")
            return
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("interpilot_tcs_e2e_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let silence1_4s = [Float](repeating: 0, count: 22_400)

        let q1Audio = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "What is the difference between J D K, J R E, and J V M?",
            outURL: tempDir.appendingPathComponent("tcs_q1.wav")
        )
        let candAudio = try Self.synthesizeWav16k(
            voice: "Rishi",
            text: "Yes sir, J D K stands for Java Development Kit, and the difference between J D K and J R E is that J D K includes compiler tools.",
            outURL: tempDir.appendingPathComponent("tcs_cand.wav")
        )
        let q2Audio = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "Explain public static void main in Java.",
            outURL: tempDir.appendingPathComponent("tcs_q2.wav")
        )
        let q2FollowUpAudio = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "Can we overload it?",
            outURL: tempDir.appendingPathComponent("tcs_q2_fu.wav")
        )
        let handoffAudio = try Self.synthesizeWav16k(
            voice: "Aman",
            text: "Okay I am done from my side, over to you Rajesh.",
            outURL: tempDir.appendingPathComponent("tcs_handoff.wav")
        )
        let managerAudio = try Self.synthesizeWav16k(
            voice: "Daniel",
            text: "How much would you rate yourself in Java out of ten?",
            outURL: tempDir.appendingPathComponent("tcs_mgr.wav")
        )

        let suiteName = "com.local.interPilot.tcsE2E.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.llmBackendMode = .bundledLlamaServer
        settings.selectedWhisperModel = .smallMultilingualQ5_1

        let coordinator = InterviewSessionCoordinator(settings: settings)
        await coordinator.bootstrap()
        defer {
            Task { @MainActor in
                await coordinator.shutdown()
            }
        }
        try await coordinator.whisper.preload(variant: .smallMultilingualQ5_1)

        let vad = try SileroVADProcessor(speechThreshold: 0.35, silenceDurationMs: 780)

        func pushAudio(_ samples: [Float]) async throws {
            let leadSilence = [Float](repeating: 0, count: 6_400) // 0.4s pre-roll like live audio stream
            let segs = Self.feedThroughVAD(leadSilence + samples + silence1_4s, vad: vad)
            for seg in segs {
                await coordinator.processSpeechSegment(
                    SpeechSegmentEvent(source: .systemAudio, samples16k: seg, isPartial: false)
                )
            }
            try await Task.sleep(nanoseconds: 550_000_000)
        }

        func waitForAnswerComplete(previousCardID: UUID? = nil, timeoutSeconds: TimeInterval = 28.0) async throws {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if let card = coordinator.answers.first,
                   card.id != previousCardID,
                   !card.isStreaming,
                   (!card.answerMarkdown.isEmpty || card.errorText != nil) {
                    return
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        // 1. Tech Interviewer 1 (Aman): JDK / JRE / JVM
        try await pushAudio(q1Audio)
        try await waitForAnswerComplete()
        let q1Card = try #require(coordinator.answers.first, "Expected JDK/JRE/JVM answer card")
        print("=== TCS Q1 ===\n\(q1Card.question)\n=== TCS A1 ===\n\(q1Card.answerMarkdown)\n============")
        #expect(q1Card.errorText == nil)
        #expect(q1Card.question.contains("JDK"))
        #expect(q1Card.question.contains("JVM"))
        let a1Lower = q1Card.answerMarkdown.lowercased()
        #expect(a1Lower.contains("jdk") && a1Lower.contains("jvm"))
        #expect(!a1Lower.contains("lies in their"))
        #expect(!a1Lower.contains("**additional information:**"))

        // 2. Mock Candidate (Rishi) -> must NOT trigger a new card
        let countBeforeCand = coordinator.answers.count
        try await pushAudio(candAudio)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(coordinator.answers.count == countBeforeCand)
        #expect(coordinator.answers.first?.id == q1Card.id)

        // 3. Tech Interviewer 1 (Aman): public static void main -> replaces Q1 card
        try await pushAudio(q2Audio)
        try await waitForAnswerComplete(previousCardID: q1Card.id)
        if coordinator.answers.first?.id == q1Card.id {
            print("=== TCS Q2 DEBUG TRANSCRIPTS (panelists=\(coordinator.detectedInterviewerCount)) ===")
            for t in coordinator.transcriptEntries { print("  [\(t.role.rawValue) INT \(t.interviewerIndex ?? -1)] trig=\(t.triggeredAnswer) :: \(t.text)") }
        }
        let q2Card = try #require(coordinator.answers.first, "Expected main method answer card")
        print("=== TCS Q2 ===\n\(q2Card.question)\n=== TCS A2 ===\n\(q2Card.answerMarkdown)\n============")
        #expect(coordinator.answers.count == 1)
        #expect(q2Card.question.lowercased().contains("main"))
        #expect(!q2Card.answerMarkdown.lowercased().contains("jdk"))
        #expect(!q2Card.answerMarkdown.lowercased().contains("when i explain"))

        // 4. Rapid 4-word pronoun follow-up ("Can we overload it?")
        try await pushAudio(q2FollowUpAudio)
        try await waitForAnswerComplete(previousCardID: q2Card.id)
        let fuCard = try #require(coordinator.answers.first, "Expected overload follow-up card")
        print("=== TCS Q2 FU ===\n\(fuCard.question)\n=== TCS A2 FU ===\n\(fuCard.answerMarkdown)\n===============")
        #expect(fuCard.errorText == nil)
        let fuLower = fuCard.answerMarkdown.lowercased()
        #expect(fuLower.contains("overload") || fuLower.contains("main"))

        // 5. Handoff to Manager round (Aman -> Daniel)
        try await pushAudio(handoffAudio)
        try await pushAudio(managerAudio)
        try await waitForAnswerComplete(previousCardID: fuCard.id)
        let mgrCard = try #require(coordinator.answers.first, "Expected Manager self-rating answer card")
        print("=== TCS MGR (INT \(mgrCard.interviewerIndex ?? -1), panelists=\(coordinator.detectedInterviewerCount)) ===\n\(mgrCard.question)\n=== TCS MGR ANS ===\n\(mgrCard.answerMarkdown)\n==================")
        #expect(mgrCard.errorText == nil)
        #expect(coordinator.detectedInterviewerCount >= 2)
        #expect(mgrCard.interviewerIndex != nil && mgrCard.interviewerIndex != q1Card.interviewerIndex)
        let mgrLower = mgrCard.answerMarkdown.lowercased()
        #expect(!mgrLower.contains("as an ai"))
        #expect(mgrLower.contains("i ") || mgrLower.contains("i'll") || mgrLower.contains("my "))

        await coordinator.shutdown()
    }
}
