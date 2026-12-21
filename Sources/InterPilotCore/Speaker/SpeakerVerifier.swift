import Accelerate
import CSherpaOnnx
import Foundation

public enum SpeakerVerifierError: Error, LocalizedError {
    case modelNotFound(String)
    case extractorInitFailed
    case audioTooShort

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let name): return "Speaker verification model missing: \(name)"
        case .extractorInitFailed: return "Failed to initialize sherpa-onnx speaker embedding extractor."
        case .audioTooShort: return "Speech segment is too short to compute a reliable voiceprint embedding."
        }
    }
}

public final class SpeakerVerifier: @unchecked Sendable {
    public static let sampleRate: Int32 = 16_000
    public static let minimumSamples: Int = 7_200 // 0.45s at 16 kHz

    private let lock = NSLock()
    private var extractor: OpaquePointer?
    public let embeddingDimension: Int

    public init(modelURL: URL? = ModelPaths.resolveSpeakerModel(), numThreads: Int32 = 2) throws {
        guard let modelURL, FileManager.default.fileExists(atPath: modelURL.path) else {
            throw SpeakerVerifierError.modelNotFound(ModelPaths.speakerModelFilename)
        }

        let created: OpaquePointer? = modelURL.path.withCString { modelPath in
            "cpu".withCString { provider in
                var config = SherpaOnnxSpeakerEmbeddingExtractorConfig(
                    model: modelPath,
                    num_threads: numThreads,
                    debug: 0,
                    provider: provider
                )
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }

        guard let created else {
            throw SpeakerVerifierError.extractorInitFailed
        }
        self.extractor = created
        self.embeddingDimension = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(created))
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        if let extractor {
            SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor)
            self.extractor = nil
        }
    }

    /// Computes an L2-normalized speaker embedding vector from 16 kHz mono Float32 PCM samples.
    public func extractEmbedding(samples16kMono: [Float]) -> [Float]? {
        guard samples16kMono.count >= Self.minimumSamples else { return nil }

        lock.lock()
        defer { lock.unlock() }
        guard let extractor else { return nil }

        guard let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else {
            return nil
        }
        defer { SherpaOnnxDestroyOnlineStream(stream) }

        samples16kMono.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            SherpaOnnxOnlineStreamAcceptWaveform(stream, Self.sampleRate, base, Int32(buffer.count))
        }
        SherpaOnnxOnlineStreamInputFinished(stream)

        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) == 1 else {
            return nil
        }
        guard let rawEmbedding = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream) else {
            return nil
        }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(rawEmbedding) }

        let vector = Array(UnsafeBufferPointer(start: rawEmbedding, count: embeddingDimension))
        return VoiceprintStore.l2Normalize(vector)
    }

    /// Computes cosine similarity in [-1.0, 1.0] using Accelerate/vDSP.
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        let count = vDSP_Length(a.count)
        var dot: Float = 0
        var sumSqA: Float = 0
        var sumSqB: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, count)
        vDSP_svesq(a, 1, &sumSqA, count)
        vDSP_svesq(b, 1, &sumSqB, count)
        let denom = sqrt(sumSqA) * sqrt(sumSqB)
        guard denom > 1e-8 else { return 0 }
        return max(-1.0, min(1.0, dot / denom))
    }
}
