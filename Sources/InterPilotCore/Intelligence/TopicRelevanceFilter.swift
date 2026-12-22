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
        "features", "concept", "internal", "internally", "property", "properties",
        "fail", "fails", "failing", "failure", "failures", "error", "errors",
        "issue", "issues", "step", "steps", "fix", "fixing", "solve", "solving",
        "resolve", "debug", "troubleshoot", "happen", "happens", "load", "traffic",
        "peak", "user", "users", "deploy", "deployment", "release", "recent",
        "recently", "multiple", "once"
    ]

    private static let leadingAcknowledgments: [String] = [
        "good answer", "all right", "got it", "makes sense", "thank you",
        "okay", "ok", "great", "good", "alright", "right", "yeah", "yes",
        "perfect", "nice", "cool", "understood", "thanks", "fine", "sure"
    ]

    private static let topicTransitionPhrases: [String] = [
        "let's move ahead", "lets move ahead", "moving ahead", "move ahead",
        "let's move on", "lets move on", "moving on", "move on",
        "let's move forward", "lets move forward", "moving forward",
        "let's move to", "lets move to", "moving to the next",
        "next question", "next scenario", "another question", "another scenario",
        "new question", "second question", "third question",
        "let's switch gears", "lets switch gears", "switching gears",
        "let's switch to", "lets switch to",
        "different topic", "changing topics", "new topic",
        "now coming to", "coming to the next", "let's jump to", "lets jump to",
        "move to manager round", "move to the manager round",
        "moving to manager round", "moving to the manager round",
        "move to managerial round", "moving to managerial round",
        "transition to manager round", "move to hr round"
    ]

    private static let explicitCrossTurnMarkers: [String] = [
        "earlier", "previous", "previously", "above", "you mentioned",
        "you said", "your answer", "former", "latter"
    ]

    /// Detects explicit topic transitions (such as "Okay great, let's move ahead" or "Next question:")
    /// both at the start of an utterance and after sentence punctuation, returning any trailing new question text.
    public static func detectTopicTransition(_ text: String) -> (isTransition: Bool, remainderQuestion: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "") }

        func stripLeadingAcknowledgments(_ input: String) -> String {
            var current = input.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:-")))
            var stripped = true
            while stripped && !current.isEmpty {
                stripped = false
                let lower = current.lowercased()
                for ack in leadingAcknowledgments {
                    if lower == ack {
                        return ""
                    }
                    if lower.hasPrefix(ack) {
                        let afterIdx = current.index(current.startIndex, offsetBy: ack.count)
                        let nextChar = current[afterIdx]
                        if nextChar == " " || nextChar == "," || nextChar == "." || nextChar == "!" || nextChar == ";" || nextChar == ":" {
                            current = String(current[afterIdx...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:!-")))
                            stripped = true
                            break
                        }
                    }
                }
            }
            return current
        }

        func cleanRemainder(_ raw: String, matchedPhrase: String) -> String {
            var rem = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:!-")))
            guard !rem.isEmpty else { return "" }
            // Strip short "to <label>." lead-in when a full sentence follows (e.g., "Let's move on to caching. How do you...")
            let remLower = rem.lowercased()
            if remLower.hasPrefix("to ") || matchedPhrase.hasSuffix("to") {
                if let sepIdx = rem.firstIndex(where: { $0 == "." || $0 == "?" || $0 == ":" || $0 == ";" }) {
                    let prefixWords = rem[..<sepIdx].split(separator: " ").count
                    let after = String(rem[rem.index(after: sepIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if prefixWords <= 5 && !after.isEmpty {
                        rem = after
                    }
                } else if rem.split(separator: " ").count <= 4 && !rem.contains("?") {
                    return ""
                }
            }
            return rem
        }

        let afterAck = stripLeadingAcknowledgments(trimmed)
        let afterAckLower = afterAck.lowercased()
        for phrase in topicTransitionPhrases {
            if afterAckLower.hasPrefix(phrase) {
                let afterIdx = afterAck.index(afterAck.startIndex, offsetBy: phrase.count)
                if afterIdx == afterAck.endIndex || !afterAck[afterIdx].isLetter {
                    let rem = cleanRemainder(String(afterAck[afterIdx...]), matchedPhrase: phrase)
                    return (true, rem)
                }
            }
        }

        // Check inline transition boundaries after sentence punctuation (e.g. "Good answer. Let's move ahead. How do you...")
        let segments = trimmed.components(separatedBy: CharacterSet(charactersIn: ".!;"))
        if segments.count >= 2 {
            for (i, seg) in segments.enumerated() {
                let segClean = stripLeadingAcknowledgments(seg)
                let segLower = segClean.lowercased()
                for phrase in topicTransitionPhrases {
                    if segLower.hasPrefix(phrase) {
                        let afterIdx = segClean.index(segClean.startIndex, offsetBy: phrase.count)
                        if afterIdx == segClean.endIndex || !segClean[afterIdx].isLetter {
                            let sameSegRem = String(segClean[afterIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            let tailParts = ([sameSegRem] + segments.dropFirst(i + 1))
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            let combinedRem = cleanRemainder(tailParts.joined(separator: ". "), matchedPhrase: phrase)
                            return (true, combinedRem)
                        }
                    }
                }
            }
        }

        return (false, trimmed)
    }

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

        if words.count <= 5 && extractSpecificSubjectTokens(question).isEmpty {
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

    private static let nonNounAfterDemonstrative: Set<String> = [
        "it", "we", "you", "they", "he", "she", "i", "there", "here",
        "the", "a", "an", "is", "are", "was", "were", "be", "been",
        "can", "could", "will", "would", "should", "may", "might",
        "do", "does", "did", "have", "has", "had", "not", "only", "also"
    ]

    /// Detects true demonstrative noun-phrase back-references (e.g. "that map", "that rebalance", "this approach")
    /// while ignoring intra-question relative clauses like "make sure that it runs only once".
    private static func demonstrativeNounTargets(_ question: String) -> [String] {
        let words = QuestionDetector.normalize(question).split(separator: " ").map(String.init)
        guard words.count >= 2 else { return [] }
        let determiners: Set<String> = ["that", "this", "those", "these"]
        var targets: [String] = []
        for i in 0..<(words.count - 1) where determiners.contains(words[i]) {
            let next = words[i + 1]
            if next.count >= 3 && !nonNounAfterDemonstrative.contains(next) && !stopwords.contains(next) {
                targets.append(next)
            }
        }
        return targets
    }

    private static func matchesDemonstrativeNoun(_ target: String, inTurnText turnText: String) -> Bool {
        let turnWords = QuestionDetector.normalize(turnText).split(separator: " ").map(String.init)
        return turnWords.contains { w in
            if w == target { return true }
            if target.count >= 3 && w.hasSuffix(target) { return true } // e.g. "map" -> "hashmap"
            let sharedPrefix = min(5, min(target.count, w.count))
            return sharedPrefix >= 5 && target.prefix(sharedPrefix) == w.prefix(sharedPrefix) // e.g. "rebalance" -> "rebalancing"
        }
    }

    private static func hasUnresolvedExternalPronoun(_ question: String) -> Bool {
        let words = QuestionDetector.normalize(question).split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 9 else { return false }
        let pronouns: Set<String> = ["it", "its", "that", "this", "they", "them", "those", "these"]
        for i in words.indices where pronouns.contains(words[i]) {
            if words[i] == "that", i + 1 < words.count, nonNounAfterDemonstrative.contains(words[i + 1]) {
                continue
            }
            let priorSubjects = words[0..<i].filter {
                $0.count >= 3 && !stopwords.contains($0) && !broadUmbrellaWords.contains($0)
            }
            if priorSubjects.count <= 1 {
                return true
            }
        }
        return false
    }

    public static func selectRelevantContext(
        for question: String,
        historyTurns: [ConversationTurn],
        earlierTopicsSummary: String
    ) -> (turns: [ConversationTurn], summary: String) {
        let hasBackRef = hasBackReference(question)
        let subjectTokens = extractSpecificSubjectTokens(question)
        let demoTargets = demonstrativeNounTargets(question)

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
            if !subjectTokens.isEmpty {
                let turnTokens = extractSpecificSubjectTokens(turn.text)
                if !turnTokens.isDisjoint(with: subjectTokens) {
                    return idx
                }
            }
            if !demoTargets.isEmpty && demoTargets.contains(where: { matchesDemonstrativeNoun($0, inTurnText: turn.text) }) {
                return idx
            }
            return nil
        }

        // Completely new, standalone topic with zero subject overlap and no explicit cross-turn reference -> pure isolated prompt
        let lower = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasExplicitCrossTurn = explicitCrossTurnMarkers.contains { lower.contains($0) }
        if !subjectTokens.isEmpty && matchingHistoryIndices.isEmpty && matchingSummaryLines.isEmpty && !hasExplicitCrossTurn && !hasUnresolvedExternalPronoun(question) {
            return ([], "")
        }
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
