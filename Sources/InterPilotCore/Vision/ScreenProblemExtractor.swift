import CoreGraphics
import Foundation
import Vision

public enum ScreenProblemKind: String, Sendable, Equatable, Codable {
    case coding
    case sql
    case theory
}

public struct ScreenTextBox: Sendable, Equatable {
    public let text: String
    /// Vision normalized bounding box (origin at bottom-left, range `[0, 1]`).
    public let boundingBox: CGRect

    public init(text: String, boundingBox: CGRect) {
        self.text = text
        self.boundingBox = boundingBox
    }
}

public struct ScreenProblemAnalysis: Sendable, Equatable {
    public let kind: ScreenProblemKind
    public let detectedLanguage: String
    public let badgeLabel: String
    public let headline: String
    public let cleanedProblemText: String
    public let memorySummaryText: String
    public let uniqueQuestions: [String]

    public var questionCount: Int {
        max(1, uniqueQuestions.count)
    }

    public var isMultiQuestion: Bool {
        uniqueQuestions.count >= 2
    }

    public init(
        kind: ScreenProblemKind,
        detectedLanguage: String,
        badgeLabel: String,
        headline: String,
        cleanedProblemText: String,
        memorySummaryText: String,
        uniqueQuestions: [String] = []
    ) {
        self.kind = kind
        self.detectedLanguage = detectedLanguage
        self.badgeLabel = badgeLabel
        self.headline = headline
        self.cleanedProblemText = cleanedProblemText
        self.memorySummaryText = memorySummaryText
        self.uniqueQuestions = uniqueQuestions
    }
}

public enum ScreenProblemExtractor {
    private static let noiseTokens: Set<String> = [
        "run", "submit", "editorial", "solutions", "solution", "submissions",
        "discuss", "description", "auto", "saved", "testcase", "test result",
        "test cases", "console", "reset", "debugger", "debug", "upgrade",
        "premium", "sign in", "log in", "login", "sign up", "signup", "register",
        "subscribe", "subscribed", "share", "copy", "like", "dislike", "save",
        "accepted", "wrong answer", "runtime", "memory", "easy", "medium", "hard",
        "topics", "companies", "hint", "hints", "similar questions", "notes",
        "new tab", "all bookmarks", "bookmarks", "history", "downloads",
        "extensions", "profiles", "settings", "preferences", "help", "back",
        "forward", "reload", "refresh", "home", "dashboard", "explore",
        "problems", "contest", "interview", "store", "menu", "search",
        "ask", "ask anything", "copilot", "notifications", "inbox", "profile",
        "account", "close", "minimize", "maximize", "cancel", "ok", "done",
        "next", "previous", "prev", "skip", "flag", "finish", "exit"
    ]

    private static let menuBarTokens: Set<String> = [
        "apple", "chrome", "safari", "firefox", "arc", "edge", "brave", "opera", "code",
        "file", "edit", "view", "insert", "format", "tools", "extensions",
        "history", "bookmarks", "profiles", "tab", "window", "help",
        "selection", "go", "terminal", "navigate", "refactor", "build", "debug", "run"
    ]

    private static let twoWordMenuPairs: Set<String> = [
        "file edit", "edit view", "view history", "history bookmarks",
        "bookmarks profiles", "profiles tab", "tab window", "window help",
        "edit selection", "selection view", "terminal help", "format tools",
        "tools extensions"
    ]

    private static let chromePhrases: [String] = [
        "search google or type a url",
        "search or enter website name",
        "search or enter address",
        "you are screen sharing",
        "you're screen sharing",
        "stop sharing",
        "stop share",
        "show transcript",
        "hide transcript",
        "turn on captions",
        "turn off captions",
        "accept all cookies",
        "accept cookies",
        "manage cookies",
        "reject all",
        "cookie preferences",
        "we use cookies",
        "privacy policy",
        "terms of service",
        "terms of use",
        "all rights reserved",
        "time remaining",
        "mark for review",
        "clear response",
        "previous question",
        "next question",
        "save & next",
        "save and next",
        "submit test",
        "end test",
        "leave meeting",
        "mute my audio",
        "start video",
        "stop video",
        "share screen",
        "raise hand",
        "open in app",
        "drag tab",
        "all bookmarks",
        "reading list",
        "show side panel",
        "customize chrome"
    ]

    private static let nonQuestionNumberPrefixes: Set<String> = [
        "example", "input", "output", "explanation", "constraint", "constraints",
        "step", "case", "note", "notes", "follow up", "followup", "table",
        "sample", "hint", "test", "expected", "actual", "figure", "fig"
    ]

    private static let questionLeadVerbs: [String] = [
        "explain ", "describe ", "compare ", "differentiate ", "difference between ",
        "differences between ", "distinguish between ", "contrast ",
        "what is ", "what are ", "what does ", "what happens ", "what will ",
        "how does ", "how do ", "how would ", "how can ", "how to ", "how is ", "how are ",
        "why is ", "why are ", "why does ", "why do ", "why would ", "why should ",
        "when should ", "when would ", "when is ", "when do ",
        "which ", "walk me through ", "list ", "name ", "define ",
        "write a ", "write an ", "write your ", "implement ", "design ", "find ", "calculate ",
        "can we ", "can you ", "could you ", "is it ", "are there ", "does "
    ]

    public static func extractBoxes(from cgImage: CGImage) throws -> [ScreenTextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return ScreenTextBox(text: trimmed, boundingBox: obs.boundingBox)
        }
    }

    public static func analyze(
        cgImage: CGImage,
        presetMode: ScreenCapturePresetMode = .region
    ) throws -> ScreenProblemAnalysis? {
        let boxes = try extractBoxes(from: cgImage)
        return analyze(boxes: boxes, presetMode: presetMode)
    }

    public static func analyze(
        boxes: [ScreenTextBox],
        presetMode: ScreenCapturePresetMode = .region
    ) -> ScreenProblemAnalysis? {
        // 1. Spatial filtering for macOS menu bar, Dock, browser tab/URL chrome, and narrow sidebars
        let spatiallyFiltered = filterSpatialChrome(boxes: boxes, presetMode: presetMode)

        // 2. Lexical filtering for borders, URLs, menus, clock/battery, icon glyphs, and line numbers
        let filteredBoxes = spatiallyFiltered.filter { box in
            !isBorderOrChromeArtifact(box.text) && !isLexicalChrome(box.text)
        }
        guard !filteredBoxes.isEmpty else { return nil }

        let bodyBoxes = filteredBoxes.filter { $0.boundingBox.midY < 0.88 }
        let orderedLines: [String]
        if let splitX = detectTwoPaneSplitX(in: bodyBoxes) {
            let leftPane = bodyBoxes.filter { $0.boundingBox.midX < splitX }
            let rightPane = bodyBoxes.filter { $0.boundingBox.midX >= splitX }
            orderedLines = assembleLines(leftPane) + assembleLines(rightPane)
        } else {
            orderedLines = assembleLines(filteredBoxes)
        }

        let rawCleanedLines = orderedLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isNoiseLine($0) && !isLexicalChrome($0) }

        // 3. Drop repeated single-line headings (e.g. title duplicated in breadcrumb/header and body)
        let cleanedLines = deduplicateRepeatedLines(rawCleanedLines)
        guard !cleanedLines.isEmpty else { return nil }

        let joinedFull = cleanedLines.joined(separator: "\n")
        guard joinedFull.count >= 12 else { return nil }

        // 4. Segment & deduplicate distinct questions on the screen
        let uniqueQuestions = extractUniqueQuestions(from: cleanedLines)

        let rawTextForClassify = joinedFull.count > 3400
            ? String(joinedFull.prefix(3400))
            : joinedFull
        let (kind, language) = classify(text: rawTextForClassify, uniqueQuestions: uniqueQuestions)

        // For multi-question screens without schema/code implementation blocks, pass the clean deduplicated
        // numbered list so the LLM answers every unique question exactly once with clean numbering.
        let problemText: String
        if uniqueQuestions.count >= 2 && kind == .theory {
            let numbered = uniqueQuestions.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            problemText = numbered.count > 3400 ? String(numbered.prefix(3400)) : numbered
        } else if uniqueQuestions.count >= 2 {
            // Preserve schema/code context lines while removing duplicate question repeats
            let numbered = uniqueQuestions.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            let contextLines = cleanedLines.filter { line in
                let stripped = stripLeadingQuestionNumber(line)
                guard !stripped.isEmpty else { return false }
                let norm = QuestionDetector.normalize(stripped)
                return !uniqueQuestions.contains { q in
                    let qNorm = QuestionDetector.normalize(q)
                    return isSameQuestion(normA: norm, normB: qNorm) || qNorm.contains(norm)
                }
            }
            let combined = contextLines.isEmpty
                ? numbered
                : numbered + "\n\nContext / Schema / Starter:\n" + contextLines.joined(separator: "\n")
            problemText = combined.count > 3400 ? String(combined.prefix(3400)) : combined
        } else {
            problemText = rawTextForClassify
        }

        let badgeLabel: String
        if uniqueQuestions.count >= 2 {
            badgeLabel = "Screen • \(uniqueQuestions.count) Qs"
        } else {
            switch kind {
            case .sql: badgeLabel = "Screen • SQL"
            case .coding: badgeLabel = "Screen • Code"
            case .theory: badgeLabel = "Screen • Theory"
            }
        }

        let headline: String
        if uniqueQuestions.count >= 2 {
            let first = uniqueQuestions[0]
            let clippedFirst = first.count > 68 ? String(first.prefix(67)) + "…" : first
            headline = "\(uniqueQuestions.count) Questions: \(clippedFirst)"
        } else {
            headline = buildHeadline(from: cleanedLines, kind: kind)
        }

        let memorySummary = buildMemorySummary(
            headline: headline,
            text: problemText,
            kind: kind,
            language: language,
            questionCount: uniqueQuestions.count
        )

        return ScreenProblemAnalysis(
            kind: kind,
            detectedLanguage: language,
            badgeLabel: badgeLabel,
            headline: headline,
            cleanedProblemText: problemText,
            memorySummaryText: memorySummary,
            uniqueQuestions: uniqueQuestions
        )
    }

    // MARK: - Spatial Chrome Filtering

    private static func filterSpatialChrome(
        boxes: [ScreenTextBox],
        presetMode: ScreenCapturePresetMode
    ) -> [ScreenTextBox] {
        guard !boxes.isEmpty else { return [] }

        var remaining = boxes

        if presetMode == .display {
            // macOS system menu bar & bottom Dock strip
            remaining = remaining.filter { box in
                if box.boundingBox.midY >= 0.960 {
                    return false
                }
                if box.boundingBox.midY <= 0.028 {
                    let hasSentencePunct = box.text.contains("?") || box.text.contains(".") || box.text.contains(";")
                    if !hasSentencePunct && box.text.split(separator: " ").count <= 3 {
                        return false
                    }
                }
                return true
            }
        }

        // Top browser chrome band (tab strip, omnibox/URL bar, bookmarks bar)
        if presetMode == .display || presetMode == .window {
            let topBandCutoff: CGFloat = presetMode == .display ? 0.855 : 0.885
            let topBoxes = remaining.filter { $0.boundingBox.midY >= topBandCutoff }
            let bodyBoxes = remaining.filter { $0.boundingBox.midY < topBandCutoff }
            let topRows = groupIntoRows(topBoxes)

            var keptTop: [ScreenTextBox] = []
            for row in topRows {
                let rowText = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                    .map(\.text)
                    .joined(separator: " ")
                let lowerRow = rowText.lowercased()
                let isBrowserSuffix = lowerRow.contains("- google chrome")
                    || lowerRow.contains("- safari")
                    || lowerRow.contains("- arc")
                    || lowerRow.contains("- firefox")
                    || lowerRow.contains("- microsoft edge")
                    || lowerRow.contains("- brave")
                let isMultiChipBar = row.count >= 3
                    && row.allSatisfy { !$0.text.contains("?") && $0.text.split(separator: " ").count <= 4 }
                let hasTabCloseGlyph = row.contains { $0.text == "×" || $0.text == "+" || $0.text == "x" } && row.count >= 2
                let isTopChrome = isBrowserSuffix || isMultiChipBar || hasTabCloseGlyph || isLexicalChrome(rowText)

                if !isTopChrome {
                    keptTop.append(contentsOf: row)
                }
            }
            remaining = keptTop + bodyBoxes

            // Narrow left navigation sidebar filter (only when main body clearly starts rightward)
            let mainContentCandidates = remaining.filter { box in
                box.boundingBox.width >= 0.25
                    || box.text.contains("?")
                    || box.text.split(separator: " ").count >= 6
            }
            if !mainContentCandidates.isEmpty,
               let mainLeftX = mainContentCandidates.map(\.boundingBox.minX).min(),
               mainLeftX >= 0.17 {
                let leftSidebarCandidates = remaining.filter { box in
                    box.boundingBox.maxX <= mainLeftX - 0.02
                        && !box.text.contains("?")
                        && box.text.split(separator: " ").count < 6
                }
                if mainContentCandidates.count >= 2 || leftSidebarCandidates.count >= 2 {
                    remaining = remaining.filter { box in
                        if box.boundingBox.maxX <= mainLeftX - 0.02 {
                            let isQuestionOrWide = box.text.contains("?") || box.text.split(separator: " ").count >= 6
                            return isQuestionOrWide
                        }
                        return true
                    }
                }
            }
        }

        return remaining
    }

    // MARK: - Layout Reconstruction

    private static func detectTwoPaneSplitX(in boxes: [ScreenTextBox]) -> CGFloat? {
        guard boxes.count >= 6 else { return nil }

        var bestX: CGFloat?
        var bestScore = 0

        for step in stride(from: 0.38, through: 0.62, by: 0.02) {
            let x = CGFloat(step)
            let crossing = boxes.filter { $0.boundingBox.minX < x - 0.01 && $0.boundingBox.maxX > x + 0.01 }.count
            guard crossing == 0 else { continue }

            let left = boxes.filter { $0.boundingBox.maxX <= x + 0.01 }
            let right = boxes.filter { $0.boundingBox.minX >= x - 0.01 }
            guard left.count >= 3, right.count >= 2 else { continue }

            // Guard against treating a 2-column SQL schema table (Column | Type) as two IDE panes.
            let leftProseCount = left.filter { box in
                box.boundingBox.width > 0.18 || box.text.split(separator: " ").count >= 3
            }.count
            guard leftProseCount >= 2 else { continue }

            let rightHasCodeOrMultiWord = right.contains { box in
                let lower = box.text.lowercased()
                return box.text.split(separator: " ").count >= 2
                    || box.text.contains("{")
                    || box.text.contains("(")
                    || box.text.contains("--")
                    || box.text.contains("//")
                    || lower.contains("class ")
                    || lower.contains("def ")
                    || lower.contains("function ")
                    || lower.contains("select")
                    || lower.contains("postgresql")
                    || lower.contains("mysql")
                    || lower.contains("java")
                    || lower.contains("python")
            }
            guard rightHasCodeOrMultiWord else { continue }

            let score = min(left.count, right.count)
            if score > bestScore {
                bestScore = score
                bestX = x
            }
        }
        return bestX
    }

    private static func groupIntoRows(_ boxes: [ScreenTextBox]) -> [[ScreenTextBox]] {
        guard !boxes.isEmpty else { return [] }
        let sorted = boxes.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[ScreenTextBox]] = []

        for box in sorted {
            if let rowIndex = rows.firstIndex(where: { row in
                let avgMidY = row.map(\.boundingBox.midY).reduce(0, +) / CGFloat(row.count)
                let avgHeight = max(0.012, row.map(\.boundingBox.height).reduce(0, +) / CGFloat(row.count))
                return abs(box.boundingBox.midY - avgMidY) <= avgHeight * 0.58
            }) {
                rows[rowIndex].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows
    }

    private static func assembleLines(_ boxes: [ScreenTextBox]) -> [String] {
        groupIntoRows(boxes).map { row in
            let ordered = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var line = ""
            for (index, item) in ordered.enumerated() {
                if index > 0 {
                    let gap = item.boundingBox.minX - ordered[index - 1].boundingBox.maxX
                    line += gap > 0.025 ? " | " : " "
                }
                line += item.text
            }
            return line
        }
    }

    // MARK: - Noise & Chrome Filtering

    private static func isBorderOrChromeArtifact(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        // Single-character icon glyph / symbol artifacts (keep digits/letters? only drop punctuation/symbols)
        if trimmed.count == 1 {
            let scalar = trimmed.unicodeScalars.first!
            if !CharacterSet.alphanumerics.contains(scalar) {
                return true
            }
            // Single stray lowercase/uppercase UI icons like "Q", "×", "≡"
            if trimmed == "×" || trimmed == "≡" || trimmed == "☰" || trimmed == "⋮" || trimmed == "⋯" {
                return true
            }
        }

        // Pure ASCII table/box border lines (e.g. "+---+---+", "|", "---")
        let borderChars = CharacterSet(charactersIn: "+-_|=—–·•▪▸▾►‹›«»←→↑↓⌘⇧⌥⌃ ")
        if trimmed.unicodeScalars.allSatisfy({ borderChars.contains($0) }) {
            return true
        }

        // Bare 1-3 digit IDE gutter line numbers (e.g. "1", "12", "104")
        if trimmed.range(of: #"^\d{1,3}$"#, options: .regularExpression) != nil {
            return true
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") || lower.hasPrefix("chrome://") || lower.hasPrefix("safari://") {
            return true
        }

        return false
    }

    private static func isLexicalChrome(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()

        // URLs & domain-header lines
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") || lower.hasPrefix("chrome://") {
            return true
        }
        if isLikelyDomainOrURLBar(lower) {
            return true
        }

        // macOS clock / date / battery status lines (e.g., "Mon Dec 22 12:00 AM", "98%", "2:15 / 14:30")
        if lower.range(of: #"^(mon|tue|wed|thu|fri|sat|sun)\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\s+\d{1,2}"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^\d{1,3}%$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^\d{1,2}:\d{2}(\s*/\s*\d{1,2}:\d{2})?(\s*(am|pm))?$"#, options: .regularExpression) != nil {
            return true
        }

        // Explicit browser / video-call / cookie / quiz chrome phrases
        for phrase in chromePhrases where lower.contains(phrase) {
            if !lower.contains("?") || trimmed.split(separator: " ").count <= 8 {
                return true
            }
        }

        // macOS / app menu bar sequences (e.g. " Chrome File Edit View History Bookmarks Profiles Tab Window Help")
        let words = QuestionDetector.normalize(trimmed).split(separator: " ").map(String.init)
        if !words.isEmpty && words.count <= 16 && !trimmed.contains("?") {
            let menuHits = words.filter { menuBarTokens.contains($0) }.count
            if menuHits >= 3 {
                return true
            }
            for pair in twoWordMenuPairs where words.joined(separator: " ").contains(pair) {
                return true
            }
        }

        // Breadcrumbs like "Home > Java > Collections"
        if trimmed.components(separatedBy: " > ").count >= 3 && !trimmed.contains("?") {
            return true
        }

        return false
    }

    private static func isLikelyDomainOrURLBar(_ lower: String) -> Bool {
        let stripped = lower.replacingOccurrences(of: " | ", with: " ").trimmingCharacters(in: .whitespaces)
        if stripped.contains("?") || stripped.split(separator: " ").count > 4 {
            return false
        }
        let pattern = #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|io|dev|ai|edu|gov|co|in|uk)(/[^\s]*)?$"#
        return stripped.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isNoiseLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if noiseTokens.contains(lower) {
            return true
        }
        let parts = lower.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 1 && parts.allSatisfy({ noiseTokens.contains($0) || $0.isEmpty }) {
            return true
        }
        return false
    }

    // MARK: - Line & Question Deduplication

    private static func deduplicateRepeatedLines(_ lines: [String]) -> [String] {
        var result: [String] = []
        var seenShortNorms: [String] = []

        for line in lines {
            let norm = QuestionDetector.normalize(stripLeadingQuestionNumber(line))
            guard !norm.isEmpty else { continue }

            // Preserve short table/schema rows (e.g. "id | int", "salary | int") which can repeat across tables
            if norm.split(separator: " ").count <= 2 && line.contains(" | ") {
                result.append(line)
                continue
            }

            let isDup = seenShortNorms.contains { existing in
                if existing == norm { return true }
                if norm.count >= 18 && existing.count >= 18 {
                    return QuestionDetector.normalizedSimilarity(existing, norm) >= 0.86
                }
                return false
            }
            if !isDup {
                result.append(line)
                seenShortNorms.append(norm)
            }
        }
        return result
    }

    private static func extractUniqueQuestions(from lines: [String]) -> [String] {
        var candidates: [String] = []
        var currentBuffer = ""

        func flushBuffer() {
            let cleaned = stripLeadingQuestionNumber(currentBuffer)
                .replacingOccurrences(of: " | ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count >= 10 {
                candidates.append(cleaned)
            }
            currentBuffer = ""
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if let numberedBody = extractNumberedQuestionBody(from: line) {
                flushBuffer()
                currentBuffer = numberedBody
                if numberedBody.contains("?") && numberedBody.count >= 18 {
                    flushBuffer()
                }
                continue
            }

            let lower = line.lowercased()
            let startsWithQuestionVerb = questionLeadVerbs.contains { lower.hasPrefix($0) }
            let endsWithQuestionMark = line.hasSuffix("?") || line.contains("?")

            if !currentBuffer.isEmpty {
                let bufLooksFinished = currentBuffer.hasSuffix("?") || currentBuffer.hasSuffix(".") || currentBuffer.hasSuffix(":")
                if startsWithQuestionVerb && bufLooksFinished {
                    flushBuffer()
                    currentBuffer = line
                    if endsWithQuestionMark {
                        flushBuffer()
                    }
                } else {
                    currentBuffer += " " + line
                    if endsWithQuestionMark {
                        flushBuffer()
                    }
                }
            } else if startsWithQuestionVerb || (endsWithQuestionMark && line.split(separator: " ").count >= 3) {
                currentBuffer = line
                if endsWithQuestionMark {
                    flushBuffer()
                }
            }
        }
        flushBuffer()

        // Split any single buffer that accidentally packed two "?" questions back-to-back
        var splitCandidates: [String] = []
        for cand in candidates {
            let parts = splitMultipleInlineQuestions(cand)
            splitCandidates.append(contentsOf: parts)
        }

        // Deduplicate on-screen questions (keep the fuller wording when one is a shorter header repeat)
        var unique: [String] = []
        var uniqueNorms: [String] = []
        for cand in splitCandidates {
            let norm = QuestionDetector.normalize(cand)
            guard norm.split(separator: " ").count >= 3 else { continue }

            if let matchIdx = uniqueNorms.firstIndex(where: { isSameQuestion(normA: $0, normB: norm) }) {
                if cand.count > unique[matchIdx].count + 4 {
                    unique[matchIdx] = cand
                    uniqueNorms[matchIdx] = norm
                }
                continue
            }
            unique.append(cand)
            uniqueNorms.append(norm)
        }

        return unique
    }

    private static func extractNumberedQuestionBody(from line: String) -> String? {
        // Matches: "1. ...", "2) ...", "Q1: ...", "Q2. ...", "Question 3: ..."
        let pattern = #"^(?:(?:question|q)\s*(\d{1,2})\s*[:.)\-]|(\d{1,2})\s*[:.)])\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.range(at: 3).location != NSNotFound else {
            return nil
        }
        let body = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count >= 8 else { return nil }

        // Exclude LeetCode numbered problem titles like "185. Department Top Three Salaries" if only a short title
        // unless it looks like a real question, and exclude "Example 1:" etc.
        let lowerBody = body.lowercased()
        for prefix in nonQuestionNumberPrefixes where lowerBody.hasPrefix(prefix) {
            return nil
        }
        let startsWithVerb = questionLeadVerbs.contains { lowerBody.hasPrefix($0) }
        if !body.contains("?") && !startsWithVerb {
            // Only treat as a numbered question if it reads like a substantive prompt (5+ words)
            if body.split(separator: " ").count < 5 {
                return nil
            }
        }
        return body
    }

    private static func stripLeadingQuestionNumber(_ text: String) -> String {
        let pattern = #"^(?:(?:question|q)\s*\d{1,2}\s*[:.)\-]|\d{1,2}\s*[:.)])\s+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitMultipleInlineQuestions(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.filter({ $0 == "?" }).count >= 2 else { return [trimmed] }

        var parts: [String] = []
        var current = ""
        for char in trimmed {
            current.append(char)
            if char == "?" {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if piece.count >= 10 {
                    parts.append(piece)
                }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.count >= 12 {
            parts.append(tail)
        }
        return parts.isEmpty ? [trimmed] : parts
    }

    private static func isSameQuestion(normA: String, normB: String) -> Bool {
        if normA == normB { return true }
        if QuestionDetector.normalizedSimilarity(normA, normB) >= 0.82 {
            return true
        }
        let dice = contentTokenDice(normA, normB)
        return dice >= 0.85
    }

    private static func contentTokenDice(_ a: String, _ b: String) -> Double {
        let stop: Set<String> = [
            "the", "a", "an", "is", "are", "was", "were", "in", "on", "of", "to", "for",
            "and", "or", "with", "what", "how", "why", "can", "you", "your", "do", "does",
            "between", "about", "explain", "describe", "question", "please"
        ]
        let setA = Set(a.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stop.contains($0) })
        let setB = Set(b.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stop.contains($0) })
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let overlap = setA.intersection(setB).count
        return (2.0 * Double(overlap)) / Double(setA.count + setB.count)
    }

    // MARK: - 3-Way Classification (Theory / Coding / SQL) & Summaries

    private static func classify(text: String, uniqueQuestions: [String]) -> (ScreenProblemKind, String) {
        let lower = text.lowercased()

        // Concrete SQL implementation / schema markers (NOT conceptual SQL theory terms like "JOIN" or "WHERE")
        var sqlImplScore = 0
        let sqlMarkers: [(String, Int)] = [
            ("table:", 5),
            ("column name", 5),
            ("create table", 6),
            ("write a sql", 6),
            ("write an sql", 6),
            ("write your postgresql", 7),
            ("write your mysql", 7),
            ("write an oracle", 7),
            ("write a t-sql", 7),
            ("write a query", 6),
            ("write a sql query", 6),
            ("-- write your", 6),
            ("sql query to", 5),
            ("primary key", 2),
            ("foreign key", 2),
            ("varchar", 2),
            ("departmentid", 2)
        ]
        for (marker, weight) in sqlMarkers where lower.contains(marker) {
            sqlImplScore += weight
        }
        if lower.contains("table:") && lower.contains("write a solution") {
            sqlImplScore += 5
        }
        if lower.range(of: #"\bselect\b[\s\S]{0,160}\bfrom\b"#, options: .regularExpression) != nil {
            sqlImplScore += 5
        }

        // Concrete Coding / Algorithm / Starter-Code markers
        var codeImplScore = 0
        let codeMarkers: [(String, Int)] = [
            ("class solution", 7),
            ("public class ", 6),
            ("public int", 6),
            ("public string", 6),
            ("public boolean", 6),
            ("public list", 6),
            ("public void", 6),
            ("def ", 6),
            ("function ", 6),
            ("#include", 7),
            ("vector<", 6),
            ("func ", 5),
            ("input:", 4),
            ("output:", 4),
            ("constraints:", 4),
            ("example 1", 4),
            ("nums[", 4),
            ("return the indices", 5),
            ("write a function", 6),
            ("write a program", 6),
            ("write a method", 6),
            ("implement a", 5),
            ("implement the", 5),
            ("complete the function", 6),
            ("output of the following", 5)
        ]
        for (marker, weight) in codeMarkers where lower.contains(marker) {
            codeImplScore += weight
        }

        if sqlImplScore >= 5 && sqlImplScore > codeImplScore {
            let dialect: String
            if lower.contains("postgresql") || lower.contains("postgres") {
                dialect = "postgresql"
            } else if lower.contains("mysql") {
                dialect = "mysql"
            } else {
                dialect = "sql"
            }
            return (.sql, dialect)
        }

        if codeImplScore >= 4 && codeImplScore >= sqlImplScore {
            let language: String
            if lower.contains("python") || lower.contains("def ") {
                language = "python"
            } else if lower.contains("typescript") || lower.contains(": number[]") || lower.contains(": string") {
                language = "typescript"
            } else if lower.contains("javascript") || lower.contains("function ") || lower.contains("const ") {
                language = "javascript"
            } else if lower.contains("c++") || lower.contains("#include") || lower.contains("vector<") {
                language = "cpp"
            } else if lower.contains("golang") || lower.contains("func ") {
                language = "go"
            } else {
                language = "java"
            }
            return (.coding, language)
        }

        // Conceptual / architectural / comparison / general interview questions -> Theory (no code, no complexity)
        return (.theory, "theory")
    }

    private static func buildHeadline(from lines: [String], kind: ScreenProblemKind) -> String {
        for line in lines {
            let clean = line
                .replacingOccurrences(of: " | ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 6 {
                if clean.count > 95 {
                    return String(clean.prefix(94)) + "…"
                }
                return clean
            }
        }
        switch kind {
        case .sql: return "SQL Query Question"
        case .coding: return "Coding Question"
        case .theory: return "Theory Question"
        }
    }

    private static func buildMemorySummary(
        headline: String,
        text: String,
        kind: ScreenProblemKind,
        language: String,
        questionCount: Int
    ) -> String {
        let prefix: String
        if questionCount >= 2 {
            prefix = "[Screen \(questionCount) Qs - \(kind.rawValue)]"
        } else {
            switch kind {
            case .sql: prefix = "[Screen SQL - \(language)]"
            case .coding: prefix = "[Screen Coding - \(language)]"
            case .theory: prefix = "[Screen Theory]"
            }
        }
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let body = singleLine.count > 380 ? String(singleLine.prefix(379)) + "…" : singleLine
        return "\(prefix) \(headline): \(body)"
    }
}
