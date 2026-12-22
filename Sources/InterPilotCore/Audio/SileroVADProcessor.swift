import CSherpaOnnx
import Foundation

public enum SileroVADError: Error, LocalizedError {
    case modelNotFound(String)
    case initFailed

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let name): return "Silero VAD model missing: \(name)"
        case .initFailed: return "Failed to initialize sherpa-onnx Silero VAD."
        }
    }
}

public final class SileroVADProcessor: @unchecked Sendable {
    public static let sampleRate: Int32 = 16_000
    public static let windowSize: Int = 512

    private let lock = NSLock()
    private var vad: OpaquePointer?
    private let modelURL: URL
    private var pendingSamples: [Float] = []
    private var inProgressSamples: [Float] = []
    private var isCurrentlyInSpeech: Bool = false
    private var lastPartialEmitDate: Date = .distantPast
    private let maxInProgressSamples: Int = 16_000 * 18

    public private(set) var speechThreshold: Float
    public private(set) var silenceDurationSeconds: Float

    public var isCurrentlySpeaking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCurrentlyInSpeech
    }

    public init(
        modelURL: URL? = ModelPaths.resolveSileroVADModel(),
        speechThreshold: Float = 0.35,
        silenceDurationMs: Int = 600
    ) throws {
        guard let modelURL, FileManager.default.fileExists(atPath: modelURL.path) else {
            throw SileroVADError.modelNotFound(ModelPaths.sileroVADFilename)
        }
        self.modelURL = modelURL
        self.speechThreshold = speechThreshold
        self.silenceDurationSeconds = Float(silenceDurationMs) / 1000.0
        self.vad = try Self.makeVAD(
            modelPath: modelURL.path,
            threshold: speechThreshold,
            minSilenceDuration: self.silenceDurationSeconds
        )
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        if let vad {
            SherpaOnnxDestroyVoiceActivityDetector(vad)
            self.vad = nil
        }
    }

    public func reconfigure(speechThreshold: Float, silenceDurationMs: Int) throws {
        let silenceSec = Float(silenceDurationMs) / 1000.0
        lock.lock()
        defer { lock.unlock() }
        guard abs(speechThreshold - self.speechThreshold) > 0.005 || abs(silenceSec - self.silenceDurationSeconds) > 0.01 else {
            return
        }
        let next = try Self.makeVAD(
            modelPath: modelURL.path,
            threshold: speechThreshold,
            minSilenceDuration: silenceSec
        )
        if let old = vad {
            SherpaOnnxDestroyVoiceActivityDetector(old)
        }
        vad = next
        self.speechThreshold = speechThreshold
        self.silenceDurationSeconds = silenceSec
        pendingSamples.removeAll(keepingCapacity: true)
        inProgressSamples.removeAll(keepingCapacity: true)
        isCurrentlyInSpeech = false
    }

    /// Feeds arbitrary 16 kHz mono Float32 samples into Silero VAD.
    /// Returns completed utterances and an optional partial speech buffer for live preview.
    public func accept(samples: [Float], now: Date = Date()) -> (completedSegments: [[Float]], partialSegment: [Float]?) {
        guard !samples.isEmpty else { return ([], nil) }

        lock.lock()
        defer { lock.unlock() }
        guard let vad else { return ([], nil) }

        pendingSamples.append(contentsOf: samples)
        var offset = 0
        var completed: [[Float]] = []
        var partial: [Float]?

        while pendingSamples.count - offset >= Self.windowSize {
            let chunkEnd = offset + Self.windowSize
            pendingSamples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base.advanced(by: offset), Int32(Self.windowSize))
            }

            let detected = SherpaOnnxVoiceActivityDetectorDetected(vad) == 1
            if detected {
                isCurrentlyInSpeech = true
                inProgressSamples.append(contentsOf: pendingSamples[offset..<chunkEnd])
                if inProgressSamples.count > maxInProgressSamples {
                    inProgressSamples.removeFirst(inProgressSamples.count - maxInProgressSamples)
                }
            } else if isCurrentlyInSpeech {
                // Retain trailing silence frames until segment closes
                inProgressSamples.append(contentsOf: pendingSamples[offset..<chunkEnd])
            }

            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                if let segmentPtr = SherpaOnnxVoiceActivityDetectorFront(vad) {
                    let count = Int(segmentPtr.pointee.n)
                    if count > 0, let samplePtr = segmentPtr.pointee.samples {
                        completed.append(Array(UnsafeBufferPointer(start: samplePtr, count: count)))
                    }
                    SherpaOnnxDestroySpeechSegment(segmentPtr)
                }
                SherpaOnnxVoiceActivityDetectorPop(vad)
                inProgressSamples.removeAll(keepingCapacity: true)
                isCurrentlyInSpeech = false
                lastPartialEmitDate = .distantPast
            }

            offset = chunkEnd
        }

        if offset > 0 {
            pendingSamples.removeFirst(offset)
        }

        // Emit a compact trailing partial preview roughly every 1.6s (capped to 4.5s) while actively speaking.
        // Completed segments still retain the full utterance audio untouched.
        if completed.isEmpty && isCurrentlyInSpeech && inProgressSamples.count >= 19_200 {
            if now.timeIntervalSince(lastPartialEmitDate) >= 1.6 {
                let maxPartialSamples = 16_000 * 9 / 2 // 4.5s trailing window
                if inProgressSamples.count > maxPartialSamples {
                    partial = Array(inProgressSamples.suffix(maxPartialSamples))
                } else {
                    partial = inProgressSamples
                }
                lastPartialEmitDate = now
            }
        }

        return (completed, partial)
    }

    /// Forces flushing any buffered speech (used on pause or manual ⌘⇧Enter).
    public func flush() -> [[Float]] {
        lock.lock()
        defer { lock.unlock() }
        guard let vad else { return [] }

        if !pendingSamples.isEmpty {
            let padCount = max(0, Self.windowSize - pendingSamples.count)
            var padded = pendingSamples
            if padCount > 0 {
                padded.append(contentsOf: repeatElement(Float(0), count: padCount))
            }
            padded.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base, Int32(padded.count))
            }
            pendingSamples.removeAll(keepingCapacity: true)
        }

        SherpaOnnxVoiceActivityDetectorFlush(vad)
        var completed: [[Float]] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
            if let segmentPtr = SherpaOnnxVoiceActivityDetectorFront(vad) {
                let count = Int(segmentPtr.pointee.n)
                if count > 0, let samplePtr = segmentPtr.pointee.samples {
                    completed.append(Array(UnsafeBufferPointer(start: samplePtr, count: count)))
                }
                SherpaOnnxDestroySpeechSegment(segmentPtr)
            }
            SherpaOnnxVoiceActivityDetectorPop(vad)
        }
        inProgressSamples.removeAll(keepingCapacity: true)
        isCurrentlyInSpeech = false
        return completed
    }

    public func currentActiveSpeech() -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return inProgressSamples.count >= 8_000 ? inProgressSamples : nil
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        if let vad {
            SherpaOnnxVoiceActivityDetectorClear(vad)
            SherpaOnnxVoiceActivityDetectorReset(vad)
        }
        pendingSamples.removeAll(keepingCapacity: false)
        inProgressSamples.removeAll(keepingCapacity: false)
        isCurrentlyInSpeech = false
        lastPartialEmitDate = .distantPast
    }

    private static func makeVAD(
        modelPath: String,
        threshold: Float,
        minSilenceDuration: Float
    ) throws -> OpaquePointer {
        let created: OpaquePointer? = modelPath.withCString { cModel in
            "cpu".withCString { cProvider in
                let silero = SherpaOnnxSileroVadModelConfig(
                    model: cModel,
                    threshold: threshold,
                    min_silence_duration: minSilenceDuration,
                    min_speech_duration: 0.25,
                    window_size: Int32(Self.windowSize),
                    max_speech_duration: 18.0
                )
                let ten = SherpaOnnxTenVadModelConfig(
                    model: nil,
                    threshold: 0.5,
                    min_silence_duration: 0.5,
                    min_speech_duration: 0.25,
                    window_size: 256,
                    max_speech_duration: 15.0
                )
                var config = SherpaOnnxVadModelConfig(
                    silero_vad: silero,
                    sample_rate: Self.sampleRate,
                    num_threads: 1,
                    provider: cProvider,
                    debug: 0,
                    ten_vad: ten
                )
                return SherpaOnnxCreateVoiceActivityDetector(&config, 30.0)
            }
        }
        guard let created else {
            throw SileroVADError.initFailed
        }
        return created
    }
}
