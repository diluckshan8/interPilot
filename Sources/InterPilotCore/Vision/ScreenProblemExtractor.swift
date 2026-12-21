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

    /// Removes questions that were already answered in earlier captures of the same session.
    /// Returns `nil` for `filtered` when every detected question on screen was already answered.
    public func filteringOutAnsweredQuestions(
        _ answeredNorms: [String]
    ) -> (filtered: ScreenProblemAnalysis?, skippedCount: Int, totalDetected: Int) {
        let candidates: [String] = uniqueQuestions.isEmpty ? [headline] : uniqueQuestions
        let total = max(1, candidates.count)
        guard !answeredNorms.isEmpty else {
            return (self, 0, total)
        }

        let remaining = candidates.filter { question in
            !ScreenProblemExtractor.isDuplicateQuestion(question, againstNormalized: answeredNorms)
        }
        let skipped = candidates.count - remaining.count

        if remaining.isEmpty {
            return (nil, total, total)
        }
        if skipped == 0 {
            return (self, 0, total)
        }

        // Rebuild cleanly with only the new, unanswered questions re-numbered 1..K
        let newText: String
        let newHeadline: String
        let newBadge: String

        if remaining.count >= 2 {
            newText = remaining.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            newHeadline = remaining.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            newBadge = "Screen • \(remaining.count) Qs"
        } else {
            newText = remaining[0]
            newHeadline = remaining[0].count > 110 ? String(remaining[0].prefix(109)) + "…" : remaining[0]
            switch kind {
            case .sql: newBadge = "Screen • SQL"
            case .coding: newBadge = "Screen • Code"
            case .theory: newBadge = "Screen • Theory"
            }
        }

        let (reclassifiedKind, reclassifiedLang) = ScreenProblemExtractor.classifyPublic(
            text: newText,
            uniqueQuestions: remaining
        )
        let summaryPrefix = remaining.count >= 2
            ? "[Screen \(remaining.count) Qs - \(reclassifiedKind.rawValue)]"
            : "[Screen \(reclassifiedKind.rawValue)]"
        let singleLine = newText.replacingOccurrences(of: "\n", with: " ")
        let clipped = singleLine.count > 380 ? String(singleLine.prefix(379)) + "…" : singleLine

        let updated = ScreenProblemAnalysis(
            kind: reclassifiedKind,
            detectedLanguage: reclassifiedLang,
            badgeLabel: newBadge,
            headline: newHeadline,
            cleanedProblemText: newText,
            memorySummaryText: "\(summaryPrefix) \(clipped)",
            uniqueQuestions: remaining
        )
        return (updated, skipped, total)
    }
}

public enum ScreenProblemExtractor {
    private struct AssembledRow {
        let text: String
        let minY: CGFloat
        let maxY: CGFloat
        let height: CGFloat
    }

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
        "sample", "hint", "test", "expected", "actual", "figure", "fig", "answer", "ans"
    ]

    private static let questionLeadVerbs: [String] = [
        "explain ", "describe ", "compare ", "differentiate ", "difference between ",
        "differences between ", "distinguish between ", "contrast ",
        "what is ", "what are ", "what does ", "what happens ", "what will ", "what's ",
        "how does ", "how do ", "how would ", "how can ", "how to ", "how is ", "how are ",
        "why is ", "why are ", "why does ", "why do ", "why would ", "why should ",
        "when should ", "when would ", "when is ", "when do ",
        "which ", "walk me through ", "list ", "name ", "define ",
        "write a ", "write an ", "write your ", "implement ", "design ", "find ", "calculate ",
        "can we ", "can you ", "could you ", "is it ", "are there ", "does ", "do you "
    ]

    private static let trailingContinuationWords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "to", "for", "and", "or", "with", "between",
        "from", "by", "as", "is", "are", "that", "which", "using", "about", "into", "over"
    ]

    private static let bulletChars: Set<Character> = [
        "•", "●", "○", "▪", "▸", "►", "➤", "→", "·"
    ]

    // MARK: - Public API

    public static func canonicalQuestionNorm(_ text: String) -> String {
        QuestionDetector.normalize(stripLeadingListMarker(text))
    }

    public static func isDuplicateQuestion(_ candidateText: String, againstNormalized existingNorms: [String]) -> Bool {
        let norm = canonicalQuestionNorm(candidateText)
        guard !norm.isEmpty else { return false }
        return existingNorms.contains { isSameQuestion(normA: $0, normB: norm) }
    }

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

        // 2. Lexical filtering (keeps standalone digits until AFTER row assembly so "1" pairs with its question)
        let filteredBoxes = spatiallyFiltered.filter { box in
            !isBorderOrChromeArtifact(box.text) && !isLexicalChrome(box.text)
        }
        guard !filteredBoxes.isEmpty else { return nil }

        // 3. Reconstruct reading order (including top heading + two-pane split when applicable)
        let bodyBoxes = filteredBoxes.filter { $0.boundingBox.midY < 0.80 }
        let topHeadingBoxes = filteredBoxes.filter { $0.boundingBox.midY >= 0.80 }
        let orderedRows: [AssembledRow]
        if let splitX = detectTwoPaneSplitX(in: bodyBoxes) {
            let leftPane = bodyBoxes.filter { $0.boundingBox.midX < splitX }
            let rightPane = bodyBoxes.filter { $0.boundingBox.midX >= splitX }
            orderedRows = assembleRows(topHeadingBoxes) + assembleRows(leftPane) + assembleRows(rightPane)
        } else {
            orderedRows = assembleRows(filteredBoxes)
        }

        // Now drop noise lines (including standalone bare 1-3 digit IDE gutter line numbers)
        let rawCleanedRows = orderedRows.filter { row in
            let t = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && !isNoiseLine(t) && !isLexicalChrome(t)
        }

        // 4. Drop repeated single-line headings
        let cleanedRows = deduplicateRepeatedRows(rawCleanedRows)
        guard !cleanedRows.isEmpty else { return nil }

        let cleanedLines = cleanedRows.map(\.text)
        let joinedFull = cleanedLines.joined(separator: "\n")
        guard joinedFull.count >= 12 else { return nil }

        // 5. Extract & deduplicate distinct questions using markers + visual paragraph gaps
        let rawQuestions = extractUniqueQuestions(from: cleanedRows)

        let rawTextForClassify = joinedFull.count > 3400
            ? String(joinedFull.prefix(3400))
            : joinedFull
        let (kind, language) = classify(text: rawTextForClassify, uniqueQuestions: rawQuestions)

        // Keep single coding/SQL implementation problems intact unless 2+ explicit questions appear
        let hasMultipleExplicitQuestions = rawQuestions.count >= 2 && (
            kind == .theory || rawQuestions.filter { $0.contains("?") }.count >= 2
        )
        let effectiveQuestions = hasMultipleExplicitQuestions
            ? rawQuestions
            : (kind == .theory ? rawQuestions : [])

        let problemText: String
        if effectiveQuestions.count >= 2 && kind == .theory {
            let numbered = effectiveQuestions.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            problemText = numbered.count > 3400 ? String(numbered.prefix(3400)) : numbered
        } else if effectiveQuestions.count >= 2 {
            let numbered = effectiveQuestions.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            let contextLines = cleanedLines.filter { line in
                let stripped = stripLeadingListMarker(line)
                guard !stripped.isEmpty else { return false }
                let norm = QuestionDetector.normalize(stripped)
                return !effectiveQuestions.contains { q in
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
        if effectiveQuestions.count >= 2 {
            badgeLabel = "Screen • \(effectiveQuestions.count) Qs"
        } else {
            switch kind {
            case .sql: badgeLabel = "Screen • SQL"
            case .coding: badgeLabel = "Screen • Code"
            case .theory: badgeLabel = "Screen • Theory"
            }
        }

        let headline: String
        if effectiveQuestions.count >= 2 {
            headline = effectiveQuestions.enumerated()
                .prefix(6)
                .map { idx, q in
                    let short = q.count > 88 ? String(q.prefix(87)) + "…" : q
                    return "\(idx + 1). \(short)"
                }
                .joined(separator: "\n")
        } else {
            headline = buildHeadline(from: cleanedLines, kind: kind)
        }

        let memorySummary = buildMemorySummary(
            headline: headline,
            text: problemText,
            kind: kind,
            language: language,
            questionCount: effectiveQuestions.count
        )

        return ScreenProblemAnalysis(
            kind: kind,
            detectedLanguage: language,
            badgeLabel: badgeLabel,
            headline: headline,
            cleanedProblemText: problemText,
            memorySummaryText: memorySummary,
            uniqueQuestions: effectiveQuestions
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

        if presetMode == .display || presetMode == .window {
            let topBandCutoff: CGFloat = presetMode == .display ? 0.855 : 0.885
            let topBoxes = remaining.filter { $0.boundingBox.midY >= topBandCutoff }
            let bodyBoxes = remaining.filter { $0.boundingBox.midY < topBandCutoff }
            let topRows = groupIntoRows(topBoxes)

            var keptTop: [ScreenTextBox] = []
            for row in topRows {
                let ordered = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                let rowText = ordered.map(\.text).joined(separator: " ")
                let lowerRow = rowText.lowercased()

                let isQuestionRow = hasLeadingListMarker(rowText)
                    || lowerRow.contains("?")
                    || questionLeadVerbs.contains { lowerRow.hasPrefix($0) }

                let isBrowserSuffix = lowerRow.contains("- google chrome")
                    || lowerRow.contains("- safari")
                    || lowerRow.contains("- arc")
                    || lowerRow.contains("- firefox")
                    || lowerRow.contains("- microsoft edge")
                    || lowerRow.contains("- brave")

                var gapCount = 0
                for i in 1..<ordered.count {
                    if ordered[i].boundingBox.minX - ordered[i - 1].boundingBox.maxX > 0.025 {
                        gapCount += 1
                    }
                }
                let isMultiChipBar = !isQuestionRow
                    && ordered.count >= 3
                    && gapCount >= 2
                    && ordered.allSatisfy { !$0.text.contains("?") && $0.text.split(separator: " ").count <= 4 }
                let hasTabCloseGlyph = !isQuestionRow
                    && ordered.contains { $0.text == "×" || $0.text == "+" }
                    && ordered.count >= 2
                let isTopChrome = isBrowserSuffix || isMultiChipBar || hasTabCloseGlyph || isLexicalChrome(rowText)

                if !isTopChrome {
                    keptTop.append(contentsOf: ordered)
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

    private static func assembleRows(_ boxes: [ScreenTextBox]) -> [AssembledRow] {
        groupIntoRows(boxes).map { row in
            let ordered = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var line = ""
            for (index, item) in ordered.enumerated() {
                if index > 0 {
                    let prevText = ordered[index - 1].text.trimmingCharacters(in: .whitespaces)
                    let gap = item.boundingBox.minX - ordered[index - 1].boundingBox.maxX
                    let prevIsMarker = index == 1 && isStandaloneListMarker(prevText)
                    if prevIsMarker || gap <= 0.025 {
                        line += " "
                    } else {
                        line += " | "
                    }
                }
                line += item.text
            }
            let minY = ordered.map(\.boundingBox.minY).min() ?? 0
            let maxY = ordered.map(\.boundingBox.maxY).max() ?? 0
            let avgH = ordered.map(\.boundingBox.height).reduce(0, +) / CGFloat(ordered.count)
            return AssembledRow(text: line, minY: minY, maxY: maxY, height: max(0.012, avgH))
        }
    }

    private static func isStandaloneListMarker(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespaces)
        if t.count == 1, let first = t.first, bulletChars.contains(first) || first == "-" || first == "*" {
            return true
        }
        let pattern = #"^(?:(?:question|que|q)\s*\.?\s*\d{0,2}\s*[:.)\-]?|\(?\[?\d{1,2}\]?\)?[:.)\-]?)$"#
        return t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Noise & Chrome Filtering

    private static func isBorderOrChromeArtifact(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        if trimmed.count == 1, let ch = trimmed.first {
            // Preserve bullet markers so multi-question bullet lists pair with their text on the same row
            if bulletChars.contains(ch) || ch == "-" || ch == "*" {
                return false
            }
            if let scalar = trimmed.unicodeScalars.first, !CharacterSet.alphanumerics.contains(scalar) {
                return true
            }
            if trimmed == "×" || trimmed == "≡" || trimmed == "☰" || trimmed == "⋮" || trimmed == "⋯" {
                return true
            }
        }

        // Preserve pure bullet markers before row assembly
        let pureBorder = CharacterSet(charactersIn: "+-_|=—–·‹›«»←→↑↓⌘⇧⌥⌃ ")
        if trimmed.unicodeScalars.allSatisfy({ pureBorder.contains($0) }) {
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

        // Allow standalone list markers through pre-assembly lexical checks
        if trimmed.count == 1, let ch = trimmed.first, bulletChars.contains(ch) || ch == "-" || ch == "*" {
            return false
        }

        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") || lower.hasPrefix("chrome://") {
            return true
        }
        if isLikelyDomainOrURLBar(lower) {
            return true
        }

        if lower.range(of: #"^(mon|tue|wed|thu|fri|sat|sun)\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\s+\d{1,2}"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^\d{1,3}%$"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^\d{1,2}:\d{2}(\s*/\s*\d{1,2}:\d{2})?(\s*(am|pm))?$"#, options: .regularExpression) != nil {
            return true
        }

        for phrase in chromePhrases where lower.contains(phrase) {
            if !lower.contains("?") || trimmed.split(separator: " ").count <= 8 {
                return true
            }
        }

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
        // Post-assembly drop of bare 1-3 digit IDE gutter line numbers that didn't pair with question text
        if trimmed.range(of: #"^\d{1,3}$"#, options: .regularExpression) != nil {
            return true
        }
        // Standalone punctuation/bullet line with no content
        if trimmed.count == 1, let scalar = trimmed.unicodeScalars.first, !CharacterSet.alphanumerics.contains(scalar) {
            return true
        }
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

    // MARK: - Line & Multi-Question Segmentation + Deduplication

    private static func deduplicateRepeatedRows(_ rows: [AssembledRow]) -> [AssembledRow] {
        var result: [AssembledRow] = []
        var seenNorms: [String] = []

        for row in rows {
            let norm = QuestionDetector.normalize(stripLeadingListMarker(row.text))
            guard !norm.isEmpty else { continue }

            // Preserve short table/schema rows (e.g. "id | int", "salary | int") which can repeat across tables
            if norm.split(separator: " ").count <= 2 && row.text.contains(" | ") {
                result.append(row)
                continue
            }

            let isDup = seenNorms.contains { existing in
                if existing == norm { return true }
                if norm.count >= 18 && existing.count >= 18 {
                    return QuestionDetector.normalizedSimilarity(existing, norm) >= 0.86
                }
                return false
            }
            if !isDup {
                result.append(row)
                seenNorms.append(norm)
            }
        }
        return result
    }

    private static func extractUniqueQuestions(from rows: [AssembledRow]) -> [String] {
        var candidates: [String] = []
        var currentBuffer = ""
        var prevRow: AssembledRow?

        func flushBuffer() {
            let cleaned = stripLeadingListMarker(currentBuffer)
                .replacingOccurrences(of: " | ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count >= 10 && !isPageCollectionTitle(cleaned) && !isAnswerParagraphPrefix(cleaned) {
                candidates.append(cleaned)
            }
            currentBuffer = ""
        }

        for row in rows {
            let line = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let lower = line.lowercased()
            if isPageCollectionTitle(line) {
                flushBuffer()
                prevRow = row
                continue
            }
            if isAnswerParagraphPrefix(line) {
                flushBuffer()
                prevRow = row
                continue
            }

            let verticalGap: CGFloat
            if let prev = prevRow {
                verticalGap = prev.minY - row.maxY
            } else {
                verticalGap = 0
            }
            let avgH = prevRow.map { ($0.height + row.height) / 2 } ?? row.height
            let hasParagraphGap = prevRow != nil && verticalGap > max(avgH * 0.65, 0.013)

            // 1. Explicit numbered / labeled / bulleted question marker
            if let markedBody = extractMarkedQuestionBody(from: line) {
                flushBuffer()
                currentBuffer = markedBody
                if markedBody.contains("?") && markedBody.count >= 18 {
                    flushBuffer()
                }
                prevRow = row
                continue
            }

            let startsWithQuestionVerb = questionLeadVerbs.contains { lower.hasPrefix($0) }
            let isComparisonTopic = isComparisonLine(lower)
            let endsWithQuestionMark = line.hasSuffix("?") || line.contains("?")
            let startsLowercase = line.first?.isLowercase ?? false
            let prevEndsWithContinuation = lastWordIsContinuation(in: currentBuffer)

            if !currentBuffer.isEmpty {
                let startsNewItem = startsWithQuestionVerb
                    || isComparisonTopic
                    || (hasParagraphGap && !startsLowercase && !prevEndsWithContinuation)

                let bufLooksComplete = currentBuffer.hasSuffix("?")
                    || currentBuffer.hasSuffix(".")
                    || currentBuffer.hasSuffix(":")
                    || hasParagraphGap
                    || isComparisonLine(currentBuffer.lowercased())

                if startsNewItem && bufLooksComplete {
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
            } else if startsWithQuestionVerb || isComparisonTopic || (endsWithQuestionMark && line.split(separator: " ").count >= 3) {
                currentBuffer = line
                if endsWithQuestionMark {
                    flushBuffer()
                }
            } else if hasParagraphGap && line.split(separator: " ").count >= 4 {
                // Standalone prompt paragraph separated by whitespace (likely an unpunctuated question item)
                currentBuffer = line
            }

            prevRow = row
        }
        flushBuffer()

        var splitCandidates: [String] = []
        for cand in candidates {
            splitCandidates.append(contentsOf: splitMultipleInlineQuestions(cand))
        }

        // Deduplicate within the screen (keep the fuller wording if one is a short header repeat)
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

    private static func hasLeadingListMarker(_ line: String) -> Bool {
        extractMarkedQuestionBody(from: line) != nil
    }

    private static func extractMarkedQuestionBody(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // A. Bullet markers: "• ...", "● ...", "- ...", "* ...", "➤ ...", "→ ..."
        if let first = trimmed.first, bulletChars.contains(first) || first == "-" || first == "*" {
            let rest = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            // Guard against SQL comment "-- ..."
            if first == "-" && rest.hasPrefix("-") { return nil }
            if rest.count >= 10 && rest.split(separator: " ").count >= 3 {
                let lowerRest = rest.lowercased()
                if !nonQuestionNumberPrefixes.contains(where: { lowerRest.hasPrefix($0 + ":") || lowerRest.hasPrefix($0 + " ") }) {
                    return rest
                }
            }
        }

        // B. Numbered / Q-labeled markers: "1. ...", "2) ...", "(1) ...", "[1] ...", "1 - ...", "Q1: ...", "Q.1 ...", "Q: ...", "Que 1: ...", "Question 1: ..."
        let pattern = #"^(?:(?:question|que|q)\s*\.?\s*\d{0,2}\s*[:.)\-]|\(?\[?\d{1,2}\]?\)?\s*[:.)\-]|\d{1,2})\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = trimmed as NSString
        guard let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.range(at: 1).location != NSNotFound else {
            return nil
        }
        let body = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count >= 8 else { return nil }

        let lowerBody = body.lowercased()
        for prefix in nonQuestionNumberPrefixes where lowerBody.hasPrefix(prefix + ":") || lowerBody.hasPrefix(prefix + " ") {
            return nil
        }
        let startsWithVerb = questionLeadVerbs.contains { lowerBody.hasPrefix($0) }
        if !body.contains("?") && !startsWithVerb && !isComparisonLine(lowerBody) {
            if body.split(separator: " ").count < 4 {
                return nil
            }
        }
        return body
    }

    private static func stripLeadingListMarker(_ text: String) -> String {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = working.first, bulletChars.contains(first) || first == "-" || first == "*" {
            working = working.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        let pattern = #"^(?:(?:question|que|q)\s*\.?\s*\d{0,2}\s*[:.)\-]|\(?\[?\d{1,2}\]?\)?\s*[:.)\-])\s+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return working
        }
        let range = NSRange(location: 0, length: (working as NSString).length)
        return regex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isPageCollectionTitle(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.contains("?") { return false }
        let titlePatterns = [
            #"^(top|best|most asked|\d+)\s+\d*\s*.*interview questions"#,
            #"interview questions(\s+and\s+answers|\s+for\s+.*)?$"#,
            #"^(practice|common|frequently asked|faq)\s+(interview\s+)?questions"#
        ]
        return titlePatterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isAnswerParagraphPrefix(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lower.hasPrefix("answer:") || lower.hasPrefix("ans:") || lower.hasPrefix("solution:")
    }

    private static func isComparisonLine(_ lower: String) -> Bool {
        guard lower.contains(" vs ") || lower.contains(" vs. ") || lower.contains(" versus ") else {
            return false
        }
        let words = lower.split(separator: " ")
        return words.count >= 3 && words.count <= 14
    }

    private static func lastWordIsContinuation(in text: String) -> Bool {
        guard let last = QuestionDetector.normalize(text).split(separator: " ").last else {
            return false
        }
        return trailingContinuationWords.contains(String(last))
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
        return contentTokenDice(normA, normB) >= 0.85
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

    fileprivate static func classifyPublic(text: String, uniqueQuestions: [String]) -> (ScreenProblemKind, String) {
        classify(text: text, uniqueQuestions: uniqueQuestions)
    }

    private static func classify(text: String, uniqueQuestions: [String]) -> (ScreenProblemKind, String) {
        let lower = text.lowercased()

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
