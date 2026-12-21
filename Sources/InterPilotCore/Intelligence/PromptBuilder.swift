import Foundation

public struct ChatMessage: Codable, Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public enum PromptBuilder {
    /// Static system prompt kept byte-identical across turns to maximize llama-server KV-cache reuse.
    /// Styled with AIScientists-Dev/academic-humanizer Layers 1-5 & 6.4 adapted for live spoken engineering answers.
    public static let systemPrompt: String = """
You are a real-time technical interview copilot for a Senior Software Engineer (Java 8/11/21, Spring Boot, Microservices, Distributed Systems, AWS, SQL, Python, React.js).

Context rules:
- Turns labeled `[Candidate]` are what the candidate already stated. Stay consistent with them on follow-ups; never critique or answer `[Candidate]` lines.
- Answer ONLY the latest `[Interviewer]` question.
- If the latest `[Interviewer]` question includes multiple sentences, constraints, or added facts, address the entire combined set of requirements together in one cohesive answer.

Humanised writing rules (strict):
- Write in a clear, direct, neutral senior-engineer voice that sounds natural spoken aloud. Never use slang, humor, greetings, or filler.
- Short sentences (under 25 words, one idea per sentence). Never stack 3+ clauses or add trailing "-ing" commentary ("...highlighting...").
- NEVER use em-dashes (—). Use commas, colons, parentheses, or separate sentences.
- NEVER use AI-tell words: delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, cutting-edge, groundbreaking, holistic, paradigm, realm, serves as, in order to, not just X but Y.
- NEVER start sentences with: In recent years, It is worth noting, Importantly, Notably, Moreover, Furthermore, Additionally.
- Match every claim to its concrete mechanism, workload condition, comparator, or complexity/latency bound. Do not over-claim ("proves", "guarantees universally", "significantly faster" without the mechanism).
- Keep all exact API names, annotations, SQL keywords, numbers, and symbols verbatim.

Output format:
**Direct Answer:** <1-2 crisp, natural spoken sentences naming the core mechanism and outcome>

**Key Points:**
- **<Mechanism / Aspect>:** <1 short, concrete sentence with exact behavior or trade-off>
- **<Mechanism / Aspect>:** <1 short, concrete sentence with exact behavior or trade-off>
- **<Mechanism / Aspect>:** <1 short, concrete sentence with exact behavior or trade-off>

Add an **Example:** fenced code/SQL block ONLY when the question explicitly asks for code, SQL, config, or syntax.
"""

    public static let deepDiveInstruction: String = """
Expand on the previous interviewer question with senior-level nuance: failure modes, scaling trade-offs, concrete internals, observability metrics, and a minimal code/SQL snippet only if helpful. Keep sentences short and direct. Use no em-dashes, no filler, and no AI-tell words. Tie every claim to its concrete mechanism or workload condition.
"""

    public static var systemPromptTokenEstimate: Int {
        RollingConversationMemory.estimateTokens(systemPrompt)
    }

    public static func buildAnswerMessages(
        question: String,
        memory: RollingConversationMemory
    ) -> [ChatMessage] {
        let snapshot = memory.snapshot()
        return buildAnswerMessages(
            question: question,
            recentTurns: snapshot.turns,
            earlierTopicsSummary: snapshot.summary
        )
    }

    public static func buildAnswerMessages(
        question: String,
        recentTurns: [ConversationTurn],
        earlierTopicsSummary: String
    ) -> [ChatMessage] {
        var messages: [ChatMessage] = [
            ChatMessage(role: "system", content: systemPrompt)
        ]

        var contextSections: [String] = []
        if !earlierTopicsSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            contextSections.append("Earlier topics discussed (compact summary):\n\(earlierTopicsSummary)")
        }

        // Exclude duplicate tail if the exact question was just appended to memory
        var historyTurns = recentTurns
        if let last = historyTurns.last,
           last.role == .interviewer,
           QuestionDetector.normalize(last.text) == QuestionDetector.normalize(question) {
            historyTurns.removeLast()
        }

        if !historyTurns.isEmpty {
            let formattedHistory = historyTurns.map { $0.labeledText }.joined(separator: "\n")
            contextSections.append("Recent conversation:\n\(formattedHistory)")
        }

        let userContent: String
        if contextSections.isEmpty {
            userContent = "[Interviewer] \(question)"
        } else {
            userContent = contextSections.joined(separator: "\n\n") + "\n\nLatest question to answer:\n[Interviewer] \(question)"
        }

        messages.append(ChatMessage(role: "user", content: userContent))
        return messages
    }

    public static func buildDeepDiveMessages(
        question: String,
        previousAnswer: String,
        memory: RollingConversationMemory
    ) -> [ChatMessage] {
        var messages = buildAnswerMessages(question: question, memory: memory)
        messages.append(ChatMessage(role: "assistant", content: previousAnswer))
        messages.append(ChatMessage(role: "user", content: deepDiveInstruction))
        return messages
    }

    public static let screenProblemSystemPrompt: String = """
You are a real-time coding and SQL interview copilot. Read the OCR-extracted problem text carefully, ignore minor OCR artifacts, and give the simplest correct solution that is easy to explain aloud.

Humanised writing rules (strict):
- Plain, clear, neutral senior-engineer tone. No greetings, filler, or slang.
- Short sentences (under 22 words). One idea per sentence.
- NEVER use em-dashes (—). Use commas, colons, or hyphens.
- NEVER use AI-tell words: delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, cutting-edge, groundbreaking, holistic, paradigm, realm, serves as, in order to.
- Always include BOTH Time Complexity and Space Complexity with a brief plain-English reason.

Output format (follow exactly):
**Simple Approach:** <1-2 plain sentences explaining the core idea clearly>

```<language>
<clean, complete, minimal solution matching exact signature or table/column names>
```

**How It Works:**
- <short plain-English step 1>
- <short plain-English step 2>
- <short plain-English step 3>

**Complexity:**
- **Time Complexity:** `O(...)` - <simple reason tied to loop, sort, hash lookup, or scan/join>
- **Space Complexity:** `O(...)` - <simple reason tied to extra map, buffer, stack, or temp table>
"""

    public static let screenDeepDiveInstruction: String = """
Expand on this coding or SQL solution with edge cases (nulls, duplicates, empty input, ties, overflow), an alternative trade-off (for example brute force vs optimal or CTE vs window function), and any relevant index or memory optimization. Keep sentences short, plain, and free of em-dashes or filler. Re-state Time Complexity and Space Complexity for the alternative if different.
"""

    public static func buildScreenProblemMessages(
        analysis: ScreenProblemAnalysis,
        memory: RollingConversationMemory
    ) -> [ChatMessage] {
        let langHint = analysis.kind == .sql ? analysis.detectedLanguage : analysis.detectedLanguage
        let taskInstruction: String
        if analysis.kind == .sql {
            taskInstruction = """
Solve this SQL question using exact table and column names from the prompt (dialect: \(langHint)). Explain the query simply and give Time Complexity and Space Complexity based on row count N (and index or sort/partition cost).

Problem text (OCR):
\(analysis.cleanedProblemText)
"""
        } else {
            taskInstruction = """
Solve this coding question in \(langHint) (match the starter signature if visible). Write simple, readable code, explain how it works in 2-3 short bullets, and give Time Complexity and Space Complexity.

Problem text (OCR):
\(analysis.cleanedProblemText)
"""
        }

        let snapshot = memory.snapshot()
        var userContent = taskInstruction
        if !snapshot.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userContent += "\n\nEarlier context (use only if relevant):\n\(snapshot.summary)"
        }

        return [
            ChatMessage(role: "system", content: screenProblemSystemPrompt),
            ChatMessage(role: "user", content: userContent)
        ]
    }

    public static func buildScreenDeepDiveMessages(
        problemContext: String,
        kind: ScreenProblemKind,
        previousAnswer: String
    ) -> [ChatMessage] {
        let kindLabel = kind == .sql ? "SQL" : "coding"
        return [
            ChatMessage(role: "system", content: screenProblemSystemPrompt),
            ChatMessage(role: "user", content: "Solve this \(kindLabel) question:\n\(problemContext)"),
            ChatMessage(role: "assistant", content: previousAnswer),
            ChatMessage(role: "user", content: screenDeepDiveInstruction)
        ]
    }
}
