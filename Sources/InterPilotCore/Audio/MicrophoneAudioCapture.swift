import AVFoundation
import Foundation

public enum MicrophoneCaptureError: Error, LocalizedError {
    case permissionDenied
    case invalidInputFormat

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Microphone access denied. Enable interPilot in System Settings → Privacy & Security → Microphone."
        case .invalidInputFormat: return "Unable to acquire a valid microphone input format."
        }
    }
}

public final class MicrophoneAudioCapture: @unchecked Sendable {
    private var engine = AVAudioEngine()
    private let resampler = AudioResampler()
    private var isRunning = false
    public private(set) var isVoiceProcessingEnabled = false

    public var onSamples16k: (([Float], Float) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public static func requestPermissionIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public func start(enableVoiceProcessing: Bool = false) throws {
        guard !isRunning else { return }

        engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if enableVoiceProcessing {
            // Opt-in only: macOS VoiceProcessingIO ducks all other system audio (YouTube, media, browsers).
            // When explicitly enabled, request the lowest possible ducking level (.min).
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false,
                        duckingLevel: .min
                    )
                }
                isVoiceProcessingEnabled = true
            } catch {
                isVoiceProcessingEnabled = false
            }
        } else {
            // Default: keep hardware voice processing OFF so system/YouTube audio stays at 100% full volume.
            if inputNode.isVoiceProcessingEnabled {
                try? inputNode.setVoiceProcessingEnabled(false)
            }
            isVoiceProcessingEnabled = false
        }

        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MicrophoneCaptureError.invalidInputFormat
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let mono16k = self.resampler.convert(buffer)
            guard !mono16k.isEmpty else { return }
            let level = AudioResampler.normalizedRMSLevel(mono16k)
            self.onSamples16k?(mono16k, level)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    public func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            isVoiceProcessingEnabled = false
        }
        isRunning = false
    }
}
