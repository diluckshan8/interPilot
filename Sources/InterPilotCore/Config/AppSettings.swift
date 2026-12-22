import Foundation

public enum WhisperModelVariant: String, CaseIterable, Codable, Sendable, Identifiable {
    case smallMultilingualQ5_1 = "ggml-small-q5_1.bin"
    case baseEnQ5_1 = "ggml-base.en-q5_1.bin"
    case tinyEnQ5_1 = "ggml-tiny.en-q5_1.bin"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smallMultilingualQ5_1: return "Small Multi-Accent EN (q5_1) — Indian / UK / EU / US"
        case .baseEnQ5_1: return "Base EN (q5_1) — Balanced"
        case .tinyEnQ5_1: return "Tiny EN (q5_1) — Lowest Latency"
        }
    }

    public var approximateSizeMB: Int {
        switch self {
        case .smallMultilingualQ5_1: return 181
        case .baseEnQ5_1: return 57
        case .tinyEnQ5_1: return 31
        }
    }
}

public enum LLMBackendMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case bundledLlamaServer = "bundled"
    case localOllama = "ollama"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bundledLlamaServer: return "Bundled llama-server (Metal)"
        case .localOllama: return "Local Ollama (127.0.0.1:11434)"
        }
    }
}

public enum ScreenCapturePresetMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case display = "display"
    case window = "window"
    case region = "region"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .display: return "Full Display"
        case .window: return "Specific Window"
        case .region: return "Preset Region"
        }
    }
}

/// Top-left normalized coordinates `[0, 1]` relative to the target display.
public struct NormalizedScreenRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let defaultRegion = NormalizedScreenRect(x: 0.05, y: 0.10, width: 0.90, height: 0.80)

    public init(x: Double, y: Double, width: Double, height: Double) {
        let clampedW = min(max(width, 0.05), 1.0)
        let clampedH = min(max(height, 0.05), 1.0)
        let clampedX = min(max(x, 0.0), 1.0 - clampedW)
        let clampedY = min(max(y, 0.0), 1.0 - clampedH)
        self.x = clampedX
        self.y = clampedY
        self.width = clampedW
        self.height = clampedH
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults: UserDefaults

    private enum Keys {
        static let speakerSimilarityThreshold = "speakerSimilarityThreshold"
        static let vadSilenceDurationMs = "vadSilenceDurationMs"
        static let vadSpeechThreshold = "vadSpeechThreshold"
        static let selectedWhisperModel = "selectedWhisperModel"
        static let llmBackendMode = "llmBackendMode"
        static let ollamaEndpoint = "ollamaEndpoint"
        static let ollamaModelName = "ollamaModelName"
        static let overlayOpacity = "overlayOpacity"
        static let defaultMaxTokens = "defaultMaxTokens"
        static let deepDiveMaxTokens = "deepDiveMaxTokens"
        static let temperature = "temperature"
        static let topP = "topP"
        static let maxRecentTurns = "maxRecentTurns"
        static let transcriptExpanded = "transcriptExpanded"
        static let enableHardwareVoiceProcessing = "enableHardwareVoiceProcessing"
        static let didMigrateToSmallMultiAccentV1 = "didMigrateToSmallMultiAccentV1"
        static let didMigrateVoiceThresholdV2 = "didMigrateVoiceThresholdV2"
        static let didMigrateVADSilenceV2 = "didMigrateVADSilenceV2"
        static let screenPresetMode = "screenPresetMode"
        static let presetDisplayID = "presetDisplayID"
        static let presetDisplayName = "presetDisplayName"
        static let presetWindowID = "presetWindowID"
        static let presetWindowAppBundleID = "presetWindowAppBundleID"
        static let presetWindowAppName = "presetWindowAppName"
        static let presetWindowTitle = "presetWindowTitle"
        static let presetRegion = "presetRegion"
    }

    @Published public var speakerSimilarityThreshold: Float {
        didSet {
            let clamped = min(max(speakerSimilarityThreshold, 0.30), 0.85)
            if clamped != speakerSimilarityThreshold { speakerSimilarityThreshold = clamped; return }
            defaults.set(clamped, forKey: Keys.speakerSimilarityThreshold)
        }
    }

    @Published public var vadSilenceDurationMs: Int {
        didSet {
            let clamped = min(max(vadSilenceDurationMs, 300), 1500)
            if clamped != vadSilenceDurationMs { vadSilenceDurationMs = clamped; return }
            defaults.set(clamped, forKey: Keys.vadSilenceDurationMs)
        }
    }

    @Published public var vadSpeechThreshold: Float {
        didSet {
            let clamped = min(max(vadSpeechThreshold, 0.15), 0.85)
            if clamped != vadSpeechThreshold { vadSpeechThreshold = clamped; return }
            defaults.set(clamped, forKey: Keys.vadSpeechThreshold)
        }
    }

    @Published public var selectedWhisperModel: WhisperModelVariant {
        didSet { defaults.set(selectedWhisperModel.rawValue, forKey: Keys.selectedWhisperModel) }
    }

    @Published public var llmBackendMode: LLMBackendMode {
        didSet { defaults.set(llmBackendMode.rawValue, forKey: Keys.llmBackendMode) }
    }

    @Published public var ollamaEndpoint: String {
        didSet { defaults.set(ollamaEndpoint, forKey: Keys.ollamaEndpoint) }
    }

    @Published public var ollamaModelName: String {
        didSet { defaults.set(ollamaModelName, forKey: Keys.ollamaModelName) }
    }

    @Published public var overlayOpacity: Double {
        didSet {
            let clamped = min(max(overlayOpacity, 0.20), 1.00)
            if clamped != overlayOpacity { overlayOpacity = clamped; return }
            defaults.set(clamped, forKey: Keys.overlayOpacity)
        }
    }

    @Published public var defaultMaxTokens: Int {
        didSet { defaults.set(max(80, min(defaultMaxTokens, 600)), forKey: Keys.defaultMaxTokens) }
    }

    @Published public var deepDiveMaxTokens: Int {
        didSet { defaults.set(max(250, min(deepDiveMaxTokens, 1024)), forKey: Keys.deepDiveMaxTokens) }
    }

    @Published public var temperature: Double {
        didSet { defaults.set(max(0.0, min(temperature, 1.0)), forKey: Keys.temperature) }
    }

    @Published public var topP: Double {
        didSet { defaults.set(max(0.1, min(topP, 1.0)), forKey: Keys.topP) }
    }

    @Published public var maxRecentTurns: Int {
        didSet { defaults.set(max(4, min(maxRecentTurns, 16)), forKey: Keys.maxRecentTurns) }
    }

    @Published public var transcriptExpanded: Bool {
        didSet { defaults.set(transcriptExpanded, forKey: Keys.transcriptExpanded) }
    }

    @Published public var enableHardwareVoiceProcessing: Bool {
        didSet { defaults.set(enableHardwareVoiceProcessing, forKey: Keys.enableHardwareVoiceProcessing) }
    }

    @Published public var screenPresetMode: ScreenCapturePresetMode {
        didSet { defaults.set(screenPresetMode.rawValue, forKey: Keys.screenPresetMode) }
    }

    @Published public var presetDisplayID: UInt32 {
        didSet { defaults.set(Int(presetDisplayID), forKey: Keys.presetDisplayID) }
    }

    @Published public var presetDisplayName: String {
        didSet { defaults.set(presetDisplayName, forKey: Keys.presetDisplayName) }
    }

    @Published public var presetWindowID: UInt32 {
        didSet { defaults.set(Int(presetWindowID), forKey: Keys.presetWindowID) }
    }

    @Published public var presetWindowAppBundleID: String {
        didSet { defaults.set(presetWindowAppBundleID, forKey: Keys.presetWindowAppBundleID) }
    }

    @Published public var presetWindowAppName: String {
        didSet { defaults.set(presetWindowAppName, forKey: Keys.presetWindowAppName) }
    }

    @Published public var presetWindowTitle: String {
        didSet { defaults.set(presetWindowTitle, forKey: Keys.presetWindowTitle) }
    }

    @Published public var presetRegion: NormalizedScreenRect {
        didSet {
            if let encoded = try? JSONEncoder().encode(presetRegion) {
                defaults.set(encoded, forKey: Keys.presetRegion)
            }
        }
    }

    public var screenPresetSummary: String {
        switch screenPresetMode {
        case .display:
            return presetDisplayName.isEmpty ? "Main Display" : presetDisplayName
        case .window:
            if !presetWindowAppName.isEmpty && !presetWindowTitle.isEmpty {
                let shortTitle = presetWindowTitle.count > 26
                    ? String(presetWindowTitle.prefix(25)) + "…"
                    : presetWindowTitle
                return "\(presetWindowAppName) — \(shortTitle)"
            }
            if !presetWindowAppName.isEmpty {
                return presetWindowAppName
            }
            return presetDisplayName.isEmpty ? "Main Display" : presetDisplayName
        case .region:
            let wPct = Int((presetRegion.width * 100).rounded())
            let hPct = Int((presetRegion.height * 100).rounded())
            let name = presetDisplayName.isEmpty ? "Display" : presetDisplayName
            return "\(name) (\(wPct)%×\(hPct)%)"
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedThreshold = defaults.object(forKey: Keys.speakerSimilarityThreshold) as? Float
        if defaults == .standard && !defaults.bool(forKey: Keys.didMigrateVoiceThresholdV2) {
            let migrated: Float = (storedThreshold == nil || storedThreshold! <= 0.45) ? 0.58 : storedThreshold!
            self.speakerSimilarityThreshold = migrated
            defaults.set(migrated, forKey: Keys.speakerSimilarityThreshold)
            defaults.set(true, forKey: Keys.didMigrateVoiceThresholdV2)
        } else {
            self.speakerSimilarityThreshold = storedThreshold ?? 0.58
        }
        let storedSilence = defaults.object(forKey: Keys.vadSilenceDurationMs) as? Int
        if defaults == .standard && !defaults.bool(forKey: Keys.didMigrateVADSilenceV2) {
            let migratedSilence = (storedSilence == nil || storedSilence == 600) ? 780 : storedSilence!
            self.vadSilenceDurationMs = migratedSilence
            defaults.set(migratedSilence, forKey: Keys.vadSilenceDurationMs)
            defaults.set(true, forKey: Keys.didMigrateVADSilenceV2)
        } else {
            self.vadSilenceDurationMs = storedSilence ?? 780
        }
        self.vadSpeechThreshold = defaults.object(forKey: Keys.vadSpeechThreshold) as? Float ?? 0.35
        if defaults == .standard && !defaults.bool(forKey: Keys.didMigrateToSmallMultiAccentV1) {
            self.selectedWhisperModel = .smallMultilingualQ5_1
            defaults.set(WhisperModelVariant.smallMultilingualQ5_1.rawValue, forKey: Keys.selectedWhisperModel)
            defaults.set(true, forKey: Keys.didMigrateToSmallMultiAccentV1)
        } else if let rawModel = defaults.string(forKey: Keys.selectedWhisperModel),
                  let parsed = WhisperModelVariant(rawValue: rawModel) {
            self.selectedWhisperModel = parsed
        } else {
            self.selectedWhisperModel = .smallMultilingualQ5_1
        }
        if let rawBackend = defaults.string(forKey: Keys.llmBackendMode),
           let parsed = LLMBackendMode(rawValue: rawBackend) {
            self.llmBackendMode = parsed
        } else {
            self.llmBackendMode = .bundledLlamaServer
        }
        self.ollamaEndpoint = defaults.string(forKey: Keys.ollamaEndpoint) ?? "http://127.0.0.1:11434"
        self.ollamaModelName = defaults.string(forKey: Keys.ollamaModelName) ?? "qwen2.5-coder:1.5b"
        self.overlayOpacity = defaults.object(forKey: Keys.overlayOpacity) as? Double ?? 0.92
        self.defaultMaxTokens = defaults.object(forKey: Keys.defaultMaxTokens) as? Int ?? 220
        self.deepDiveMaxTokens = defaults.object(forKey: Keys.deepDiveMaxTokens) as? Int ?? 520
        self.temperature = defaults.object(forKey: Keys.temperature) as? Double ?? 0.2
        self.topP = defaults.object(forKey: Keys.topP) as? Double ?? 0.9
        self.maxRecentTurns = defaults.object(forKey: Keys.maxRecentTurns) as? Int ?? 10
        self.transcriptExpanded = defaults.object(forKey: Keys.transcriptExpanded) as? Bool ?? true
        self.enableHardwareVoiceProcessing = defaults.object(forKey: Keys.enableHardwareVoiceProcessing) as? Bool ?? false
        if let rawPresetMode = defaults.string(forKey: Keys.screenPresetMode),
           let parsedPresetMode = ScreenCapturePresetMode(rawValue: rawPresetMode) {
            self.screenPresetMode = parsedPresetMode
        } else {
            self.screenPresetMode = .display
        }
        self.presetDisplayID = UInt32(max(0, defaults.integer(forKey: Keys.presetDisplayID)))
        self.presetDisplayName = defaults.string(forKey: Keys.presetDisplayName) ?? "Main Display"
        self.presetWindowID = UInt32(max(0, defaults.integer(forKey: Keys.presetWindowID)))
        self.presetWindowAppBundleID = defaults.string(forKey: Keys.presetWindowAppBundleID) ?? ""
        self.presetWindowAppName = defaults.string(forKey: Keys.presetWindowAppName) ?? ""
        self.presetWindowTitle = defaults.string(forKey: Keys.presetWindowTitle) ?? ""
        if let data = defaults.data(forKey: Keys.presetRegion),
           let decoded = try? JSONDecoder().decode(NormalizedScreenRect.self, from: data) {
            self.presetRegion = NormalizedScreenRect(
                x: decoded.x,
                y: decoded.y,
                width: decoded.width,
                height: decoded.height
            )
        } else {
            self.presetRegion = .defaultRegion
        }
    }
}
