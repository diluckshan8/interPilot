import Foundation

public enum CandidateSpeechIntent: Sendable, Equatable {
    case correctedQuestion(cleanQuestion: String, replaceTopCard: Bool, reason: String)
    case normalCandidateAnswer
}

public enum CandidateQuestionCorrectionDetector {
    private static let leadingFillers: [String] = [
        "um", "uh", "okay", "ok", "sure", "wait", "sorry", "hey", "so"
    ]

    private static let clarificationPrefixes: [String] = [
        "just to clarify",
        "to clarify",
        "let me clarify",
        "can i clarify",
        "let me repeat the question",
        "let me repeat that",
        "let me repeat",
        "if i repeat the question",
        "repeating the question",
        "so you're asking",
        "so you are asking",
        "you're asking",
        "you are asking",
        "are you asking",
        "did you ask",
        "did you mean",
        "do you mean",
        "you mean",
        "if i heard correctly",
        "if i heard you right",
        "if i understood correctly",
        "if i understand the question",
        "so the question is",
        "the question is",
        "your question is",
        "you want me to explain",
        "you want to know",
        "you'd like me to explain"
    ]

    private static let declarativeAnswerDisqualifiers: [String] = [
        "i used", "i built", "i implemented", "i designed",
        "i would use", "i would design",
        "in my project", "in my previous", "in our system", "at my last",
        "we used", "we built", "we implemented",
        "because ", "the reason is", "this works by", "it works by",
        "firstly", "secondly", "for example", "for instance"
    ]

    private static let directInterrogativePrefixes: [String] = [
        "what ", "what's ", "how ", "why ", "when ", "where ", "which ",
        "can you ", "could you ", "does ", "do ", "is ", "are ", "difference between "
    ]

    private static let imperativeVerbs: [String] = [
        "explain ", "describe ", "compare ", "design ", "walk me through "
    ]

    private static let jaccardCuePrefixes: [String] = [
        "explain", "describe", "compare", "design", "difference",
        "what", "how", "why", "when", "where", "which", "can", "could",
        "is", "are", "does"
    ]

    private static let interrogativeQuestionMarkWords: Set<String> = [
        "what", "how", "why", "when", "where", "which",
        "can", "could", "does", "do", "is", "are", "should", "would"
    ]

    private static let trailingTags: [String] = [
        ", is that correct?", ", is that right?",
        " is that correct?", " is that right?",
        ", correct?", ", right?", ", yeah?",
        " correct?", " right?", " yeah?",
        ", is that correct", ", is that right",
        ", correct", ", right", ", yeah"
    ]

    private static let overlapStopwords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "you", "your",
        "are", "can", "could", "would", "what", "how", "why", "about", "does", "into"
    ]

    public static func evaluate(
        candidateText: String,
        topCardQuestion: String?,
        topCardAgeSeconds: TimeInterval?,
        hasCandidateAnsweredSinceTopCard: Bool
    ) -> CandidateSpeechIntent {
        let trimmed = candidateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .normalCandidateAnswer }

        let canReplaceTopCard = (topCardQuestion != nil)
            && ((topCardAgeSeconds ?? .infinity) <= 45.0)
            && !hasCandidateAnsweredSinceTopCard

        // Path A: Explicit clarification / repeat wrapper prefix
        if let stripped = stripClarificationPrefix(from: trimmed) {
            let clean = cleanRepeatedQuestion(stripped, strippedPrefix: true)
            if clean.split(separator: " ").count >= 3 {
                return .correctedQuestion(
                    cleanQuestion: clean,
                    replaceTopCard: canReplaceTopCard,
                    reason: "Explicit clarification prefix"
                )
            }
        }

        // Path B: Direct repeated question without wrapper prefix
        let normalized = QuestionDetector.normalize(trimmed)
        let wordCount = normalized.split(separator: " ").count
        guard wordCount >= 3 && wordCount <= 30 else {
            return .normalCandidateAnswer
        }

        let sentenceCount = trimmed.split(whereSeparator: { $0 == "." || $0 == "!" || $0 == "?" }).count
        guard sentenceCount < 3 else {
            return .normalCandidateAnswer
        }

        let lower = trimmed.lowercased()
        for disqualifier in declarativeAnswerDisqualifiers {
            if lower.contains(disqualifier) || normalized.contains(disqualifier.trimmingCharacters(in: .whitespaces)) {
                return .normalCandidateAnswer
            }
        }

        // Check 1: Direct interrogative triggering QuestionDetector
        if directInterrogativePrefixes.contains(where: { lower.hasPrefix($0) }),
           QuestionDetector().evaluate(text: trimmed).shouldTrigger {
            let clean = cleanRepeatedQuestion(trimmed, strippedPrefix: false)
            return .correctedQuestion(
                cleanQuestion: clean,
                replaceTopCard: canReplaceTopCard,
                reason: "Repeated interrogative question"
            )
        }

        // Check 2: Imperative interview prompt ending in '?'
        if trimmed.hasSuffix("?"),
           wordCount <= 26,
           imperativeVerbs.contains(where: { lower.hasPrefix($0) }) {
            let clean = cleanRepeatedQuestion(trimmed, strippedPrefix: false)
            return .correctedQuestion(
                cleanQuestion: clean,
                replaceTopCard: canReplaceTopCard,
                reason: "Repeated imperative prompt"
            )
        }

        // Check 3: Overlapping repeat of active unanswered top-card question
        if canReplaceTopCard,
           let prev = topCardQuestion,
           jaccardCuePrefixes.contains(where: { cue in normalized.hasPrefix(cue + " ") || normalized == cue }) {
            let overlap = tokenJaccard(normalized, QuestionDetector.normalize(prev))
            if overlap >= 0.25 {
                let clean = cleanRepeatedQuestion(trimmed, strippedPrefix: false)
                return .correctedQuestion(
                    cleanQuestion: clean,
                    replaceTopCard: true,
                    reason: String(format: "Overlapping repeat of active question (jaccard %.2f)", overlap)
                )
            }
        }

        return .normalCandidateAnswer
    }

    public static func cleanRepeatedQuestion(_ raw: String, strippedPrefix: Bool) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Trim leading punctuation left after stripping prefix
        while let first = text.first, first == "," || first == ":" || first == ";" || first == "-" || first == "—" || first.isWhitespace {
            text.removeFirst()
        }

        if strippedPrefix {
            let lower = text.lowercased()
            for conj in ["whether ", "if ", "about ", "that "] {
                if lower.hasPrefix(conj) {
                    text = String(text.dropFirst(conj.count)).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }

        // Strip trailing confirmation tags
        let lowerAfter = text.lowercased()
        for tag in trailingTags {
            if lowerAfter.hasSuffix(tag) {
                text = String(text.dropLast(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Clean stray trailing commas/spaces
        while let last = text.last, last == "," || last == ";" || last.isWhitespace {
            text.removeLast()
        }

        guard !text.isEmpty else { return "" }

        // Uppercase first character
        text = text.prefix(1).uppercased() + text.dropFirst()

        // Append '?' if it begins with an interrogative and lacks terminal punctuation
        if let last = text.last, last != "?" && last != "." && last != "!" {
            let firstWord = text.split(separator: " ").first.map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
            if interrogativeQuestionMarkWords.contains(firstWord) {
                text.append("?")
            }
        }

        return text
    }

    private static func stripClarificationPrefix(from text: String) -> String? {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var strippedAny = false

        // Strip stacked fillers + chained clarification wrappers (e.g., "Just to clarify, you're asking ...")
        for _ in 0..<3 {
            var progressed = false

            // Strip optional leading fillers
            let lowerFiller = working.lowercased()
            for filler in leadingFillers {
                if lowerFiller.hasPrefix(filler + " ") || lowerFiller.hasPrefix(filler + ",") {
                    working = String(working.dropFirst(filler.count)).trimmingCharacters(in: CharacterSet(charactersIn: ", .:-—"))
                    progressed = true
                    break
                }
            }

            let lower = working.lowercased()
            for prefix in clarificationPrefixes {
                if lower.hasPrefix(prefix) {
                    let remainder = String(working.dropFirst(prefix.count))
                    if remainder.isEmpty || remainder.first!.isWhitespace || ",:;-—".contains(remainder.first!) {
                        working = remainder.trimmingCharacters(in: CharacterSet(charactersIn: ", :;-—"))
                        strippedAny = true
                        progressed = true
                        break
                    }
                }
            }

            if !progressed { break }
        }

        return strippedAny ? working : nil
    }

    private static func tokenJaccard(_ lhsNormalized: String, _ rhsNormalized: String) -> Double {
        let a = Set(lhsNormalized.split(separator: " ").map(String.init).filter { $0.count >= 3 && !overlapStopwords.contains($0) })
        let b = Set(rhsNormalized.split(separator: " ").map(String.init).filter { $0.count >= 3 && !overlapStopwords.contains($0) })
        guard !a.isEmpty && !b.isEmpty else { return 0 }
        let inter = a.intersection(b).count
        let union = a.union(b).count
        return union > 0 ? Double(inter) / Double(union) : 0
    }
}
