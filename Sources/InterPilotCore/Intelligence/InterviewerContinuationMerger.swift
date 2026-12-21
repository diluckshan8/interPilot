import Foundation

public enum ContinuationDecision: Sendable, Equatable {
    case mergeIntoActiveCard(combinedQuestion: String, updatedParts: [String], addedFactsCount: Int)
    case handleAsStandaloneUtterance
}

/// Detects when an interviewer adds extra facts, constraints, scale figures, or sub-questions
/// shortly after asking an initial question (before the candidate starts answering), merging them
/// into one complete prompt so the assistant reloads and answers the entire set together.
public enum InterviewerContinuationMerger {
    public static let maxContinuationGapSeconds: TimeInterval = 25.0
    public static let maxMergedParts: Int = 5

    private static let topicSwitchPrefixes: [String] = [
        "next question", "moving on", "let's move on", "lets move on",
        "let's switch gears", "lets switch gears", "switching gears",
        "different topic", "changing topics", "another question",
        "new question", "second question", "third question"
    ]

    private static let continuationMarkers: [String] = [
        "assume", "assuming", "suppose", "given", "with ", "without ",
        "where ", "when ", "also", "and ", "but ", "plus ",
        "specifically", "especially", "for example", "let's say", "lets say",
        "consider", "considering", "keep in mind", "note that", "remember",
        "what if", "if ", "in case", "under ", "using ",
        "at scale", "per second", "per minute", "rps", "qps",
        "multi region", "multi-region", "read heavy", "write heavy"
    ]

    public static func evaluate(
        newUtterance: String,
        existingParts: [String],
        timeSinceLastInterviewerPart: TimeInterval,
        hasCandidateAnsweredSinceTopCard: Bool,
        similarityThreshold: Double = 0.85
    ) -> ContinuationDecision {
        guard !existingParts.isEmpty,
              !hasCandidateAnsweredSinceTopCard,
              timeSinceLastInterviewerPart <= maxContinuationGapSeconds,
              existingParts.count < maxMergedParts else {
            return .handleAsStandaloneUtterance
        }

        let trimmed = newUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = QuestionDetector.normalize(trimmed)
        guard !normalized.isEmpty,
              !QuestionDetector.isPureBackchannel(normalized) else {
            return .handleAsStandaloneUtterance
        }

        let lower = trimmed.lowercased()
        if topicSwitchPrefixes.contains(where: { lower.hasPrefix($0) || normalized.hasPrefix(QuestionDetector.normalize($0)) }) {
            return .handleAsStandaloneUtterance
        }

        // Duplicate suppression: let QuestionDetector ignore repeated/stuttered audio without reloading
        if let lastPart = existingParts.last {
            if QuestionDetector.normalizedSimilarity(normalized, QuestionDetector.normalize(lastPart)) > similarityThreshold {
                return .handleAsStandaloneUtterance
            }
        }
        let existingCombined = joinParts(existingParts)
        if QuestionDetector.normalizedSimilarity(normalized, QuestionDetector.normalize(existingCombined)) > similarityThreshold {
            return .handleAsStandaloneUtterance
        }

        let wordCount = normalized.split(separator: " ").count
        guard wordCount >= 3 else {
            return .handleAsStandaloneUtterance
        }

        let hasMarker = continuationMarkers.contains { marker in
            lower.hasPrefix(marker) || lower.contains(" " + marker)
        }
        let hasDigit = trimmed.rangeOfCharacter(from: .decimalDigits) != nil
        let hasTech = QuestionDetector.hasTechnicalKeyword(normalized)
        let isQuestion = QuestionDetector().evaluate(text: trimmed).shouldTrigger

        if hasMarker || hasDigit || hasTech || isQuestion {
            var updated = existingParts
            updated.append(trimmed)
            let combined = joinParts(updated)
            return .mergeIntoActiveCard(
                combinedQuestion: combined,
                updatedParts: updated,
                addedFactsCount: updated.count - 1
            )
        }

        return .handleAsStandaloneUtterance
    }

    public static func joinParts(_ parts: [String]) -> String {
        let cleanedParts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedParts.isEmpty else { return "" }

        var output: [String] = []
        output.reserveCapacity(cleanedParts.count)

        for (index, part) in cleanedParts.enumerated() {
            var formatted = part.prefix(1).uppercased() + part.dropFirst()
            if index < cleanedParts.count - 1 {
                if let last = formatted.last, last != "." && last != "?" && last != "!" {
                    formatted.append(".")
                }
            }
            output.append(formatted)
        }
        return output.joined(separator: " ")
    }
}
