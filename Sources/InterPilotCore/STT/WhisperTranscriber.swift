import Accelerate
import Foundation
import whisper

public enum WhisperTranscriberError: Error, LocalizedError {
    case modelNotFound(String)
    case initFailed(String)
    case transcriptionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let name): return "Whisper model file not found: \(name)"
        case .initFailed(let path): return "whisper.cpp failed to initialize model at \(path)"
        case .transcriptionFailed(let code): return "whisper_full returned error code \(code)"
        }
    }
}

public actor WhisperTranscriber {
    public static let defaultTechnicalPrompt =
        "Senior software engineering interview in Indian, British, European, and American English. " +
        "Terms: Java 21, JVM, virtual threads, HashMap, ConcurrentHashMap, CompletableFuture, " +
        "Spring Boot, @Transactional, Hibernate, Microservices, Kafka, partition rebalancing, " +
        "idempotency, transactional outbox, Saga, CQRS, Redis, cache stampede, CAP theorem, sharding, " +
        "AWS, EKS, Lambda, S3, RDS, DynamoDB, PostgreSQL, B-tree index, MVCC, ACID, SQL, MySQL, " +
        "NoSQL, Kubernetes, Python, GIL, asyncio, FastAPI, React.js, useEffect, useMemo, Fiber, REST API."

    private var context: OpaquePointer?
    public private(set) var loadedModelVariant: WhisperModelVariant?

    public init() {}

    deinit {
        if let context {
            whisper_free(context)
        }
    }

    public var isLoaded: Bool {
        context != nil
    }

    public func preload(variant: WhisperModelVariant) throws {
        if loadedModelVariant == variant, context != nil {
            return
        }
        unload()

        var resolvedVariant = variant
        var resolvedURL = ModelPaths.resolveWhisperModel(variant)
        if resolvedURL == nil {
            let fallbacks: [WhisperModelVariant] = [.smallMultilingualQ5_1, .baseEnQ5_1, .tinyEnQ5_1]
            for candidate in fallbacks where candidate != variant {
                if let url = ModelPaths.resolveWhisperModel(candidate) {
                    resolvedVariant = candidate
                    resolvedURL = url
                    break
                }
            }
        }
        guard let modelURL = resolvedURL else {
            throw WhisperTranscriberError.modelNotFound(variant.rawValue)
        }

        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true

        let created = modelURL.path.withCString { pathPtr in
            whisper_init_from_file_with_params(pathPtr, cparams)
        }
        guard let created else {
            throw WhisperTranscriberError.initFailed(modelURL.path)
        }

        context = created
        loadedModelVariant = resolvedVariant

        // 0.3s silent warmup to initialize Metal/CoreML compute buffers before live speech arrives
        let silence = [Float](repeating: 0, count: 4_800)
        _ = try? transcribe(samples16k: silence, isPartial: true)
    }

    public func unload() {
        if let context {
            whisper_free(context)
            self.context = nil
        }
        loadedModelVariant = nil
    }

    /// Removes DC offset, applies gentle adaptive gain for soft/distant voices, and optionally
    /// pads 80 ms silence boundaries so leading/trailing accented consonants are never clipped.
    public static func preprocessAudio(_ samples: [Float], padBoundaries: Bool) -> [Float] {
        guard !samples.isEmpty else { return samples }

        let count = vDSP_Length(samples.count)
        var mean: Float = 0
        vDSP_meanv(samples, 1, &mean, count)

        var centered = [Float](repeating: 0, count: samples.count)
        var negMean = -mean
        vDSP_vsadd(samples, 1, &negMean, &centered, 1, count)

        var peak: Float = 0
        vDSP_maxmgv(centered, 1, &peak, count)

        if peak >= 0.015 && peak < 0.78 {
            var gain = min(Float(6.0), Float(0.82) / peak)
            var scaled = [Float](repeating: 0, count: samples.count)
            vDSP_vsmul(centered, 1, &gain, &scaled, 1, count)
            var low: Float = -1.0
            var high: Float = 1.0
            vDSP_vclip(scaled, 1, &low, &high, &centered, 1, count)
        }

        guard padBoundaries else { return centered }
        let padCount = 1_280 // 80 ms at 16 kHz
        var padded = [Float](repeating: 0, count: padCount + centered.count + padCount)
        padded.replaceSubrange(padCount..<(padCount + centered.count), with: centered)
        return padded
    }

    public func transcribe(
        samples16k: [Float],
        isPartial: Bool = false,
        contextHint: String? = nil
    ) throws -> String {
        guard let context else { return "" }
        guard samples16k.count >= 3_200 else { return "" } // >= 0.2s at 16 kHz

        let prepared = Self.preprocessAudio(samples16k, padBoundaries: !isPartial)

        var promptString = Self.defaultTechnicalPrompt
        if let hint = contextHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            promptString += " Active context: \(String(hint.prefix(180)))"
        }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.translate = false
        params.detect_language = false
        params.no_context = true
        params.carry_initial_prompt = true
        params.single_segment = isPartial
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.no_timestamps = true

        if isPartial {
            params.temperature = 0.0
            params.temperature_inc = 0.0
            params.greedy.best_of = 1
        } else {
            // Fast greedy pass for clear speech; automatic confidence-guided retry on heavy accents
            params.temperature = 0.0
            params.temperature_inc = 0.2
            params.logprob_thold = -0.85
            params.entropy_thold = 2.4
            params.greedy.best_of = 2
        }

        // Keep both "en" and prompt C-string pointers alive across whisper_full!
        let status: Int32 = "en".withCString { langPtr in
            promptString.withCString { promptPtr in
                params.language = langPtr
                params.initial_prompt = promptPtr
                return prepared.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return Int32(-1) }
                    return whisper_full(context, params, base, Int32(buffer.count))
                }
            }
        }

        guard status == 0 else {
            throw WhisperTranscriberError.transcriptionFailed(status)
        }

        let segmentCount = whisper_full_n_segments(context)
        guard segmentCount > 0 else { return "" }

        var parts: [String] = []
        parts.reserveCapacity(Int(segmentCount))
        for i in 0..<segmentCount {
            if let cText = whisper_full_get_segment_text(context, i) {
                let text = String(cString: cText).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    parts.append(text)
                }
            }
        }

        let cleaned = Self.cleanTranscript(parts.joined(separator: " "))
        return AccentTranscriptNormalizer.normalize(cleaned, contextHint: contextHint)
    }

    public static func cleanTranscript(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Remove common Whisper non-speech tokens such as [BLANK_AUDIO], [Music], (coughing)
        if let regex = try? NSRegularExpression(pattern: #"(\[[^\]]+\]|\([^)]*\))"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }
}
