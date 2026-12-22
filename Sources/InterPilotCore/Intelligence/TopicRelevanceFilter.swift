import Foundation

/// Prevents unrelated previous questions/answers from bleeding into the current LLM prompt
/// (especially critical for compact 1.5B models).
public enum TopicRelevanceFilter {
    private static let stopwords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "have", "has", "was", "were",
        "are", "you", "your", "about", "into", "when", "what", "how", "why", "where",
        "which", "would", "could", "should", "can", "will", "just", "like", "then", "also",
        "more", "some", "very", "well", "really", "actually", "basically", "think", "know",
        "mean", "used", "using", "use", "make", "makes", "does", "done", "been", "being",
        "explain", "describe", "compare", "tell", "walk", "through", "give", "between",
        "versus", "differ", "different", "they", "them", "their", "there", "these", "those",
        "both", "each", "many", "much", "any", "all", "one", "two", "its", "not", "but",
        "our", "his", "her", "who", "did", "had", "here", "say", "let", "suppose", "imagine",
        "assume", "please", "kindly", "specifically", "currently", "under", "over", "without",
        "within", "across", "during", "before", "after", "only", "still", "same"
    ]

    /// Broad umbrella platform/generic engineering words that should NOT falsely tie two
    /// unrelated questions together (e.g. "HashMap in Java" vs "ACID properties in SQL").
    private static let broadUmbrellaWords: Set<String> = [
        "java", "python", "sql", "aws", "react", "reactjs", "spring", "springboot", "boot",
        "microservice", "microservices", "distributed", "system", "systems", "service", "services",
        "application", "app", "code", "coding", "database", "data", "server", "client", "api",
        "web", "cloud", "question", "interview", "project", "production", "architecture",
        "pattern", "design", "approach", "method", "function", "class", "object", "value",
        "type", "time", "performance", "scale", "scaling", "work", "works", "working",
        "difference", "differences", "advantage", "advantages", "tradeoff", "tradeoffs",
        "trade", "offs", "example", "issue", "problem", "handle", "handling", "ensure",
        "avoid", "prevent", "optimize", "optimise", "improve", "manage", "build", "create",
        "write", "implement", "best", "practice", "practices", "way", "ways", "feature",
        "features", "concept", "internal", "internally", "property", "properties"
    ]

    private static let anaphoricPronouns: Set<String> = [
        "it", "its", "that", "this", "those", "these", "they", "them", "their", "there",
        "same", "instead", "otherwise", "former", "latter", "above", "earlier", "previous"
    ]

    private static let ellipticalFollowUpOpeners: [String] = [
        "and ", "also ", "but ", "so ", "what if", "what about", "how about",
        "why is that", "how is that", "how so", "why so", "elaborate", "go deeper",
        "dive deeper", "give an example", "can you expand", "could you expand",
        "in that case", "in this case", "if that fails", "if it fails"
    ]

    public static func hasBackReference(_ question: String) -> Bool {
        let normalized = QuestionDetector.normalize(question)
        let words = normalized.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }

        if words.count <= 5 {
            return true
        }

        let lower = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ellipticalFollowUpOpeners.contains(where: { lower.hasPrefix($0) || normalized.hasPrefix(QuestionDetector.normalize($0)) }) {
            return true
        }
        if ellipticalFollowUpOpeners.contains(where: { cue in
            cue.count >= 6 && (lower.contains(cue) || normalized.contains(QuestionDetector.normalize(cue)))
        }) {
            return true
        }

        return words.contains { anaphoricPronouns.contains($0) }
    }

    public static func extractSpecificSubjectTokens(_ text: String) -> Set<String> {
        let normalized = QuestionDetector.normalize(text)
        let words = normalized.split(separator: " ").map(String.init)
        var tokens = Set<String>()
        for word in words {
            if word.count < 3 { continue }
            if stopwords.contains(word) { continue }
            if broadUmbrellaWords.contains(word) { continue }
            tokens.insert(word)
        }
        return tokens
    }

    public static func selectRelevantContext(
        for question: String,
        historyTurns: [ConversationTurn],
        earlierTopicsSummary: String
    ) -> (turns: [ConversationTurn], summary: String) {
        let hasBackRef = hasBackReference(question)
        let subjectTokens = extractSpecificSubjectTokens(question)

        let summaryLines = earlierTopicsSummary
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let matchingSummaryLines = summaryLines.filter { line in
            guard !subjectTokens.isEmpty else { return false }
            let lineTokens = extractSpecificSubjectTokens(line)
            return !lineTokens.isDisjoint(with: subjectTokens)
        }

        let matchingHistoryIndices: [Int] = historyTurns.enumerated().compactMap { idx, turn in
            guard !subjectTokens.isEmpty else { return nil }
            let turnTokens = extractSpecificSubjectTokens(turn.text)
            return turnTokens.isDisjoint(with: subjectTokens) ? nil : idx
        }

        // Completely new, standalone topic with zero back-reference and zero subject overlap -> pure isolated prompt
        if !hasBackRef && matchingHistoryIndices.isEmpty && matchingSummaryLines.isEmpty {
            return ([], "")
        }

        if hasBackRef {
            var selectedIndices = Set<Int>()
            if !matchingHistoryIndices.isEmpty {
                // Anchor specifically on matching turns (and their immediate candidate reply) so unrelated earlier topics never leak in.
                for idx in matchingHistoryIndices.reversed() {
                    if selectedIndices.count >= 4 { break }
                    selectedIndices.insert(idx)
                    if idx + 1 < historyTurns.count && historyTurns[idx + 1].role == .candidate && selectedIndices.count < 4 {
                        selectedIndices.insert(idx + 1)
                    }
                }
            } else {
                // Pure pronoun follow-up with no named subject -> keep immediate preceding turns (up to 3)
                let recentStart = max(0, historyTurns.count - 3)
                for idx in recentStart..<historyTurns.count {
                    selectedIndices.insert(idx)
                }
            }
            let orderedTurns = selectedIndices.sorted().map { historyTurns[$0] }
            let summary = matchingSummaryLines.suffix(3).joined(separator: "\n")
            return (orderedTurns, summary)
        }

        // Shared specific subject tokens without explicit back-reference -> include ONLY matching turns (max 4)
        let keptIndices = Array(matchingHistoryIndices.suffix(4))
        let orderedTurns = keptIndices.map { historyTurns[$0] }
        let summary = matchingSummaryLines.suffix(3).joined(separator: "\n")
        return (orderedTurns, summary)
    }
}
