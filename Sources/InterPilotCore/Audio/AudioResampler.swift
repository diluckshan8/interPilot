import Accelerate
import AVFoundation
import CoreMedia
import Foundation

public final class AudioResampler: @unchecked Sendable {
    public static let targetSampleRate: Double = 16_000
    public static let targetFormat: AVAudioFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var lastInputFormat: AVAudioFormat?

    public init() {}

    public func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard buffer.frameLength > 0 else { return [] }

        let inputFormat = buffer.format
        if inputFormat.sampleRate == Self.targetSampleRate,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           let channelData = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channelData, count: Int(buffer.frameLength)))
        }

        lock.lock()
        defer { lock.unlock() }

        if converter == nil || lastInputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: Self.targetFormat)
            lastInputFormat = inputFormat
        }
        guard let converter else { return [] }

        let ratio = Self.targetSampleRate / max(1.0, inputFormat.sampleRate)
        let outCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: Self.targetFormat, frameCapacity: outCapacity) else {
            return []
        }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard error == nil, (status == .haveData || status == .inputRanDry || status == .endOfStream),
              outBuffer.frameLength > 0,
              let channelData = outBuffer.floatChannelData?[0] else {
            return []
        }

        return Array(UnsafeBufferPointer(start: channelData, count: Int(outBuffer.frameLength)))
    }

    public func convert(sampleBuffer: CMSampleBuffer) -> [Float] {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return []
        }
        var asbd = asbdPtr.pointee
        guard let inputFormat = AVAudioFormat(streamDescription: &asbd) else {
            return []
        }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            return []
        }
        pcmBuffer.frameLength = frameCount

        var status = noErr
        let mutableAudioBufferList = pcmBuffer.mutableAudioBufferList
        status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: mutableAudioBufferList
        )
        guard status == noErr else { return [] }
        return convert(pcmBuffer)
    }

    public func convert(audioBufferList: UnsafePointer<AudioBufferList>, format: AVAudioFormat) -> [Float] {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        guard let first = buffers.first, first.mData != nil, first.mDataByteSize > 0 else {
            return []
        }

        let bytesPerFrame = max(1, Int(format.streamDescription.pointee.mBytesPerFrame))
        let frameCount = AVAudioFrameCount(Int(first.mDataByteSize) / bytesPerFrame)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return []
        }
        pcmBuffer.frameLength = frameCount

        let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let copyCount = min(buffers.count, dstList.count)
        for i in 0..<copyCount {
            if let srcData = buffers[i].mData, let dstData = dstList[i].mData {
                let bytes = min(Int(buffers[i].mDataByteSize), Int(dstList[i].mDataByteSize))
                memcpy(dstData, srcData, bytes)
            }
        }
        return convert(pcmBuffer)
    }

    /// Computes raw linear RMS amplitude via Accelerate/vDSP.
    public static func rawRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
        return rms
    }

    /// Computes normalized RMS meter level in [0.0, 1.0] mapped across -55 dBFS to -6 dBFS.
    public static func normalizedRMSLevel(_ samples: [Float]) -> Float {
        let rms = rawRMS(samples)
        guard rms > 1e-6 else { return 0 }
        let db = 20.0 * log10(rms)
        let normalized = (db + 55.0) / 49.0
        return max(0.0, min(1.0, normalized))
    }
}
