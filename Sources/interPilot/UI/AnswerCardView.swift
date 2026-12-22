import AppKit
import InterPilotCore
import SwiftUI

public struct AnswerCardView: View {
    public let card: AnswerCardModel
    public let isTopCard: Bool
    public let showInterviewerBadge: Bool
    public let onExpand: () -> Void

    public init(
        card: AnswerCardModel,
        isTopCard: Bool,
        showInterviewerBadge: Bool = false,
        onExpand: @escaping () -> Void
    ) {
        self.card = card
        self.isTopCard = isTopCard
        self.showInterviewerBadge = showInterviewerBadge
        self.onExpand = onExpand
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isTopCard ? "sparkles" : "bubble.left.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isTopCard ? Color(red: 0.36, green: 0.82, blue: 0.98) : .white.opacity(0.45))
                    .padding(.top, 2)

                Text(card.question)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                    .lineLimit(card.isMultiScreenQuestion ? 6 : 2)

                Spacer()

                if let screenBadge = card.screenCaptureBadge {
                    Text(screenBadge)
                        .font(.system(size: 8.8, weight: .semibold))
                        .foregroundColor(Color(red: 0.72, green: 0.65, blue: 1.0))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.72, green: 0.65, blue: 1.0).opacity(0.18))
                        .clipShape(Capsule())
                } else if showInterviewerBadge, let idx = card.interviewerIndex {
                    let badgeColor = panelistColor(for: idx)
                    Text("INT \(idx)")
                        .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                        .foregroundColor(badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.16))
                        .clipShape(Capsule())
                        .help("Asked by Interviewer \(idx)")
                }

                if card.addedFactsCount > 0 {
                    Text("+\(card.addedFactsCount) \(card.addedFactsCount == 1 ? "Fact" : "Facts")")
                        .font(.system(size: 8.8, weight: .semibold))
                        .foregroundColor(Color(red: 0.98, green: 0.78, blue: 0.35))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.98, green: 0.78, blue: 0.35).opacity(0.16))
                        .clipShape(Capsule())
                }

                if card.wasCorrectedByCandidate {
                    Text("Corrected")
                        .font(.system(size: 8.8, weight: .semibold))
                        .foregroundColor(Color(red: 0.36, green: 0.88, blue: 0.72))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.36, green: 0.88, blue: 0.72).opacity(0.16))
                        .clipShape(Capsule())
                }

                if let ttft = card.ttftMs {
                    Text("\(ttft) ms")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(ttft < 500 ? Color(red: 0.38, green: 0.90, blue: 0.62) : Color(red: 0.98, green: 0.78, blue: 0.35))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Capsule())
                }
            }

            if let error = card.errorText {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 1.0, green: 0.48, blue: 0.48))
            } else if card.answerMarkdown.isEmpty && card.isStreaming {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.55)
                        .frame(width: 14, height: 14)
                    Text(
                        card.isMultiScreenQuestion
                            ? "Answering \(card.questionParts.count) questions…"
                            : (card.screenCaptureBadge != nil
                                ? "Reading screen problem…"
                                : (card.addedFactsCount > 0 ? "Reloading full answer with added facts…" : "Thinking…"))
                    )
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.55))
                }
            } else {
                MarkdownSyntaxView(markdown: card.answerMarkdown)
            }

            HStack(spacing: 8) {
                if card.isStreaming {
                    Circle()
                        .fill(Color(red: 0.36, green: 0.82, blue: 0.98))
                        .frame(width: 6, height: 6)
                    Text("Streaming")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(card.answerMarkdown, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundColor(.white.opacity(0.65))

                Button(action: onExpand) {
                    Label(isTopCard ? "Deep Dive ⌘⇧D" : "Deep Dive", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(Color(red: 0.42, green: 0.84, blue: 1.0))
                .disabled(card.isStreaming || card.answerMarkdown.isEmpty)
            }
            .padding(.top, 2)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isTopCard ? Color(red: 0.11, green: 0.15, blue: 0.21).opacity(0.86) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    isTopCard ? Color(red: 0.36, green: 0.82, blue: 0.98).opacity(0.45) : Color.white.opacity(0.09),
                    lineWidth: isTopCard ? 1.0 : 0.7
                )
        )
    }

    private func panelistColor(for index: Int) -> Color {
        switch index {
        case 1: return Color(red: 0.36, green: 0.82, blue: 0.98)
        case 2: return Color(red: 0.74, green: 0.66, blue: 1.0)
        case 3: return Color(red: 0.98, green: 0.78, blue: 0.38)
        default: return Color(red: 0.38, green: 0.90, blue: 0.82)
        }
    }
}
