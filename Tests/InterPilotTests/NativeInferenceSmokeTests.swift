import Foundation
@testable import InterPilotCore
import Testing

@Suite("Native ONNX Inference & Offline Loopback Guards")
struct NativeInferenceSmokeTests {
    @Test("Silero VAD ONNX model loads and processes 16 kHz PCM via sherpa-onnx")
    func sileroVADLoadsAndRuns() throws {
        let modelURL = try #require(ModelPaths.resolveSileroVADModel())
        let vad = try SileroVADProcessor(modelURL: modelURL, speechThreshold: 0.35, silenceDurationMs: 600)

        let silence = [Float](repeating: 0, count: 16_000)
        let result = vad.accept(samples: silence)
        #expect(result.completedSegments.isEmpty)
        #expect(vad.flush().isEmpty)
    }

    @Test("WeSpeaker CAM++ ONNX speaker verifier loads and extracts L2-normalized embedding")
    func speakerVerifierLoadsAndExtracts() throws {
        let modelURL = try #require(ModelPaths.resolveSpeakerModel())
        let verifier = try SpeakerVerifier(modelURL: modelURL, numThreads: 2)
        #expect(verifier.embeddingDimension > 0)

        // Generate 1.2s deterministic harmonic waveform simulating voiced signal
        let sampleRate = 16_000.0
        var samples = [Float](repeating: 0, count: 19_200)
        for i in 0..<samples.count {
            let t = Double(i) / sampleRate
            samples[i] = Float(0.25 * sin(2 * .pi * 160 * t) + 0.12 * sin(2 * .pi * 320 * t) + 0.06 * sin(2 * .pi * 480 * t))
        }

        let embedding = try #require(verifier.extractEmbedding(samples16kMono: samples))
        #expect(embedding.count == verifier.embeddingDimension)
        #expect(abs(SpeakerVerifier.cosineSimilarity(embedding, embedding) - 1.0) < 1e-4)
    }

    @Test("LLMStreamingClient strictly forbids external non-loopback network endpoints")
    func loopbackGuardRejectsExternalHosts() {
        #expect(throws: LLMClientError.externalNetworkForbidden("api.openai.com")) {
            try LLMStreamingClient.validateLoopbackURL(URL(string: "https://api.openai.com/v1/chat/completions")!)
        }
        #expect(throws: LLMClientError.externalNetworkForbidden("example.com")) {
            try LLMStreamingClient.validateLoopbackURL(URL(string: "http://example.com:11434")!)
        }

        #expect(throws: Never.self) {
            try LLMStreamingClient.validateLoopbackURL(URL(string: "http://127.0.0.1:8080")!)
        }
        #expect(throws: Never.self) {
            try LLMStreamingClient.validateLoopbackURL(URL(string: "http://localhost:11434")!)
        }
    }

    @Test("WhisperTranscriber preloads bundled tiny.en-q5_1 model with Metal/CoreML when present")
    func whisperPreloadsBundledModel() async throws {
        guard ModelPaths.resolveWhisperModel(.tinyEnQ5_1) != nil else {
            return
        }
        let transcriber = WhisperTranscriber()
        try await transcriber.preload(variant: .tinyEnQ5_1)
        let loaded = await transcriber.isLoaded
        #expect(loaded == true)
        await transcriber.unload()
    }

    @Test("LlamaServerManager starts without CancellationError, handles concurrent callers, streams multi-question answer, and stops cleanly")
    func llamaServerStartsStreamsAndStopsCleanly() async throws {
        guard let binaryURL = ModelPaths.resolveLlamaServerBinary(),
              let modelURL = ModelPaths.resolveQwenModel() else {
            return
        }

        let server = LlamaServerManager()
        do {
            async let url1 = server.startIfNeeded(binaryURL: binaryURL, modelURL: modelURL)
            async let url2 = server.startIfNeeded(binaryURL: binaryURL, modelURL: modelURL)
            let (firstURL, secondURL) = try await (url1, url2)
            #expect(firstURL == secondURL)

            let analysis = ScreenProblemAnalysis(
                kind: .theory,
                detectedLanguage: "theory",
                badgeLabel: "Screen • 2 Qs",
                headline: "1. What is Spring Boot?\n2. Difference between HashMap and ConcurrentHashMap?",
                cleanedProblemText: "1. What is Spring Boot?\n2. Difference between HashMap and ConcurrentHashMap?",
                memorySummaryText: "2 questions",
                uniqueQuestions: [
                    "What is Spring Boot?",
                    "Difference between HashMap and ConcurrentHashMap?"
                ]
            )
            let memory = RollingConversationMemory(maxRecentTurns: 4)
            let messages = PromptBuilder.buildScreenProblemMessages(analysis: analysis, memory: memory)
            let client = LLMStreamingClient()
            defer { client.invalidate() }

            var buffer = ""
            var sawFinished = false
            let stream = client.streamChatCompletion(
                baseURL: firstURL,
                model: nil,
                messages: messages,
                maxTokens: 280,
                temperature: 0.2,
                topP: 0.9,
                cachePrompt: true
            )
            for try await event in stream {
                switch event {
                case .token(let delta, _):
                    buffer.append(delta)
                case .finished:
                    sawFinished = true
                }
            }

            let sanitized = AnswerHumanizer.humanizeScreenAnswer(
                buffer,
                kind: .theory,
                isMultiQuestion: true,
                isFinal: true
            )
            #expect(sawFinished == true)
            #expect(!sanitized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(sanitized.contains("1."))
            #expect(sanitized.contains("2."))

            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }
}
