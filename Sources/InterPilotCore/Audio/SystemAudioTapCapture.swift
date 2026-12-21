import AVFoundation
import CoreAudio
import Foundation

public enum SystemAudioTapError: Error, LocalizedError {
    case unsupportedOS
    case createTapFailed(OSStatus)
    case createAggregateDeviceFailed(OSStatus)
    case streamFormatFailed(OSStatus)
    case createIOProcFailed(OSStatus)
    case startFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS: return "Core Audio Process Taps require macOS 14.2 or later."
        case .createTapFailed(let s): return "AudioHardwareCreateProcessTap failed with OSStatus \(s)."
        case .createAggregateDeviceFailed(let s): return "AudioHardwareCreateAggregateDevice failed with OSStatus \(s)."
        case .streamFormatFailed(let s): return "Unable to query aggregate tap stream format (OSStatus \(s))."
        case .createIOProcFailed(let s): return "AudioDeviceCreateIOProcIDWithBlock failed with OSStatus \(s)."
        case .startFailed(let s): return "AudioDeviceStart failed with OSStatus \(s)."
        }
    }
}

@available(macOS 14.2, *)
public final class SystemAudioTapCapture: @unchecked Sendable {
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "com.local.interPilot.systemTapIO", qos: .userInteractive)
    private let resampler = AudioResampler()
    private var isRunning = false

    public var onSamples16k: (([Float], Float) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func start() throws {
        guard !isRunning else { return }

        var excludedProcesses: [AudioObjectID] = []
        if let selfProcessObject = Self.translatePIDToProcessObject(ProcessInfo.processInfo.processIdentifier) {
            excludedProcesses.append(selfProcessObject)
        }

        let tapUUID = UUID()
        let tapDescription = CATapDescription(monoGlobalTapButExcludeProcesses: excludedProcesses)
        tapDescription.uuid = tapUUID
        tapDescription.name = "interPilot System Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted

        var createdTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw SystemAudioTapError.createTapFailed(tapStatus)
        }
        tapID = createdTapID

        let aggregateUID = "com.local.interPilot.aggregate.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "interPilot Tap Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var createdAggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &createdAggregateID)
        guard aggStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
            stop()
            throw SystemAudioTapError.createAggregateDeviceFailed(aggStatus)
        }
        aggregateDeviceID = createdAggregateID

        let streamFormat = try Self.queryInputStreamFormat(deviceID: aggregateDeviceID)

        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProcID, aggregateDeviceID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let mono16k = self.resampler.convert(audioBufferList: inInputData, format: streamFormat)
            guard !mono16k.isEmpty else { return }
            let level = AudioResampler.normalizedRMSLevel(mono16k)
            self.onSamples16k?(mono16k, level)
        }
        guard procStatus == noErr, let createdProcID else {
            stop()
            throw SystemAudioTapError.createIOProcFailed(procStatus)
        }
        ioProcID = createdProcID

        let startStatus = AudioDeviceStart(aggregateDeviceID, createdProcID)
        guard startStatus == noErr else {
            stop()
            throw SystemAudioTapError.startFailed(startStatus)
        }

        isRunning = true
    }

    public func stop() {
        if let proc = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            if isRunning {
                AudioDeviceStop(aggregateDeviceID, proc)
            }
            AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
        }
        ioProcID = nil
        isRunning = false

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private static func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processID = pid
        var processObject = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &processID,
            &dataSize,
            &processObject
        )
        guard status == noErr, processObject != kAudioObjectUnknown else {
            return nil
        }
        return processObject
    }

    private static func queryInputStreamFormat(deviceID: AudioObjectID) throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            throw SystemAudioTapError.streamFormatFailed(status)
        }
        return format
    }
}
