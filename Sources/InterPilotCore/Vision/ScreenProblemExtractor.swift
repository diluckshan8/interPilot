import CoreGraphics
import Foundation
import Vision

public enum ScreenProblemKind: String, Sendable, Equatable, Codable {
    case coding
    case sql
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

    public init(
        kind: ScreenProblemKind,
        detectedLanguage: String,
        badgeLabel: String,
        headline: String,
        cleanedProblemText: String,
        memorySummaryText: String
    ) {
        self.kind = kind
        self.detectedLanguage = detectedLanguage
        self.badgeLabel = badgeLabel
        self.headline = headline
        self.cleanedProblemText = cleanedProblemText
        self.memorySummaryText = memorySummaryText
    }
}

public enum ScreenProblemExtractor {
    private static let noiseTokens: Set<String> = [
        "run", "submit", "editorial", "solutions", "solution", "submissions",
        "discuss", "description", "auto", "saved", "testcase", "test result",
        "test cases", "console", "reset", "debugger", "debug", "upgrade",
        "premium", "sign in", "register", "subscribe", "share", "copy",
        "accepted", "wrong answer", "runtime", "memory", "easy", "medium", "hard",
        "topics", "companies", "hint", "hints", "similar questions", "notes"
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

    public static func analyze(cgImage: CGImage) throws -> ScreenProblemAnalysis? {
        let boxes = try extractBoxes(from: cgImage)
        return analyze(boxes: boxes)
    }

    public static func analyze(boxes: [ScreenTextBox]) -> ScreenProblemAnalysis? {
        let filteredBoxes = boxes.filter { !isBorderOrChromeArtifact($0.text) }
        guard !filteredBoxes.isEmpty else { return nil }

        let bodyBoxes = filteredBoxes.filter { $0.boundingBox.midY < 0.88 }
        let orderedLines: [String]
        if let splitX = detectTwoPaneSplitX(in: bodyBoxes) {
            let leftPane = bodyBoxes.filter { $0.boundingBox.midX < splitX }
            let rightPane = bodyBoxes.filter { $0.boundingBox.midX >= splitX }
            let leftLines = assembleLines(leftPane)
            let rightLines = assembleLines(rightPane)
            orderedLines = leftLines + rightLines
        } else {
            orderedLines = assembleLines(filteredBoxes)
        }

        let cleanedLines = orderedLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isNoiseLine($0) }

        guard !cleanedLines.isEmpty else { return nil }

        let joined = cleanedLines.joined(separator: "\n")
        guard joined.count >= 12 else { return nil }

        let cappedText = joined.count > 3400
            ? String(joined.prefix(3400))
            : joined

        let (kind, language) = classify(text: cappedText)
        let badgeLabel = kind == .sql ? "Screen • SQL" : "Screen • Code"
        let headline = buildHeadline(from: cleanedLines, kind: kind)
        let memorySummary = buildMemorySummary(headline: headline, text: cappedText, kind: kind, language: language)

        return ScreenProblemAnalysis(
            kind: kind,
            detectedLanguage: language,
            badgeLabel: badgeLabel,
            headline: headline,
            cleanedProblemText: cappedText,
            memorySummaryText: memorySummary
        )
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

    private static func assembleLines(_ boxes: [ScreenTextBox]) -> [String] {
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

        return rows.map { row in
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

    // MARK: - Noise Filtering

    private static func isBorderOrChromeArtifact(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        // Pure ASCII table/box border lines (e.g. "+---+---+", "|", "---")
        let borderChars = CharacterSet(charactersIn: "+-_|=—–·• ")
        if trimmed.unicodeScalars.allSatisfy({ borderChars.contains($0) }) {
            return true
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return true
        }

        return false
    }

    private static func isNoiseLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if noiseTokens.contains(lower) {
            return true
        }
        // Lines made solely of pipe-separated UI buttons (e.g., "Run | Submit | Console")
        let parts = lower.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 1 && parts.allSatisfy({ noiseTokens.contains($0) || $0.isEmpty }) {
            return true
        }
        return false
    }

    // MARK: - Classification & Summaries

    private static func classify(text: String) -> (ScreenProblemKind, String) {
        let lower = text.lowercased()

        var sqlScore = 0
        let sqlMarkers: [(String, Int)] = [
            ("table:", 4),
            ("column name", 4),
            ("write a sql", 5),
            ("write your postgresql", 6),
            ("write your mysql", 6),
            ("write a query", 4),
            ("sql query", 4),
            ("primary key", 3),
            ("foreign key", 3),
            ("select ", 3),
            ("from ", 1),
            (" join ", 3),
            ("group by", 3),
            ("order by", 2),
            ("having ", 2),
            ("varchar", 2),
            ("departmentid", 2),
            ("distinct", 2),
            ("dense_rank", 4),
            ("row_number", 4)
        ]
        for (marker, weight) in sqlMarkers where lower.contains(marker) {
            sqlScore += weight
        }
        if lower.contains("table:") && lower.contains("write a solution") {
            sqlScore += 4
        }

        var codeScore = 0
        let codeMarkers: [(String, Int)] = [
            ("class solution", 6),
            ("public class ", 5),
            ("public int", 5),
            ("public string", 5),
            ("public list", 5),
            ("public void", 5),
            ("def ", 5),
            ("function ", 5),
            ("const ", 3),
            ("#include", 6),
            ("vector<", 5),
            ("func ", 4),
            ("hashmap", 4),
            ("arraylist", 4),
            ("leetcode", 1),
            ("constraints:", 2),
            ("return the indices", 3),
            ("o(n)", 2),
            ("nums[", 3)
        ]
        for (marker, weight) in codeMarkers where lower.contains(marker) {
            codeScore += weight
        }

        if sqlScore > codeScore && sqlScore >= 4 {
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
        return kind == .sql ? "SQL Query Question" : "Coding Question"
    }

    private static func buildMemorySummary(
        headline: String,
        text: String,
        kind: ScreenProblemKind,
        language: String
    ) -> String {
        let prefix = kind == .sql ? "[Screen SQL - \(language)]" : "[Screen Coding - \(language)]"
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let body = singleLine.count > 380 ? String(singleLine.prefix(379)) + "…" : singleLine
        return "\(prefix) \(headline): \(body)"
    }
}
