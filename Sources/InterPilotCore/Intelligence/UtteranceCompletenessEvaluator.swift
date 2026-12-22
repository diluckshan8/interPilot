import Foundation

public enum UtteranceCompleteness: Sendable, Equatable {
    case complete
    case incomplete(reason: String, recommendedHoldSeconds: TimeInterval)
}

/// Detects whether a finalized VAD speech chunk from the interviewer sounds syntactically
/// unfinished (trailing preposition/conjunction, scenario setup with no actual question yet,
/// or short lead-in fragment) so the app waits briefly for the rest of the question before
/// triggering an answer.
public enum UtteranceCompletenessEvaluator {
    private static let trailingIncompleteWords: Set<String> = [
        "and", "or", "but", "because", "so", "if", "when", "where", "while", "whereas",
        "although", "though", "unless", "until", "since", "that", "which", "who",
        "the", "a", "an", "my", "your", "our", "their", "this", "these", "those",
        "between", "among", "with", "without", "to", "for", "in", "on", "of", "from",
        "by", "about", "into", "onto", "over", "under", "through", "across", "during",
        "before", "after", "like", "as", "than", "then", "vs", "versus", "using",
        "via", "is", "are", "was", "were", "be", "been", "being", "can", "could",
        "will", "would", "should", "shall", "may", "might", "do", "does", "did",
        "have", "has", "had"
    ]

    private static let trailingIncompletePhrases: [String] = [
        "such as", "for example", "for instance", "compared to", "compared with",
        "instead of", "difference between", "differences between", "in terms of",
        "in case of", "as well as", "rather than", "kind of", "type of", "sort of",
        "based on", "depends on", "when it comes to", "talk about", "tell me about",
        "walk me through", "let me know", "what about", "how about"
    ]

    private static let premiseSetupPrefixes: [String] = [
        "suppose ", "suppose,", "imagine ", "imagine,", "let's say", "lets say",
        "assume ", "assuming ", "consider a ", "consider an ", "consider the ",
        "we have a ", "we have an ", "you have a ", "you have an ",
        "in a system ", "in a scenario ", "in our system ", "given a ", "given an "
    ]

    private static let questionClauseCues: [String] = [
        "what ", "how ", "why ", "when ", "where ", "which ", "who ",
        "explain ", "describe ", "compare ", "design ", "architect ", "implement ",
        "write ", "build ", "optimize ", "optimise ", "handle ", "scale ", "solve ",
        "prevent ", "avoid ", "mitigate ", "debug ", "fix ", "refactor ",
        "can you ", "could you ", "would you ", "do you ", "walk me through ",
        "tell me "
    ]

    private static let shortLeadInPrefixes: [String] = [
        "can you explain", "could you explain", "tell me about", "walk me through",
        "explain the", "what is the", "what are the", "how does the", "how do you",
        "how would you", "why do we", "why would you", "what happens when",
        "what happens if", "difference between", "compare between", "let us say",
        "lets say", "for example"
    ]

    public static func evaluate(_ text: String) -> UtteranceCompleteness {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .complete }

        let endsWithQuestionMark = trimmed.hasSuffix("?")
        let normalized = QuestionDetector.normalize(trimmed)
        let words = normalized.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return .complete }

        // 1. Dangling connector, preposition, article, auxiliary verb, or incomplete phrase
        if !endsWithQuestionMark {
            if let lastWord = words.last, trailingIncompleteWords.contains(lastWord) {
                return .incomplete(reason: "Trailing word '\(lastWord)'", recommendedHoldSeconds: 2.2)
            }
            for phrase in trailingIncompletePhrases {
                if normalized.hasSuffix(phrase) {
                    return .incomplete(reason: "Trailing phrase '\(phrase)'", recommendedHoldSeconds: 2.2)
                }
            }
        }

        // 2. Short lead-in fragment without an actual topic or question mark
        if !endsWithQuestionMark && words.count <= 4 {
            if shortLeadInPrefixes.contains(where: { normalized.hasPrefix($0) || normalized == $0 }) {
                return .incomplete(reason: "Short lead-in fragment", recommendedHoldSeconds: 2.0)
            }
        }

        // 3. Scenario / premise setup clause lacking an actual question yet
        let lower = trimmed.lowercased()
        let startsWithPremise = premiseSetupPrefixes.contains { prefix in
            lower.hasPrefix(prefix) || normalized.hasPrefix(QuestionDetector.normalize(prefix))
        }
        if startsWithPremise && !endsWithQuestionMark {
            let containsQuestionClause = questionClauseCues.contains { cue in
                normalized.contains(" " + cue) || lower.contains(" " + cue)
            }
            if !containsQuestionClause {
                return .incomplete(reason: "Premise setup without question clause", recommendedHoldSeconds: 2.4)
            }
        }

        // 4. Trailing ellipsis or open comma/dash/colon
        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") || trimmed.hasSuffix(",") || trimmed.hasSuffix(":") || trimmed.hasSuffix("-") {
            return .incomplete(reason: "Open trailing punctuation", recommendedHoldSeconds: 2.0)
        }

        return .complete
    }
}
