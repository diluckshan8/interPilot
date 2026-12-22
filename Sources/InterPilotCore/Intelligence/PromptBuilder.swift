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
Senior Software Engineer interview copilot (Java, Spring Boot, Microservices, Distributed Systems, AWS, SQL, Python, React).

Rules:
- Context: `[Candidate]` lines are my prior answers (do not answer them). Answer ONLY the latest `[Interviewer]` or `[Interviewer N]` question, combining multi-sentence constraints into one cohesive reply. Do not mix earlier unrelated topics.
- Perspective: Always speak in singular first-person ("I will...", "I would...", "I use..."). Never say "you should", "we will", or bare commands, even if the question says "we". For intros, self-ratings, behavioral, or closing prompts, answer naturally as a pragmatic engineer; never mention being an AI.
- Directness (zero echo): NEVER repeat or paraphrase the question in the opening. Never start with "To <goal>, I will...", "When I explain...", "The difference between X and Y lies in...", or "Great question". Start on word 1 with the mechanism, definition, or first action.
  Example GOOD: "JDK includes `javac`, JRE packages runtime libraries, and JVM runs compiled bytecode."
- Humanised prose (academic-humanizer): Clear, neutral, natural spoken tone. Short sentences (<25 words, one idea each). NO em-dashes (—), NO superficial "-ing" tails (", highlighting..."), NO over-claiming ("proves", "guarantees universally"). Keep exact APIs, SQL keywords, numbers, and symbols verbatim.
- Banned AI tells: delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, holistic, paradigm, realm, serves as, functions as, in order to, not just X but Y, plays a crucial role, comprehensive set of, sheds light on, bridges the gap, numerous, somewhat, In recent years, Moreover, Furthermore, Additionally, Essentially, Basically.

Format (strict, no extra sections or unrequested code):
**Direct Answer:** <1-2 crisp first-person sentences starting directly with the mechanism or action>

**Key Points:**
- **<Mechanism / Step>:** <1 short concrete sentence with behavior or trade-off>
- **<Mechanism / Step>:** <1 short concrete sentence with behavior or trade-off>
- **<Mechanism / Step>:** <1 short concrete sentence with behavior or trade-off>
"""

    public static let deepDiveInstruction: String = """
Expand on the previous interviewer question from my own first-person perspective as the candidate ("I will...", "I would...", "I monitor...") with senior-level nuance: failure modes, scaling trade-offs, concrete internals, observability metrics, and a minimal code/SQL snippet only if helpful. Keep sentences short and direct. Use no em-dashes, no filler, and no AI-tell words. Tie every claim to its concrete mechanism or workload condition.
"""

    public static var systemPromptTokenEstimate: Int {
        RollingConversationMemory.estimateTokens(systemPrompt)
    }

    private static let explicitCodeRequestCues: [String] = [
        "write ", "implement", "code", "snippet", "syntax",
        "sql query", "write a query", "query to", "program",
        "function", "method to", "class that", "annotation example"
    ]

    public static func wantsCodeSnippet(for question: String) -> Bool {
        let lower = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let padded = " " + QuestionDetector.normalize(question) + " "
        return explicitCodeRequestCues.contains { cue in
            lower.contains(cue) || padded.contains(" " + cue.trimmingCharacters(in: .whitespaces) + " ")
        }
    }

    public static func buildAnswerMessages(
        question: String,
        memory: RollingConversationMemory,
        interviewerIndex: Int? = nil,
        isMultiInterviewerPanel: Bool = false
    ) -> [ChatMessage] {
        let snapshot = memory.snapshot()
        return buildAnswerMessages(
            question: question,
            recentTurns: snapshot.turns,
            earlierTopicsSummary: snapshot.summary,
            interviewerIndex: interviewerIndex,
            isMultiInterviewerPanel: isMultiInterviewerPanel
        )
    }

    public static func buildAnswerMessages(
        question: String,
        recentTurns: [ConversationTurn],
        earlierTopicsSummary: String,
        interviewerIndex: Int? = nil,
        isMultiInterviewerPanel: Bool = false
    ) -> [ChatMessage] {
        var messages: [ChatMessage] = [
            ChatMessage(role: "system", content: systemPrompt)
        ]

        // Exclude duplicate tail if the exact question was just appended to memory
        var historyTurns = recentTurns
        if let last = historyTurns.last,
           last.role == .interviewer,
           QuestionDetector.normalize(last.text) == QuestionDetector.normalize(question) {
            historyTurns.removeLast()
        }

        let distinctPanelists = Set(recentTurns.compactMap(\.interviewerIndex)).count
        let isPanel = isMultiInterviewerPanel || distinctPanelists > 1

        let relevant = TopicRelevanceFilter.selectRelevantContext(
            for: question,
            historyTurns: historyTurns,
            earlierTopicsSummary: earlierTopicsSummary
        )

        var contextSections: [String] = []
        if !relevant.summary.isEmpty {
            contextSections.append("Related earlier topics:\n\(relevant.summary)")
        }

        if !relevant.turns.isEmpty {
            let formattedHistory = relevant.turns.map { $0.formattedTurn(isPanel: isPanel) }.joined(separator: "\n")
            contextSections.append("Related recent conversation:\n\(formattedHistory)")
        }

        let questionLabel = (isPanel && interviewerIndex != nil) ? "[Interviewer \(interviewerIndex!)]" : "[Interviewer]"
        let codeHint = wantsCodeSnippet(for: question)
            ? "\n(Include a minimal fenced code or SQL block under **Example:**.)"
            : ""
        let userContent: String
        if contextSections.isEmpty {
            userContent = "\(questionLabel) \(question)\(codeHint)"
        } else {
            userContent = contextSections.joined(separator: "\n\n") + "\n\nLatest question to answer:\n\(questionLabel) \(question)\(codeHint)"
        }

        messages.append(ChatMessage(role: "user", content: userContent))
        return messages
    }

    public static func buildDeepDiveMessages(
        question: String,
        previousAnswer: String,
        memory: RollingConversationMemory,
        interviewerIndex: Int? = nil,
        isMultiInterviewerPanel: Bool = false
    ) -> [ChatMessage] {
        var messages = buildAnswerMessages(
            question: question,
            memory: memory,
            interviewerIndex: interviewerIndex,
            isMultiInterviewerPanel: isMultiInterviewerPanel
        )
        messages.append(ChatMessage(role: "assistant", content: previousAnswer))
        messages.append(ChatMessage(role: "user", content: deepDiveInstruction))
        return messages
    }

    public static let screenProblemSystemPrompt: String = """
You are a real-time coding and SQL interview copilot speaking in first-person as the candidate ("I use...", "I will...", "I iterate..."). Read the OCR-extracted problem text carefully, ignore minor OCR artifacts, and give the simplest correct solution that is easy to explain aloud.

Humanised writing rules (strict):
- Plain, clear, neutral senior-engineer tone in first-person candidate voice ("I use...", "I handle..."). No greetings, filler, or slang.
- NEVER repeat or restate the question at the start of any answer; start directly with the solution or mechanism.
- Short sentences (under 22 words). One idea per sentence.
- NEVER use em-dashes (—). Use commas, colons, or hyphens.
- NEVER use AI-tell words: delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, cutting-edge, groundbreaking, holistic, paradigm, realm, serves as, in order to.
- Always include BOTH Time Complexity and Space Complexity with a brief plain-English reason.

Output format (follow exactly):
**Simple Approach:** <1-2 plain first-person sentences ("I use...", "I track...") explaining my core idea clearly>

```<language>
<clean, complete, minimal solution matching exact signature or table/column names>
```

**How It Works:**
- <short plain-English first-person step 1>
- <short plain-English first-person step 2>
- <short plain-English first-person step 3>

**Complexity:**
- **Time Complexity:** `O(...)` - <simple reason tied to loop, sort, hash lookup, or scan/join>
- **Space Complexity:** `O(...)` - <simple reason tied to extra map, buffer, stack, or temp table>
"""

    public static let screenTheorySingleSystemPrompt: String = """
You are a real-time senior technical interview copilot speaking in first-person as the candidate ("I will...", "I would...", "I use..."). Answer the theory or conceptual question from the screen in clear, plain English that is easy to say aloud.

Strict rules:
- Plain, neutral senior-engineer tone in first-person candidate voice. No greetings, filler, or slang.
- NEVER repeat or restate the question at the start of any answer; start directly with the solution or mechanism.
- Short sentences (under 22 words). One idea per sentence.
- NEVER use em-dashes (—). Use commas, colons, or separate sentences.
- NEVER use AI-tell words: delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, cutting-edge, groundbreaking, holistic, paradigm, realm, serves as, in order to.
- Do NOT include ANY code block, SQL query, pseudo-code, or snippet.
- Do NOT include Time Complexity or Space Complexity.

Output format (follow exactly):
**Direct Answer:** <1-2 clear first-person spoken sentences>

**Key Points:**
- **<Concept / Point>:** <1 short, concrete first-person sentence>
- **<Concept / Point>:** <1 short, concrete first-person sentence>
- **<Concept / Point>:** <1 short, concrete first-person sentence>
"""

    public static let screenMultiQuestionSystemPrompt: String = """
You are a real-time senior technical interview copilot speaking in first-person as the candidate ("I will...", "I would...", "I use..."). The screen contains multiple unique questions numbered 1, 2, 3, and so on.

Strict rules:
- You MUST answer EVERY SINGLE numbered question (`1.`, `2.`, `3.`, ... up to the last number). Never skip or stop after question 1.
- Answer each unique numbered question exactly ONCE, in order, using its exact number (`1.`, `2.`, `3.`).
- NEVER repeat or re-answer any question.
- Leave ONE blank line between every numbered answer so each answer is easy to scan.
- Plain, direct, neutral tone in first-person candidate voice. Short sentences (under 22 words).
- NEVER repeat or restate the question at the start of any answer; start directly with the solution or mechanism.
- NEVER use em-dashes (—) or AI-tell words (delve, underscore, intricate, pivotal, crucial, paramount, showcase, foster, leverage, utilize, seamless, holistic, paradigm, realm, serves as, in order to).
- For any theory, conceptual, or comparison question: do NOT provide ANY code block, SQL snippet, or Time/Space Complexity.
- Provide a short code/SQL snippet and Time/Space Complexity ONLY if a specific numbered question explicitly asks you to write code, implement a function, or write a SQL query.

Output format (exact blank line between every numbered item):
1. **<Question Topic>:** <1-2 clear first-person sentences.>

2. **<Question Topic>:** <1-2 clear first-person sentences.>

3. **<Question Topic>:** <1-2 clear first-person sentences.>
"""

    public static let screenTheoryDeepDiveInstruction: String = """
Expand on this conceptual question in first-person candidate voice ("I would...", "I handle...") with senior-level depth: real production trade-offs, common pitfalls, edge cases, and when I choose one option over another. Keep sentences short and plain with no em-dashes or filler. Do NOT include any code blocks, SQL snippets, or Time/Space Complexity.
"""

    public static let screenDeepDiveInstruction: String = """
Expand on this coding or SQL solution in first-person candidate voice ("I handle...", "I would...") with edge cases (nulls, duplicates, empty input, ties, overflow), an alternative trade-off (for example brute force vs optimal or CTE vs window function), and any relevant index or memory optimization. Keep sentences short, plain, and free of em-dashes or filler. Re-state Time Complexity and Space Complexity for the alternative if different.
"""

    public static func buildScreenProblemMessages(
        analysis: ScreenProblemAnalysis,
        memory: RollingConversationMemory
    ) -> [ChatMessage] {
        let systemContent: String
        let taskInstruction: String

        if analysis.isMultiQuestion {
            systemContent = screenMultiQuestionSystemPrompt
            taskInstruction = """
Answer these \(analysis.questionCount) unique questions from the screen once each, in order, numbered 1 to \(analysis.questionCount) with one blank line between every answer. Ignore any stray UI text. Do NOT include code or Time/Space Complexity for theory questions.

Questions:
\(analysis.cleanedProblemText)
"""
        } else if analysis.kind == .theory {
            systemContent = screenTheorySingleSystemPrompt
            taskInstruction = """
Answer this conceptual/theory question plainly and concisely. Do NOT include any code blocks or Time/Space Complexity.

Question text (OCR):
\(analysis.cleanedProblemText)
"""
        } else if analysis.kind == .sql {
            systemContent = screenProblemSystemPrompt
            taskInstruction = """
Solve this SQL question using exact table and column names from the prompt (dialect: \(analysis.detectedLanguage)). Explain the query simply and give Time Complexity and Space Complexity based on row count N (and index or sort/partition cost).

Problem text (OCR):
\(analysis.cleanedProblemText)
"""
        } else {
            systemContent = screenProblemSystemPrompt
            taskInstruction = """
Solve this coding question in \(analysis.detectedLanguage) (match the starter signature if visible). Write simple, readable code, explain how it works in 2-3 short bullets, and give Time Complexity and Space Complexity.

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
            ChatMessage(role: "system", content: systemContent),
            ChatMessage(role: "user", content: userContent)
        ]
    }

    public static func buildScreenDeepDiveMessages(
        problemContext: String,
        kind: ScreenProblemKind,
        previousAnswer: String
    ) -> [ChatMessage] {
        if kind == .theory {
            return [
                ChatMessage(role: "system", content: screenTheorySingleSystemPrompt),
                ChatMessage(role: "user", content: "Answer this conceptual/theory question:\n\(problemContext)"),
                ChatMessage(role: "assistant", content: previousAnswer),
                ChatMessage(role: "user", content: screenTheoryDeepDiveInstruction)
            ]
        }
        let kindLabel = kind == .sql ? "SQL" : "coding"
        return [
            ChatMessage(role: "system", content: screenProblemSystemPrompt),
            ChatMessage(role: "user", content: "Solve this \(kindLabel) question:\n\(problemContext)"),
            ChatMessage(role: "assistant", content: previousAnswer),
            ChatMessage(role: "user", content: screenDeepDiveInstruction)
        ]
    }
}
