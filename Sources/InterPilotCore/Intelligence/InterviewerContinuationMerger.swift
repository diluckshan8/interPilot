import Foundation

public enum ContinuationDecision: Sendable, Equatable {
    case mergeIntoActiveCard(combinedQuestion: String, updatedParts: [String], addedFactsCount: Int)
    case handleAsStandaloneUtterance
}

/// Detects when an interviewer adds extra facts, constraints, scale figures, or sub-questions
/// shortly after asking an initial question (before the candidate starts answering), merging them
/// into one complete prompt so the assistant reloads and answers the entire set together.
public enum InterviewerContinuationMerger {
    public static let maxContinuationGapSeconds: TimeInterval = 18.0
    public static let maxMergedParts: Int = 5

    private static let contextualResolutionCues: [String] = [
        "this issue", "that issue", "this problem", "that problem",
        "this bottleneck", "the bottleneck", "this scenario",
        "fix this", "resolve this", "solve this", "optimize this", "optimise this",
        "handle this", "prevent this", "debug this", "troubleshoot this",
        "fix it", "resolve it", "optimize it", "optimise it", "solve it"
    ]

    private static let standaloneNewQuestionPrefixes: [String] = [
        "what is ", "what are ", "what does ", "what's ",
        "how does ", "how do ", "how is ", "how are ",
        "why is ", "why are ", "why do ", "why does ",
        "explain ", "describe ", "tell me ", "walk me through ",
        "difference between ", "differences between ", "compare ",
        "define ", "can you explain ", "could you explain ",
        "can you tell me ", "could you tell me "
    ]

    private static let continuationMarkers: [String] = [
        "assume", "assuming", "suppose", "given", "with ", "without ",
        "where ", "when ", "also", "and ", "but ", "plus ",
        "specifically", "especially", "for example", "let's say", "lets say",
        "consider", "considering", "keep in mind", "keep ", "note that", "remember",
        "what if", "if ", "in case", "under ", "using ",
        "at scale", "per second", "per minute", "rps", "qps",
        "multi region", "multi-region", "read heavy", "write heavy"
    ]

    public static func evaluate(
        newUtterance: String,
        existingParts: [String],
        timeSinceLastInterviewerPart: TimeInterval,
        hasCandidateAnsweredSinceTopCard: Bool,
        similarityThreshold: Double = 0.85,
        isSameInterviewer: Bool = true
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
        if TopicRelevanceFilter.detectTopicTransition(trimmed).isTransition {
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

        let hasLeadingMarker = continuationMarkers.contains { marker in
            lower.hasPrefix(marker)
        }
        let hasInlineMarker = continuationMarkers.contains { marker in
            lower.contains(" " + marker)
        }
        let hasDigit = trimmed.rangeOfCharacter(from: .decimalDigits) != nil
        let hasBackRef = TopicRelevanceFilter.hasBackReference(trimmed)
        let existingSubjects = TopicRelevanceFilter.extractSpecificSubjectTokens(existingCombined)
        let newSubjects = TopicRelevanceFilter.extractSpecificSubjectTokens(trimmed)
        let sharesSubject = !existingSubjects.isEmpty && !newSubjects.isDisjoint(with: existingSubjects)

        let looksLikeStandaloneNewQuestion = standaloneNewQuestionPrefixes.contains { prefix in
            lower.hasPrefix(prefix) || normalized.hasPrefix(QuestionDetector.normalize(prefix))
        }

        // Refuse to merge a standalone new question on an unrelated topic into the previous card.
        if looksLikeStandaloneNewQuestion && !hasLeadingMarker && !hasBackRef && !sharesSubject {
            return .handleAsStandaloneUtterance
        }

        let hasContextualResolution = isSameInterviewer && contextualResolutionCues.contains { lower.contains($0) }
        let isConstraintScale = hasDigit && !looksLikeStandaloneNewQuestion
        let isSameTopicModifier = (sharesSubject || hasBackRef) && (hasLeadingMarker || hasInlineMarker)

        if !isSameInterviewer {
            let allowsCrossSpeakerMerge =
                (isConstraintScale && !trimmed.contains("?") && !looksLikeStandaloneNewQuestion)
                || (sharesSubject && (hasLeadingMarker || isConstraintScale) && !looksLikeStandaloneNewQuestion)
            if !allowsCrossSpeakerMerge {
                return .handleAsStandaloneUtterance
            }
        }

        if hasLeadingMarker || hasInlineMarker || isConstraintScale || isSameTopicModifier || hasContextualResolution {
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

        var output = ""
        for (index, part) in cleanedParts.enumerated() {
            if index == 0 {
                output = part.prefix(1).uppercased() + part.dropFirst()
            } else {
                let prevPart = cleanedParts[index - 1]
                let prevWasIncomplete: Bool
                if case .incomplete = UtteranceCompletenessEvaluator.evaluate(prevPart) {
                    prevWasIncomplete = true
                } else {
                    prevWasIncomplete = false
                }
                if prevWasIncomplete {
                    output += " " + part
                } else {
                    if let last = output.last, last != "." && last != "?" && last != "!" {
                        output.append(".")
                    }
                    let nextFormatted = part.prefix(1).uppercased() + part.dropFirst()
                    output += " " + nextFormatted
                }
            }
        }
        return output
    }
}
