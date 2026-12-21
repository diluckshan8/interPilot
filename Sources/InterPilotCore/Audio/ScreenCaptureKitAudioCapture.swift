import CoreMedia
import Foundation
import ScreenCaptureKit

public enum ScreenCaptureAudioError: Error, LocalizedError {
    case noDisplayFound
    case failedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplayFound: return "ScreenCaptureKit could not find an active display for audio-only capture."
        case .failedToStart(let msg): return "ScreenCaptureKit audio capture failed: \(msg)"
        }
    }
}

public final class ScreenCaptureKitAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "com.local.interPilot.sckAudio", qos: .userInteractive)
    private let resampler = AudioResampler()

    public var onSamples16k: (([Float], Float) -> Void)?

    public override init() {
        super.init()
    }

    public func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw ScreenCaptureAudioError.noDisplayFound
        }

        let currentBundleID = Bundle.main.bundleIdentifier
        let excludedApps = content.applications.filter { app in
            if let currentBundleID, app.bundleIdentifier == currentBundleID {
                return true
            }
            return app.processID == ProcessInfo.processInfo.processIdentifier
        }

        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        // Minimal video footprint since we only consume audio output
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 60, timescale: 1)
        config.queueDepth = 3

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        do {
            try await scStream.startCapture()
            stream = scStream
        } catch {
            throw ScreenCaptureAudioError.failedToStart(error.localizedDescription)
        }
    }

    public func stop() async {
        guard let active = stream else { return }
        stream = nil
        try? await active.stopCapture()
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .audio, sampleBuffer.isValid else { return }
        let samples = resampler.convert(sampleBuffer: sampleBuffer)
        guard !samples.isEmpty else { return }
        let level = AudioResampler.normalizedRMSLevel(samples)
        onSamples16k?(samples, level)
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        self.stream = nil
    }
}
