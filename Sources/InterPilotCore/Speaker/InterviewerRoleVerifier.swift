import Foundation

public enum UtteranceLinguisticProfile: Sendable, Equatable {
    case strongInterviewerQuestion(reason: String)
    case candidateAnswerNarrative(reason: String)
    case neutralUtterance
}

/// Classifies transcript linguistics to reinforce voiceprint speaker verification:
/// distinguishes genuine interviewer questions directed at the candidate from first-person
/// candidate answer narratives (such as a mock candidate speaking in a YouTube video).
public enum InterviewerRoleVerifier {
    private static let candidateAnswerMarkers: [String] = [
        "in my project", "in my current", "in my previous", "in our project",
        "in our system", "in our application", "i have worked", "i worked on",
        "i have used", "we have used", "we are using", "i implemented",
        "we implemented", "i have around", "years of experience",
        "yeah so basically", "so basically in", "thank you for asking",
        "first i will", "the main difference is that"
    ]

    private static let strongInterviewerPrompts: [String] = [
        "can you explain", "could you explain", "can you tell me", "could you tell me",
        "tell me about", "walk me through", "walk us through",
        "how do you", "how would you", "how did you",
        "why did you", "why would you", "what is your",
        "in your project", "in your experience",
        "have you worked", "have you used",
        "suppose you", "imagine you",
        "what is the difference", "what's the difference", "explain the difference",
        "what happens when", "what happens if",
        "when would you use", "why do we use",
        "how does ", "design a ", "write a query", "write a program", "implement a "
    ]

    private static let trailingClarificationMarkers: [String] = [
        ", right?", ", correct?", " right?", " correct?", "just to clarify"
    ]

    private static let interrogativeStarts: [String] = [
        "what ", "how ", "why ", "explain ", "compare ", "design "
    ]

    public static func analyze(_ text: String) -> UtteranceLinguisticProfile {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .neutralUtterance }

        let lower = trimmed.lowercased()
        let normalized = QuestionDetector.normalize(trimmed)
        let wordCount = normalized.split(separator: " ").count
        let endsWithClarification = trailingClarificationMarkers.contains { lower.hasSuffix($0) || lower.contains("just to clarify") }

        // 1. First-person candidate experience/solution monologue (unless it's a trailing clarification check)
        if !endsWithClarification, candidateAnswerMarkers.contains(where: { lower.contains($0) }) {
            return .candidateAnswerNarrative(reason: "First-person candidate answer framing")
        }

        // 2. Long declarative explanation with no question mark and no interviewer prompt
        if wordCount > 38,
           !trimmed.contains("?"),
           !strongInterviewerPrompts.contains(where: { lower.hasPrefix($0) || normalized.hasPrefix(QuestionDetector.normalize($0)) }) {
            return .candidateAnswerNarrative(reason: "Long declarative explanation without question")
        }

        // 3. Strong technical interviewer prompt directed at the candidate
        if strongInterviewerPrompts.contains(where: { lower.contains($0) || normalized.contains(QuestionDetector.normalize($0)) }) {
            return .strongInterviewerQuestion(reason: "Technical interviewer prompt")
        }

        if trimmed.contains("?"),
           QuestionDetector.hasTechnicalKeyword(normalized),
           wordCount <= 36 {
            return .strongInterviewerQuestion(reason: "Technical interviewer question")
        }

        if QuestionDetector().evaluate(text: trimmed, skipNarrativeCheck: true).shouldTrigger,
           (trimmed.contains("?") || interrogativeStarts.contains(where: { normalized.hasPrefix($0) })) {
            return .strongInterviewerQuestion(reason: "Interrogative technical prompt")
        }

        return .neutralUtterance
    }
}
