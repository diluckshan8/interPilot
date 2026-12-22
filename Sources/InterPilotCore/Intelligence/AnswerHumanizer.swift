import Foundation

/// Deterministic real-time prose filter distilled from AIScientists-Dev/academic-humanizer:
/// strips AI-tell vocabulary, em-dashes, formulaic openers, and filler while preserving
/// fenced code blocks, inline code spans, API names, and numbers verbatim.
public enum AnswerHumanizer {
    private static let openerPatterns: [String] = [
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))in recent years,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))it is worth noting that\s+"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))it is important to note that\s+"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))it should be noted that\s+"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))it should be emphasized that\s+"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))to the best of our knowledge,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))importantly,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))notably,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))crucially,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))interestingly,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))moreover,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))furthermore,\s*"#,
        #"(?im)(^|(?<=[.!?]\s)|(?<=-\s)|(?<=:\s)|(?<=:\*\*\s))additionally,\s*"#
    ]

    private static let wordReplacements: [(pattern: String, replacement: String)] = [
        (#"\bin order to\b"#, "to"),
        (#"\bserves as\b"#, "is"),
        (#"\bserve as\b"#, "are"),
        (#"\bacts as\b"#, "is"),
        (#"\bleverages\b"#, "uses"),
        (#"\bleverage\b"#, "use"),
        (#"\bleveraging\b"#, "using"),
        (#"\bleveraged\b"#, "used"),
        (#"\butilizes\b"#, "uses"),
        (#"\butilize\b"#, "use"),
        (#"\butilizing\b"#, "using"),
        (#"\butilized\b"#, "used"),
        (#"\bdelves into\b"#, "examines"),
        (#"\bdelve into\b"#, "examine"),
        (#"\bunderscores\b"#, "shows"),
        (#"\bunderscore\b"#, "show"),
        (#"\bpaves the way for\b"#, "enables"),
        (#"\bof paramount importance\b"#, "critical"),
        (#"\ba wide range of\b"#, "many"),
        (#"\bseamlessly\s+"#, ""),
        (#"\byou should\b"#, "I would"),
        (#"\byou can\b"#, "I can"),
        (#"\byou could\b"#, "I could"),
        (#"\byou would\b"#, "I would"),
        (#"\byou need to\b"#, "I will"),
        (#"\byou have to\b"#, "I will"),
        (#"\byou must\b"#, "I will"),
        (#"\bwe will\b"#, "I will"),
        (#"\bwe would\b"#, "I would"),
        (#"\bwe can\b"#, "I can"),
        (#"\bwe could\b"#, "I could"),
        (#"\bwe should\b"#, "I would")
    ]

    public static func humanize(_ markdown: String, isFinal: Bool = true) -> String {
        guard !markdown.isEmpty else { return markdown }

        let segments = splitCodeAndProse(markdown)
        var result = ""
        result.reserveCapacity(markdown.count)

        for (index, segment) in segments.enumerated() {
            if segment.isCode {
                result.append(segment.text)
            } else {
                let isVeryLast = (index == segments.count - 1)
                if !isFinal && isVeryLast {
                    // During live token streaming, leave any trailing partial word untouched to prevent flicker.
                    if let lastBoundary = segment.text.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
                        let splitIdx = segment.text.index(after: lastBoundary)
                        let stablePrefix = String(segment.text[..<splitIdx])
                        let trailingPartial = String(segment.text[splitIdx...])
                        result.append(cleanProse(stablePrefix))
                        result.append(trailingPartial)
                    } else {
                        result.append(segment.text)
                    }
                } else {
                    result.append(cleanProse(segment.text))
                }
            }
        }
        return result
    }

    public static func humanizeScreenAnswer(
        _ markdown: String,
        kind: ScreenProblemKind,
        isMultiQuestion: Bool,
        isFinal: Bool = true
    ) -> String {
        guard !markdown.isEmpty else { return markdown }
        var text = humanize(markdown, isFinal: isFinal)

        if kind == .theory {
            text = stripCodeFencesAndComplexity(text)
        }

        if isMultiQuestion {
            text = enforceNumberedAnswerSpacing(text)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips any fenced code blocks and Time/Space Complexity lines on theory answers.
    /// Keeps prose lines wrapped in ```markdown / ```text fences, and falls back to unwrapped
    /// non-complexity text if stripping code blocks would otherwise leave a blank answer.
    private static func stripCodeFencesAndComplexity(_ input: String) -> String {
        let lines = input.components(separatedBy: .newlines)
        var kept: [String] = []
        var fallbackUnwrapped: [String] = []
        var inCodeBlock = false
        var insideProseFence = false
        var skippingComplexityBlock = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCodeBlock {
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                    insideProseFence = (lang == "markdown" || lang == "md" || lang == "text" || lang == "plaintext")
                    inCodeBlock = true
                } else {
                    inCodeBlock = false
                    insideProseFence = false
                }
                continue
            }

            let lower = trimmed.lowercased()
            let isComplexityHeading = lower == "**complexity:**"
                || lower == "complexity:"
                || lower == "### complexity"
                || lower == "## complexity"
            if isComplexityHeading {
                skippingComplexityBlock = true
                continue
            }
            let isComplexityBullet = lower.contains("time complexity")
                || lower.contains("space complexity")
            if isComplexityBullet {
                continue
            }
            if skippingComplexityBlock {
                if trimmed.isEmpty {
                    skippingComplexityBlock = false
                    continue
                }
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    continue
                }
                skippingComplexityBlock = false
            }

            fallbackUnwrapped.append(line)
            if inCodeBlock && !insideProseFence {
                continue
            }
            kept.append(line)
        }

        let cleaned = collapseExtraBlankLines(kept).joined(separator: "\n")
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return collapseExtraBlankLines(fallbackUnwrapped).joined(separator: "\n")
        }
        return cleaned
    }

    /// Inserts a blank line before top-level numbered items (`2. `, `3. `, ...) outside fenced code blocks.
    private static func enforceNumberedAnswerSpacing(_ input: String) -> String {
        let lines = input.components(separatedBy: .newlines)
        var output: [String] = []
        var inCodeBlock = false
        let numberedPattern = #"^(?:\*\*)?\d{1,2}[.)](?:\*\*)?\s+"#

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                output.append(line)
                continue
            }

            if !inCodeBlock,
               trimmed.range(of: numberedPattern, options: .regularExpression) != nil,
               let previous = output.last,
               !previous.trimmingCharacters(in: .whitespaces).isEmpty {
                output.append("")
            }
            output.append(line)
        }

        return collapseExtraBlankLines(output).joined(separator: "\n")
    }

    private static func collapseExtraBlankLines(_ lines: [String]) -> [String] {
        var result: [String] = []
        var previousBlank = false
        for line in lines {
            let isBlank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if isBlank && previousBlank {
                continue
            }
            result.append(isBlank ? "" : line)
            previousBlank = isBlank
        }
        return result
    }

    private struct Segment {
        let isCode: Bool
        let text: String
    }

    /// Splits markdown into alternating prose and code slices (fenced ```...``` blocks and inline `...` spans).
    private static func splitCodeAndProse(_ input: String) -> [Segment] {
        var segments: [Segment] = []
        var cursor = input.startIndex
        var proseStart = input.startIndex

        func flushProse(upTo end: String.Index) {
            if proseStart < end {
                segments.append(Segment(isCode: false, text: String(input[proseStart..<end])))
            }
        }

        while cursor < input.endIndex {
            if input[cursor...].hasPrefix("```") {
                flushProse(upTo: cursor)
                let fenceOpenEnd = input.index(cursor, offsetBy: 3)
                if let closeRange = input.range(of: "```", range: fenceOpenEnd..<input.endIndex) {
                    segments.append(Segment(isCode: true, text: String(input[cursor..<closeRange.upperBound])))
                    cursor = closeRange.upperBound
                    proseStart = cursor
                } else {
                    // Unclosed fenced block mid-stream: preserve verbatim until closed.
                    segments.append(Segment(isCode: true, text: String(input[cursor..<input.endIndex])))
                    return segments
                }
            } else if input[cursor] == "`" {
                let nextIdx = input.index(after: cursor)
                if let closeTick = input[nextIdx...].firstIndex(of: "`") {
                    flushProse(upTo: cursor)
                    let codeEnd = input.index(after: closeTick)
                    segments.append(Segment(isCode: true, text: String(input[cursor..<codeEnd])))
                    cursor = codeEnd
                    proseStart = cursor
                } else {
                    // Unclosed inline code span mid-stream: preserve verbatim until closed.
                    flushProse(upTo: cursor)
                    segments.append(Segment(isCode: true, text: String(input[cursor..<input.endIndex])))
                    return segments
                }
            } else {
                cursor = input.index(after: cursor)
            }
        }

        flushProse(upTo: input.endIndex)
        return segments
    }

    private static func cleanProse(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var text = input

        // 1. Remove em-dashes and spaced double-hyphens in prose (Layer 1)
        text = text.replacingOccurrences(of: " — ", with: ", ")
        text = text.replacingOccurrences(of: "—", with: ", ")
        text = text.replacingOccurrences(of: " -- ", with: ", ")
        text = text.replacingOccurrences(of: ",, ", with: ", ")
        text = text.replacingOccurrences(of: ":,", with: ":")

        // 2. Strip formulaic openers, boilerplate emphasis, and stacked connectives at sentence/bullet starts
        for pattern in openerPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let nsMutable = NSMutableString(string: text)
                nsMutable.replaceCharacters(in: match.range, with: "")
                let nextIdx = match.range.location
                if nextIdx < nsMutable.length {
                    let firstCharRange = NSRange(location: nextIdx, length: 1)
                    let ch = nsMutable.substring(with: firstCharRange)
                    nsMutable.replaceCharacters(in: firstCharRange, with: ch.uppercased())
                }
                text = nsMutable as String
            }
        }

        // 3. Word-boundary AI-tell vocabulary and copula-avoidance replacements (case-preserving)
        for item in wordReplacements {
            guard let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]) else {
                continue
            }
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let mutable = NSMutableString(string: text)
            for match in matches.reversed() {
                let matchedStr = mutable.substring(with: match.range)
                let rep = matchCase(of: matchedStr, for: item.replacement)
                mutable.replaceCharacters(in: match.range, with: rep)
            }
            text = mutable as String
        }

        // Collapse accidental double spaces introduced by removals without touching newlines
        if let multiSpace = try? NSRegularExpression(pattern: #" {2,}"#) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = multiSpace.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }

        return text
    }

    private static func matchCase(of original: String, for replacement: String) -> String {
        guard !replacement.isEmpty, let first = original.first else { return replacement }
        if replacement.hasPrefix("I ") || replacement == "I" { return replacement }
        if first.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }
}
