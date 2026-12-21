import Foundation

public enum ModelPaths {
    public static let appName = "interPilot"
    public static let qwenModelFilename = "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf"
    public static let sileroVADFilename = "silero_vad.onnx"
    public static let speakerModelFilename = "wespeaker_en_voxceleb_CAM++.onnx"
    public static let llamaServerFilename = "llama-server"

    public static func appSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent(appName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func voiceprintURL() -> URL {
        appSupportDirectory().appendingPathComponent("voiceprint.bin", isDirectory: false)
    }

    public static func bundledModelsDirectory() -> URL? {
        if let res = Bundle.main.resourceURL {
            let modelsDir = res.appendingPathComponent("Models", isDirectory: true)
            if FileManager.default.fileExists(atPath: modelsDir.path) {
                return modelsDir
            }
        }
        return nil
    }

    /// Walks up from cwd / bundle path / source file path to locate Vendor/ during development & tests.
    public static func developmentVendorDirectory() -> URL? {
        let fm = FileManager.default
        let candidates: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Vendor", isDirectory: true),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Vendor", isDirectory: true),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Config
                .deletingLastPathComponent() // InterPilotCore
                .deletingLastPathComponent() // Sources
                .deletingLastPathComponent() // repo root
                .appendingPathComponent("Vendor", isDirectory: true)
        ]
        for candidate in candidates {
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    public static func resolveModelFile(named filename: String) -> URL? {
        let fm = FileManager.default
        if let bundled = bundledModelsDirectory()?.appendingPathComponent(filename),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        if let devVendor = developmentVendorDirectory()?
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(filename),
           fm.fileExists(atPath: devVendor.path) {
            return devVendor
        }
        return nil
    }

    public static func resolveSileroVADModel() -> URL? {
        resolveModelFile(named: sileroVADFilename)
    }

    public static func resolveSpeakerModel() -> URL? {
        resolveModelFile(named: speakerModelFilename)
    }

    public static func resolveWhisperModel(_ variant: WhisperModelVariant) -> URL? {
        resolveModelFile(named: variant.rawValue)
    }

    public static func resolveQwenModel() -> URL? {
        resolveModelFile(named: qwenModelFilename)
    }

    public static func resolveLlamaServerBinary() -> URL? {
        let fm = FileManager.default
        if let bundled = bundledModelsDirectory()?.appendingPathComponent(llamaServerFilename),
           fm.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        if let dev = developmentVendorDirectory()?
            .appendingPathComponent("llama", isDirectory: true)
            .appendingPathComponent(llamaServerFilename),
           fm.isExecutableFile(atPath: dev.path) {
            return dev
        }
        return nil
    }
}
