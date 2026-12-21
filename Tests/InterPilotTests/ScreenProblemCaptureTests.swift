import AppKit
import CoreGraphics
import Foundation
@testable import InterPilotCore
import Testing

@Suite("Preset Screen Capture & Coding/SQL OCR")
struct ScreenProblemCaptureTests {
    @Test("Reconstructs two-pane IDE/LeetCode split layout and classifies SQL")
    func twoPaneSQLClassification() {
        let boxes: [ScreenTextBox] = [
            // Browser URL bar above body (midY >= 0.88) should not block two-pane split
            ScreenTextBox(text: "https://leetcode.com/problems/department-top-three-salaries/", boundingBox: CGRect(x: 0.08, y: 0.92, width: 0.72, height: 0.03)),
            // Left pane: problem statement & schema
            ScreenTextBox(text: "185. Department Top Three Salaries", boundingBox: CGRect(x: 0.04, y: 0.78, width: 0.34, height: 0.035)),
            ScreenTextBox(text: "Table: Employee", boundingBox: CGRect(x: 0.04, y: 0.71, width: 0.16, height: 0.03)),
            ScreenTextBox(text: "Column Name", boundingBox: CGRect(x: 0.04, y: 0.65, width: 0.11, height: 0.025)),
            ScreenTextBox(text: "Type", boundingBox: CGRect(x: 0.22, y: 0.65, width: 0.05, height: 0.025)),
            ScreenTextBox(text: "salary", boundingBox: CGRect(x: 0.04, y: 0.59, width: 0.06, height: 0.025)),
            ScreenTextBox(text: "int", boundingBox: CGRect(x: 0.22, y: 0.59, width: 0.04, height: 0.025)),
            ScreenTextBox(text: "Write a solution to find the top three unique salaries per department.", boundingBox: CGRect(x: 0.04, y: 0.50, width: 0.38, height: 0.04)),
            // UI noise button
            ScreenTextBox(text: "Submit", boundingBox: CGRect(x: 0.58, y: 0.06, width: 0.08, height: 0.03)),
            // Right pane: SQL starter editor
            ScreenTextBox(text: "PostgreSQL", boundingBox: CGRect(x: 0.54, y: 0.78, width: 0.12, height: 0.03)),
            ScreenTextBox(text: "-- Write your PostgreSQL query statement below", boundingBox: CGRect(x: 0.54, y: 0.71, width: 0.36, height: 0.03)),
            ScreenTextBox(text: "SELECT", boundingBox: CGRect(x: 0.54, y: 0.65, width: 0.08, height: 0.03))
        ]

        let result = ScreenProblemExtractor.analyze(boxes: boxes)
        #expect(result != nil)
        guard let analysis = result else { return }

        #expect(analysis.kind == .sql)
        #expect(analysis.detectedLanguage == "postgresql")
        #expect(analysis.badgeLabel == "Screen • SQL")
        #expect(analysis.headline.contains("Department Top Three Salaries"))
        #expect(analysis.cleanedProblemText.contains("Column Name | Type"))
        #expect(analysis.cleanedProblemText.contains("salary | int"))
        #expect(!analysis.cleanedProblemText.contains("https://"))
        #expect(!analysis.cleanedProblemText.lowercased().components(separatedBy: "\n").contains("submit"))

        // Left pane statement must appear before right pane starter code
        let statementRange = analysis.cleanedProblemText.range(of: "Write a solution")
        let editorRange = analysis.cleanedProblemText.range(of: "SELECT")
        #expect(statementRange != nil && editorRange != nil)
        if let s = statementRange, let e = editorRange {
            #expect(s.lowerBound < e.lowerBound)
        }
    }

    @Test("Keeps 2-column SQL schema table intact without triggering false two-pane split")
    func sqlSchemaTableNotSplit() {
        let boxes: [ScreenTextBox] = [
            ScreenTextBox(text: "Table: Employee", boundingBox: CGRect(x: 0.25, y: 0.80, width: 0.18, height: 0.03)),
            ScreenTextBox(text: "Column Name", boundingBox: CGRect(x: 0.25, y: 0.72, width: 0.14, height: 0.03)),
            ScreenTextBox(text: "Type", boundingBox: CGRect(x: 0.55, y: 0.72, width: 0.06, height: 0.03)),
            ScreenTextBox(text: "id", boundingBox: CGRect(x: 0.25, y: 0.65, width: 0.04, height: 0.03)),
            ScreenTextBox(text: "int", boundingBox: CGRect(x: 0.55, y: 0.65, width: 0.04, height: 0.03)),
            ScreenTextBox(text: "salary", boundingBox: CGRect(x: 0.25, y: 0.58, width: 0.08, height: 0.03)),
            ScreenTextBox(text: "int", boundingBox: CGRect(x: 0.55, y: 0.58, width: 0.04, height: 0.03)),
            ScreenTextBox(text: "Write a SQL query to report the second highest salary.", boundingBox: CGRect(x: 0.25, y: 0.45, width: 0.50, height: 0.035))
        ]

        let analysis = ScreenProblemExtractor.analyze(boxes: boxes)
        #expect(analysis != nil)
        #expect(analysis?.kind == .sql)
        #expect(analysis?.cleanedProblemText.contains("id | int") == true)
        #expect(analysis?.cleanedProblemText.contains("salary | int") == true)
    }

    @Test("Classifies coding question and detects language accurately")
    func codingQuestionClassification() {
        let boxes: [ScreenTextBox] = [
            ScreenTextBox(text: "1. Two Sum", boundingBox: CGRect(x: 0.05, y: 0.80, width: 0.20, height: 0.04)),
            ScreenTextBox(text: "Given an array of integers nums and an integer target, return the indices of the two numbers.", boundingBox: CGRect(x: 0.05, y: 0.70, width: 0.80, height: 0.04)),
            ScreenTextBox(text: "class Solution {", boundingBox: CGRect(x: 0.05, y: 0.58, width: 0.22, height: 0.03)),
            ScreenTextBox(text: "public int[] twoSum(int[] nums, int target) { }", boundingBox: CGRect(x: 0.08, y: 0.52, width: 0.55, height: 0.03))
        ]

        let analysis = ScreenProblemExtractor.analyze(boxes: boxes)
        #expect(analysis != nil)
        #expect(analysis?.kind == .coding)
        #expect(analysis?.detectedLanguage == "java")
        #expect(analysis?.badgeLabel == "Screen • Code")
    }

    @Test("Real Vision OCR extracts synthetic SQL + coding problem image")
    func realVisionOCREndToEnd() throws {
        let size = NSSize(width: 960, height: 320)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()

        let text = """
        176. Second Highest Salary
        Table: Employee
        Column Name   Type
        id            int
        salary        int
        Write a SQL query to report the second highest distinct salary from the Employee table.
        """
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        (text as NSString).draw(in: NSRect(x: 24, y: 24, width: 912, height: 272), withAttributes: attrs)
        image.unlockFocus()

        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let analysis = try ScreenProblemExtractor.analyze(cgImage: cgImage)
        #expect(analysis != nil)
        #expect(analysis?.kind == .sql)
        #expect(analysis?.cleanedProblemText.lowercased().contains("employee") == true)
        #expect(analysis?.cleanedProblemText.lowercased().contains("salary") == true)
    }

    @Test("Screen problem prompt enforces Time & Space Complexity and humanised rules")
    func promptIncludesComplexityAndHumanizerRules() {
        let memory = RollingConversationMemory(maxRecentTurns: 6)
        let analysis = ScreenProblemAnalysis(
            kind: .coding,
            detectedLanguage: "java",
            badgeLabel: "Screen • Code",
            headline: "1. Two Sum",
            cleanedProblemText: "Given nums and target, return indices of two numbers that add up to target.",
            memorySummaryText: "[Screen Coding - java] 1. Two Sum"
        )

        let messages = PromptBuilder.buildScreenProblemMessages(analysis: analysis, memory: memory)
        #expect(messages.count == 2)
        #expect(messages[0].role == "system")
        #expect(messages[0].content.contains("Time Complexity"))
        #expect(messages[0].content.contains("Space Complexity"))
        #expect(messages[0].content.contains("Simple Approach"))
        #expect(messages[0].content.contains("NEVER use em-dashes"))
        #expect(messages[1].content.contains("Given nums and target"))

        let deepDive = PromptBuilder.buildScreenDeepDiveMessages(
            problemContext: analysis.cleanedProblemText,
            kind: .coding,
            previousAnswer: "**Simple Approach:** Use a HashMap."
        )
        #expect(deepDive.count == 4)
        #expect(deepDive[3].content.contains("Time Complexity"))
        #expect(deepDive[3].content.contains("Space Complexity"))
    }

    @Test("AppSettings persists screen capture presets and clamps NormalizedScreenRect")
    @MainActor
    func settingsPresetPersistence() {
        let suiteName = "com.local.interPilot.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.screenPresetMode == .display)

        settings.screenPresetMode = .region
        settings.presetDisplayID = 42
        settings.presetDisplayName = "External 4K"
        settings.presetRegion = NormalizedScreenRect(x: 0.80, y: 0.70, width: 0.50, height: 0.60)
        #expect(settings.presetRegion.x <= 0.5001)
        #expect(settings.presetRegion.y <= 0.4001)
        #expect(settings.screenPresetSummary.contains("External 4K"))

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.screenPresetMode == .region)
        #expect(reloaded.presetDisplayID == 42)
        #expect(reloaded.presetDisplayName == "External 4K")
        #expect(abs(reloaded.presetRegion.width - 0.50) < 0.001)
        #expect(abs(reloaded.presetRegion.height - 0.60) < 0.001)
    }

    @Test("Filters macOS menu bar, browser tabs, URL bar, Dock, left sidebar, and cookie banners")
    func filtersMacOSAndBrowserChrome() {
        let boxes: [ScreenTextBox] = [
            // macOS top menu bar (midY >= 0.960)
            ScreenTextBox(text: "Chrome File Edit View History Bookmarks Profiles Tab Window Help", boundingBox: CGRect(x: 0.02, y: 0.965, width: 0.58, height: 0.025)),
            ScreenTextBox(text: "Mon Dec 22 12:00 AM", boundingBox: CGRect(x: 0.84, y: 0.965, width: 0.14, height: 0.025)),
            // Browser tab strip & bookmarks bar
            ScreenTextBox(text: "Java Interview Prep", boundingBox: CGRect(x: 0.05, y: 0.915, width: 0.14, height: 0.025)),
            ScreenTextBox(text: "×", boundingBox: CGRect(x: 0.20, y: 0.915, width: 0.015, height: 0.025)),
            ScreenTextBox(text: "New Tab", boundingBox: CGRect(x: 0.23, y: 0.915, width: 0.08, height: 0.025)),
            ScreenTextBox(text: "Search Google or type a URL", boundingBox: CGRect(x: 0.16, y: 0.875, width: 0.25, height: 0.025)),
            // Left navigation sidebar (narrow items to the left of main content)
            ScreenTextBox(text: "Overview", boundingBox: CGRect(x: 0.02, y: 0.72, width: 0.08, height: 0.025)),
            ScreenTextBox(text: "Modules", boundingBox: CGRect(x: 0.02, y: 0.66, width: 0.08, height: 0.025)),
            ScreenTextBox(text: "Quizzes", boundingBox: CGRect(x: 0.02, y: 0.60, width: 0.08, height: 0.025)),
            // Cookie banner & bottom Dock
            ScreenTextBox(text: "Accept all cookies", boundingBox: CGRect(x: 0.30, y: 0.08, width: 0.16, height: 0.025)),
            ScreenTextBox(text: "Finder", boundingBox: CGRect(x: 0.35, y: 0.008, width: 0.06, height: 0.02)),
            // Main content (starts at x = 0.24)
            ScreenTextBox(text: "What is the difference between HashMap and ConcurrentHashMap in Java?", boundingBox: CGRect(x: 0.24, y: 0.68, width: 0.66, height: 0.04)),
            ScreenTextBox(text: "100%", boundingBox: CGRect(x: 0.90, y: 0.965, width: 0.04, height: 0.025))
        ]

        let analysis = ScreenProblemExtractor.analyze(boxes: boxes, presetMode: .display)
        #expect(analysis != nil)
        guard let result = analysis else { return }

        #expect(result.kind == .theory)
        #expect(result.badgeLabel == "Screen • Theory")
        let lower = result.cleanedProblemText.lowercased()
        #expect(lower.contains("hashmap"))
        #expect(lower.contains("concurrenthashmap"))
        #expect(!lower.contains("file edit"))
        #expect(!lower.contains("mon dec"))
        #expect(!lower.contains("new tab"))
        #expect(!lower.contains("search google"))
        #expect(!lower.contains("overview"))
        #expect(!lower.contains("modules"))
        #expect(!lower.contains("accept all cookies"))
        #expect(!lower.contains("finder"))
    }

    @Test("Classifies conceptual SQL/Java questions as theory and strips code and complexity")
    func theoryQuestionNoCodeNoComplexity() {
        let boxes: [ScreenTextBox] = [
            ScreenTextBox(text: "What is the difference between INNER JOIN and LEFT JOIN in SQL?", boundingBox: CGRect(x: 0.08, y: 0.72, width: 0.78, height: 0.04))
        ]

        let analysis = ScreenProblemExtractor.analyze(boxes: boxes, presetMode: .region)
        #expect(analysis != nil)
        guard let result = analysis else { return }

        #expect(result.kind == .theory)
        #expect(result.badgeLabel == "Screen • Theory")

        let messages = PromptBuilder.buildScreenProblemMessages(
            analysis: result,
            memory: RollingConversationMemory(maxRecentTurns: 4)
        )
        #expect(messages[0].content.contains("Do NOT include ANY code block"))
        #expect(messages[0].content.contains("Do NOT include Time Complexity or Space Complexity"))

        // Deterministic sanitizer strips accidental code fence and complexity block
        let rawModelReply = """
        **Direct Answer:** INNER JOIN returns only matching rows, while LEFT JOIN keeps all rows from the left table.

        ```sql
        SELECT * FROM a LEFT JOIN b ON a.id = b.id;
        ```

        **Key Points:**
        - **Unmatched rows:** LEFT JOIN fills missing right-table columns with NULL.

        **Complexity:**
        - **Time Complexity:** `O(N)` - scans rows once.
        - **Space Complexity:** `O(1)` - constant memory.
        """
        let sanitized = AnswerHumanizer.humanizeScreenAnswer(rawModelReply, kind: .theory, isMultiQuestion: false)
        #expect(!sanitized.contains("```"))
        #expect(!sanitized.contains("SELECT * FROM"))
        #expect(!sanitized.lowercased().contains("time complexity"))
        #expect(!sanitized.lowercased().contains("space complexity"))
        #expect(sanitized.contains("INNER JOIN returns only matching rows"))
        #expect(sanitized.contains("Unmatched rows"))
    }

    @Test("Deduplicates repeated on-screen questions and enforces numbered spacing")
    func multiQuestionDeduplicationAndSpacing() {
        let boxes: [ScreenTextBox] = [
            // Header repeat of Q1 (should deduplicate)
            ScreenTextBox(text: "What is the difference between @Component and @Bean in Spring Boot?", boundingBox: CGRect(x: 0.06, y: 0.80, width: 0.82, height: 0.035)),
            // Numbered questions including a duplicate repeat of Q1
            ScreenTextBox(text: "1. What is the difference between @Component and @Bean in Spring Boot?", boundingBox: CGRect(x: 0.06, y: 0.70, width: 0.82, height: 0.035)),
            ScreenTextBox(text: "2. How does Kafka guarantee message ordering within a partition?", boundingBox: CGRect(x: 0.06, y: 0.60, width: 0.82, height: 0.035)),
            ScreenTextBox(text: "3. What is the difference between @Component and @Bean in Spring Boot?", boundingBox: CGRect(x: 0.06, y: 0.50, width: 0.82, height: 0.035)),
            ScreenTextBox(text: "4. Explain optimistic locking vs pessimistic locking in JPA.", boundingBox: CGRect(x: 0.06, y: 0.40, width: 0.82, height: 0.035))
        ]

        let analysis = ScreenProblemExtractor.analyze(boxes: boxes, presetMode: .region)
        #expect(analysis != nil)
        guard let result = analysis else { return }

        #expect(result.isMultiQuestion == true)
        #expect(result.questionCount == 3)
        #expect(result.badgeLabel == "Screen • 3 Qs")
        #expect(result.kind == .theory)

        let compactMultiReply = """
        1. **@Component vs @Bean:** @Component auto-detects classes; @Bean registers objects from factory methods.
        2. **Kafka ordering:** Kafka preserves order only within a single partition using append-only offsets.
        3. **Locking:** Optimistic locking checks a version column on commit; pessimistic locking holds a DB row lock.
        """
        let spaced = AnswerHumanizer.humanizeScreenAnswer(compactMultiReply, kind: .theory, isMultiQuestion: true)
        #expect(spaced.contains("\n\n2. **Kafka ordering:**"))
        #expect(spaced.contains("\n\n3. **Locking:**"))
    }

    @Test("Real Vision OCR extracts all 5 mixed-format questions from multi-question page")
    func realVisionOCRAllFiveQuestions() throws {
        let size = NSSize(width: 1100, height: 640)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        let page = """
        Top 20 Java & Spring Boot Interview Questions

        1. What is the difference between @Component, @Service, and @Repository
        in Spring Boot?

        2. Explain the internal working of HashMap in Java 8

        • Difference between fail-fast and fail-safe iterators

        • How does Kafka maintain ordering across partitions

        Comparable vs Comparator in Java
        """
        (page as NSString).draw(in: NSRect(x: 40, y: 30, width: 1000, height: 580), withAttributes: attrs)
        img.unlockFocus()

        let cgImage = try #require(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let analysis = try ScreenProblemExtractor.analyze(cgImage: cgImage, presetMode: .region)
        #expect(analysis != nil)
        guard let result = analysis else { return }

        #expect(result.kind == .theory)
        #expect(result.isMultiQuestion == true)
        #expect(result.questionCount == 5)
        #expect(result.badgeLabel == "Screen • 5 Qs")
        #expect(!result.cleanedProblemText.lowercased().contains("top 20 java"))
    }

    @Test("Cross-capture deduplication skips already-answered questions and detects fully-answered screens")
    func crossCaptureDeduplication() {
        let initial = ScreenProblemAnalysis(
            kind: .theory,
            detectedLanguage: "theory",
            badgeLabel: "Screen • 3 Qs",
            headline: "1. What is Spring Boot?\n2. HashMap vs ConcurrentHashMap\n3. What is idempotency?",
            cleanedProblemText: "1. What is Spring Boot?\n2. HashMap vs ConcurrentHashMap\n3. What is idempotency?",
            memorySummaryText: "summary",
            uniqueQuestions: [
                "What is Spring Boot?",
                "HashMap vs ConcurrentHashMap",
                "What is idempotency?"
            ]
        )

        let answeredNorms = [
            ScreenProblemExtractor.canonicalQuestionNorm("What is Spring Boot?"),
            ScreenProblemExtractor.canonicalQuestionNorm("HashMap vs ConcurrentHashMap")
        ]

        let partial = initial.filteringOutAnsweredQuestions(answeredNorms)
        #expect(partial.skippedCount == 2)
        #expect(partial.totalDetected == 3)
        #expect(partial.filtered != nil)
        #expect(partial.filtered?.questionCount == 1)
        #expect(partial.filtered?.cleanedProblemText.contains("idempotency") == true)
        #expect(partial.filtered?.cleanedProblemText.contains("Spring Boot") == false)

        let allAnsweredNorms = answeredNorms + [ScreenProblemExtractor.canonicalQuestionNorm("What is idempotency?")]
        let noneLeft = initial.filteringOutAnsweredQuestions(allAnsweredNorms)
        #expect(noneLeft.filtered == nil)
        #expect(noneLeft.skippedCount == 3)
    }

    @Test("AnswerHumanizer preserves prose inside markdown/text fences on theory answers")
    func theoryPreservesMarkdownFenceProse() {
        let wrapped = """
        ```markdown
        **Direct Answer:** Spring Boot auto-configures beans based on classpath dependencies.

        **Complexity:**
        - **Time Complexity:** `O(1)`
        ```
        """
        let sanitized = AnswerHumanizer.humanizeScreenAnswer(wrapped, kind: .theory, isMultiQuestion: false)
        #expect(!sanitized.contains("```"))
        #expect(sanitized.contains("Spring Boot auto-configures beans"))
        #expect(!sanitized.lowercased().contains("time complexity"))
    }
}
