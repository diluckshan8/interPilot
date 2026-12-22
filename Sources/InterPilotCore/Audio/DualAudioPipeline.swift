import Foundation

public struct SpeechSegmentEvent: Sendable {
    public let source: AudioStreamSource
    public let samples16k: [Float]
    public let isPartial: Bool
    public let hadDirectMicDominance: Bool
    public let timestamp: Date

    public init(
        source: AudioStreamSource,
        samples16k: [Float],
        isPartial: Bool,
        hadDirectMicDominance: Bool = true,
        timestamp: Date = Date()
    ) {
        self.source = source
        self.samples16k = samples16k
        self.isPartial = isPartial
        self.hadDirectMicDominance = hadDirectMicDominance
        self.timestamp = timestamp
    }
}

public final class DualAudioPipeline: @unchecked Sendable {
    private let micCapture = MicrophoneAudioCapture()
    private var tapCapture: AnyObject?
    private let sckFallback = ScreenCaptureKitAudioCapture()

    private let micVAD: SileroVADProcessor
    private let systemVAD: SileroVADProcessor
    private let enableVoiceProcessing: Bool

    private let micVADQueue = DispatchQueue(label: "com.local.interPilot.micVAD", qos: .userInitiated)
    private let systemVADQueue = DispatchQueue(label: "com.local.interPilot.sysVAD", qos: .userInitiated)

    private var activeSystemIsTap = false
    private var activeSystemIsSCK = false
    private var isRunning = false
    private var lastMicSpeechTime: Date = .distantPast
    private let micStateLock = NSLock()
    private var lastSystemAudioTime: Date = .distantPast
    private var lastSystemVoiceFrameTime: Date = .distantPast
    private let sysStateLock = NSLock()
    private var activeMicSegmentHadDominance = false

    public private(set) var activeSystemBackend: String = "Idle"

    public var onSpeechSegment: ((SpeechSegmentEvent) -> Void)?
    public var onLevels: ((Float, Float) -> Void)?
    public var onMicRawSamples: (([Float]) -> Void)?
    public var onStatusMessage: ((String) -> Void)?

    private var latestMicLevel: Float = 0
    private var latestSysLevel: Float = 0
    private var latestMicRawRMS: Float = 0
    private var latestSysRawRMS: Float = 0
    private let levelLock = NSLock()

    public init(speechThreshold: Float = 0.35, silenceDurationMs: Int = 600, enableVoiceProcessing: Bool = false) throws {
        self.micVAD = try SileroVADProcessor(speechThreshold: speechThreshold, silenceDurationMs: silenceDurationMs)
        self.systemVAD = try SileroVADProcessor(speechThreshold: speechThreshold, silenceDurationMs: silenceDurationMs)
        self.enableVoiceProcessing = enableVoiceProcessing
    }

    public var hasRecentMicActivity: Bool {
        micStateLock.lock()
        defer { micStateLock.unlock() }
        return Date().timeIntervalSince(lastMicSpeechTime) < 1.5
    }

    public var hasRecentSystemAudioActivity: Bool {
        sysStateLock.lock()
        defer { sysStateLock.unlock() }
        return Date().timeIntervalSince(lastSystemAudioTime) < 2.0
    }

    public var isInterviewerCurrentlySpeaking: Bool {
        sysStateLock.lock()
        let recentVoiceFrame = Date().timeIntervalSince(lastSystemVoiceFrameTime) < 0.35
        sysStateLock.unlock()
        return systemVAD.isCurrentlySpeaking || recentVoiceFrame
    }

    public func reconfigureVAD(speechThreshold: Float, silenceDurationMs: Int) {
        micVADQueue.async { [weak self] in
            try? self?.micVAD.reconfigure(speechThreshold: speechThreshold, silenceDurationMs: silenceDurationMs)
        }
        systemVADQueue.async { [weak self] in
            try? self?.systemVAD.reconfigure(speechThreshold: speechThreshold, silenceDurationMs: silenceDurationMs)
        }
    }

    public func start() async throws {
        guard !isRunning else { return }

        let micGranted = await MicrophoneAudioCapture.requestPermissionIfNeeded()
        if !micGranted {
            onStatusMessage?("Microphone permission missing; interviewer capture only.")
        } else {
            micCapture.onSamples16k = { [weak self] samples, level in
                guard let self else { return }
                let micRaw = AudioResampler.rawRMS(samples)
                self.updateLevel(mic: level, sys: nil, micRaw: micRaw, sysRaw: nil)
                self.levelLock.lock()
                let sysLevel = self.latestSysLevel
                let sysRaw = self.latestSysRawRMS
                self.levelLock.unlock()
                // Only treat mic audio as direct candidate speech when system audio is quiet
                // or the mic energy clearly exceeds open-speaker playback energy (avoids bleed locking hasRecentMicActivity = true).
                let isMicDominant = level > 0.24 && (sysLevel < 0.12 || micRaw > sysRaw * 1.30)
                if level > 0.28 && (sysLevel < 0.12 || micRaw > sysRaw * 1.35) {
                    self.micStateLock.lock()
                    self.lastMicSpeechTime = Date()
                    self.micStateLock.unlock()
                }
                self.onMicRawSamples?(samples)
                self.micVADQueue.async {
                    if isMicDominant {
                        self.activeMicSegmentHadDominance = true
                    }
                    let result = self.micVAD.accept(samples: samples)
                    for seg in result.completedSegments {
                        let dominant = self.activeMicSegmentHadDominance
                        self.activeMicSegmentHadDominance = false
                        self.onSpeechSegment?(
                            SpeechSegmentEvent(
                                source: .microphone,
                                samples16k: seg,
                                isPartial: false,
                                hadDirectMicDominance: dominant
                            )
                        )
                    }
                    if let partial = result.partialSegment {
                        self.onSpeechSegment?(
                            SpeechSegmentEvent(
                                source: .microphone,
                                samples16k: partial,
                                isPartial: true,
                                hadDirectMicDominance: self.activeMicSegmentHadDominance
                            )
                        )
                    }
                }
            }
            do {
                try micCapture.start(enableVoiceProcessing: enableVoiceProcessing)
            } catch {
                onStatusMessage?("Mic warning: \(error.localizedDescription)")
            }
        }

        // System Audio: prefer Core Audio Process Tap (macOS 14.2+), auto-fallback to ScreenCaptureKit
        var tapSucceeded = false
        if #available(macOS 14.2, *) {
            let tap = SystemAudioTapCapture()
            tap.onSamples16k = { [weak self] samples, level in
                self?.handleSystemSamples(samples, level: level)
            }
            do {
                try tap.start()
                self.tapCapture = tap
                self.activeSystemIsTap = true
                self.activeSystemBackend = "CoreAudio Tap"
                tapSucceeded = true
            } catch {
                onStatusMessage?("Process Tap unavailable (\(error.localizedDescription)); falling back to ScreenCaptureKit.")
            }
        }

        if !tapSucceeded {
            sckFallback.onSamples16k = { [weak self] samples, level in
                self?.handleSystemSamples(samples, level: level)
            }
            try await sckFallback.start()
            activeSystemIsSCK = true
            activeSystemBackend = "ScreenCaptureKit"
        }

        isRunning = true
    }

    public func stop() async {
        guard isRunning else { return }
        isRunning = false

        micCapture.stop()

        if activeSystemIsTap {
            if #available(macOS 14.2, *), let tap = tapCapture as? SystemAudioTapCapture {
                tap.stop()
            }
            tapCapture = nil
            activeSystemIsTap = false
        }

        if activeSystemIsSCK {
            await sckFallback.stop()
            activeSystemIsSCK = false
        }

        let micTail = micVADQueue.sync { micVAD.flush() }
        for seg in micTail {
            onSpeechSegment?(SpeechSegmentEvent(source: .microphone, samples16k: seg, isPartial: false))
        }
        let sysTail = systemVADQueue.sync { systemVAD.flush() }
        for seg in sysTail {
            onSpeechSegment?(SpeechSegmentEvent(source: .systemAudio, samples16k: seg, isPartial: false))
        }

        micVADQueue.sync {
            micVAD.reset()
            activeMicSegmentHadDominance = false
        }
        systemVADQueue.sync { systemVAD.reset() }
        activeSystemBackend = "Idle"
        updateLevel(mic: 0, sys: 0)
    }

    public func activeInterviewerSpeechSnapshot() -> [Float]? {
        systemVADQueue.sync { systemVAD.currentActiveSpeech() }
    }

    /// Clears queued audio and VAD state buffers without interrupting live capture streams.
    public func resetSessionBuffers() {
        micVADQueue.async { [weak self] in
            self?.micVAD.reset()
            self?.activeMicSegmentHadDominance = false
        }
        systemVADQueue.async { [weak self] in
            self?.systemVAD.reset()
        }
        micStateLock.lock()
        lastMicSpeechTime = .distantPast
        micStateLock.unlock()
        sysStateLock.lock()
        lastSystemAudioTime = .distantPast
        lastSystemVoiceFrameTime = .distantPast
        sysStateLock.unlock()
    }

    private func handleSystemSamples(_ samples: [Float], level: Float) {
        let sysRaw = AudioResampler.rawRMS(samples)
        updateLevel(mic: nil, sys: level, micRaw: nil, sysRaw: sysRaw)
        if level > 0.10 {
            sysStateLock.lock()
            lastSystemAudioTime = Date()
            if level > 0.14 {
                lastSystemVoiceFrameTime = Date()
            }
            sysStateLock.unlock()
        }
        systemVADQueue.async { [weak self] in
            guard let self else { return }
            let result = self.systemVAD.accept(samples: samples)
            for seg in result.completedSegments {
                self.onSpeechSegment?(SpeechSegmentEvent(source: .systemAudio, samples16k: seg, isPartial: false))
            }
            if let partial = result.partialSegment {
                self.onSpeechSegment?(SpeechSegmentEvent(source: .systemAudio, samples16k: partial, isPartial: true))
            }
        }
    }

    private func updateLevel(mic: Float?, sys: Float?, micRaw: Float? = nil, sysRaw: Float? = nil) {
        levelLock.lock()
        if let mic { latestMicLevel = mic }
        if let sys { latestSysLevel = sys }
        if let micRaw { latestMicRawRMS = micRaw }
        if let sysRaw { latestSysRawRMS = sysRaw }
        let m = latestMicLevel
        let s = latestSysLevel
        levelLock.unlock()
        onLevels?(m, s)
    }
}
