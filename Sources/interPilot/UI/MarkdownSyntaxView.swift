import AppKit
import SwiftUI

/// Fast, streaming-safe Markdown & code-block renderer with lightweight syntax highlighting.
public struct MarkdownSyntaxView: View {
    public let markdown: String

    private enum Block: Identifiable {
        case text(id: Int, content: String)
        case code(id: Int, language: String, code: String)

        var id: Int {
            switch self {
            case .text(let id, _), .code(let id, _, _): return id
            }
        }
    }

    public init(markdown: String) {
        self.markdown = markdown
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.parseBlocks(markdown)) { block in
                switch block {
                case .text(_, let content):
                    renderTextBlock(content)
                case .code(_, let language, let code):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "snippet" : language.uppercased())
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.6))
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.45))

                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(Self.highlight(code: code, language: language))
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(8)
                        }
                    }
                    .background(Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func renderTextBlock(_ content: String) -> some View {
        let lines = Self.collapseBlankLines(content.components(separatedBy: .newlines))
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { idx, rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 6)
                } else if trimmed == "---" {
                    Divider().background(Color.white.opacity(0.15))
                        .padding(.vertical, 2)
                } else if let numbered = Self.parseNumberedItem(trimmed) {
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(numbered.number).")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(red: 0.36, green: 0.82, blue: 0.98))
                            .frame(minWidth: 18, alignment: .trailing)
                        inlineMarkdownText(numbered.body)
                            .font(.system(size: 12.5))
                            .foregroundColor(.white.opacity(0.94))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, idx > 0 && !lines[idx - 1].trimmingCharacters(in: .whitespaces).isEmpty ? 4 : 0)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(Color(red: 0.36, green: 0.82, blue: 0.98))
                        inlineMarkdownText(String(trimmed.dropFirst(2)))
                            .font(.system(size: 12.5))
                            .foregroundColor(.white.opacity(0.92))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if trimmed.hasPrefix("#") {
                    let heading = trimmed.drop(while: { $0 == "#" || $0 == " " })
                    inlineMarkdownText(String(heading))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.62, green: 0.88, blue: 1.0))
                } else {
                    inlineMarkdownText(trimmed)
                        .font(.system(size: 12.5))
                        .foregroundColor(.white.opacity(0.94))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static func collapseBlankLines(_ lines: [String]) -> [String] {
        var result: [String] = []
        var previousBlank = true
        for line in lines {
            let isBlank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if isBlank && previousBlank {
                continue
            }
            result.append(isBlank ? "" : line)
            previousBlank = isBlank
        }
        while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            result.removeLast()
        }
        return result
    }

    private static func parseNumberedItem(_ line: String) -> (number: String, body: String)? {
        let pattern = #"^(?:\*\*)?(\d{1,2})[.)](?:\*\*)?\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let number = ns.substring(with: match.range(at: 1))
        let body = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        return (number, body)
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    private static func parseBlocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        let lines = markdown.components(separatedBy: .newlines)
        var inCode = false
        var currentLang = ""
        var buffer: [String] = []
        var nextID = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(id: nextID, language: currentLang, code: buffer.joined(separator: "\n")))
                    nextID += 1
                    buffer.removeAll()
                    currentLang = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        blocks.append(.text(id: nextID, content: buffer.joined(separator: "\n")))
                        nextID += 1
                        buffer.removeAll()
                    }
                    currentLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }

        if !buffer.isEmpty {
            if inCode {
                blocks.append(.code(id: nextID, language: currentLang, code: buffer.joined(separator: "\n")))
            } else {
                blocks.append(.text(id: nextID, content: buffer.joined(separator: "\n")))
            }
        }
        return blocks
    }

    private static let keywordsPattern = #"\b(public|private|protected|class|interface|record|static|final|void|return|new|if|else|elif|for|while|try|catch|except|finally|throws|throw|async|await|import|from|def|lambda|yield|const|let|var|function|export|default|switch|case|break|continue|SELECT|DISTINCT|FROM|WHERE|JOIN|INNER|LEFT|RIGHT|FULL|CROSS|GROUP|ORDER|BY|HAVING|LIMIT|OFFSET|UNION|ALL|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|TABLE|INDEX|ON|AS|AND|OR|NOT|IN|IS|NULL|TRUE|FALSE|CASE|WHEN|THEN|ELSE|END|COALESCE|COUNT|SUM|AVG|MIN|MAX|OVER|PARTITION|ROW_NUMBER|RANK|DENSE_RANK|LAG|LEAD|EXPLAIN|ANALYZE|WITH|EXISTS|BETWEEN|LIKE|ILIKE)\b"#

    private static func highlight(code: String, language: String) -> AttributedString {
        var attr = AttributedString(code)
        attr.foregroundColor = Color(red: 0.87, green: 0.90, blue: 0.95)

        let nsCode = code as NSString
        let fullRange = NSRange(location: 0, length: nsCode.length)

        func apply(pattern: String, color: Color, options: NSRegularExpression.Options = []) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for match in regex.matches(in: code, range: fullRange) {
                if let swiftRange = Range(match.range, in: code),
                   let attrRange = Range(swiftRange, in: attr) {
                    attr[attrRange].foregroundColor = color
                }
            }
        }

        // Keywords, numbers, annotations, strings, comments (comments last so they override)
        apply(pattern: keywordsPattern, color: Color(red: 0.56, green: 0.74, blue: 1.0))
        apply(pattern: #"\b\d+(\.\d+)?\b"#, color: Color(red: 0.95, green: 0.76, blue: 0.45))
        apply(pattern: #"@[A-Za-z_][A-Za-z0-9_]*"#, color: Color(red: 0.85, green: 0.65, blue: 0.98))
        apply(pattern: #"(\"([^\"\\]|\\.)*\"|'([^'\\]|\\.)*')"#, color: Color(red: 0.58, green: 0.86, blue: 0.62))
        apply(pattern: #"(//[^\n]*|#[^\n]*|--[^\n]*)"#, color: Color(red: 0.50, green: 0.56, blue: 0.64))
        return attr
    }
}
