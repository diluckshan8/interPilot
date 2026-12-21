import Foundation

public enum AudioStreamSource: String, Sendable, Equatable, Codable {
    case microphone = "mic"
    case systemAudio = "system"
}

public enum SpeakerRole: String, Sendable, Codable, Equatable {
    case candidate = "Candidate"
    case interviewer = "Interviewer"
}

public struct SpeakerRouteDecision: Sendable, Equatable {
    public let role: SpeakerRole
    public let similarityScore: Float?
    public let shouldAppendToMemory: Bool
    public let shouldTriggerLLM: Bool
    public let reason: String

    public init(
        role: SpeakerRole,
        similarityScore: Float?,
        shouldAppendToMemory: Bool,
        shouldTriggerLLM: Bool,
        reason: String
    ) {
        self.role = role
        self.similarityScore = similarityScore
        self.shouldAppendToMemory = shouldAppendToMemory
        self.shouldTriggerLLM = shouldTriggerLLM
        self.reason = reason
    }
}

public enum SpeakerRouter {
    /// Deterministic routing rule:
    /// - Microphone audio ALWAYS labels as [Candidate] and NEVER triggers LLM generation.
    /// - System audio matching Candidate voiceprint (>= threshold) labels as [Candidate] and NEVER triggers LLM.
    /// - System audio NOT matching Candidate voiceprint (< threshold) labels as [Interviewer] and may trigger LLM.
    public static func route(
        source: AudioStreamSource,
        similarityScore: Float?,
        threshold: Float,
        recentMicActivityOverlap: Bool = false
    ) -> SpeakerRouteDecision {
        if source == .microphone {
            return SpeakerRouteDecision(
                role: .candidate,
                similarityScore: similarityScore,
                shouldAppendToMemory: true,
                shouldTriggerLLM: false,
                reason: "Microphone stream always attributed to candidate"
            )
        }

        if let score = similarityScore, score >= threshold {
            return SpeakerRouteDecision(
                role: .candidate,
                similarityScore: score,
                shouldAppendToMemory: true,
                shouldTriggerLLM: false,
                reason: String(format: "System audio matched candidate voiceprint (%.2f >= %.2f)", score, threshold)
            )
        }

        // If candidate mic is actively speaking simultaneously and similarity is borderline (> threshold - 0.08),
        // suppress bleed false triggers while keeping transcript in memory.
        if recentMicActivityOverlap, let score = similarityScore, score >= (threshold - 0.08) {
            return SpeakerRouteDecision(
                role: .candidate,
                similarityScore: score,
                shouldAppendToMemory: true,
                shouldTriggerLLM: false,
                reason: String(format: "Concurrent mic activity with borderline match (%.2f)", score)
            )
        }

        return SpeakerRouteDecision(
            role: .interviewer,
            similarityScore: similarityScore,
            shouldAppendToMemory: true,
            shouldTriggerLLM: true,
            reason: similarityScore.map {
                String(format: "System audio below voiceprint threshold (%.2f < %.2f)", $0, threshold)
            } ?? "System audio with no enrolled voiceprint"
        )
    }
}
