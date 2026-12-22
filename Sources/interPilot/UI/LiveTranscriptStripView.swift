import InterPilotCore
import SwiftUI

public struct LiveTranscriptStripView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings

    public init(coordinator: InterviewSessionCoordinator, settings: AppSettings) {
        self.coordinator = coordinator
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    settings.transcriptExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: settings.transcriptExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                    Text("Live Transcript")
                        .font(.system(size: 10, weight: .semibold))
                    Text("(\(coordinator.transcriptEntries.count))")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.5))
                    if coordinator.detectedInterviewerCount > 1 {
                        Text("· \(coordinator.detectedInterviewerCount) Panelists")
                            .font(.system(size: 9.2, weight: .medium))
                            .foregroundColor(Color(red: 0.74, green: 0.66, blue: 1.0).opacity(0.9))
                    }
                    Spacer()
                    if let role = coordinator.latestMatchedRole {
                        let simStr = coordinator.latestSimilarityScore.map { String(format: "%.2f", $0) } ?? "--"
                        let roleLabel: String = {
                            if role == .interviewer,
                               coordinator.detectedInterviewerCount > 1,
                               let idx = coordinator.latestInterviewerIndex {
                                return "Interviewer \(idx)"
                            }
                            return role.rawValue
                        }()
                        Text("\(roleLabel) · sim \(simStr)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(
                                role == .interviewer
                                    ? interviewerColor(for: coordinator.latestInterviewerIndex)
                                    : Color(red: 0.45, green: 0.85, blue: 0.62)
                            )
                    }
                }
                .foregroundColor(.white.opacity(0.75))
            }
            .buttonStyle(.plain)

            if settings.transcriptExpanded {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(coordinator.transcriptEntries.suffix(8)) { entry in
                                HStack(alignment: .top, spacing: 5) {
                                    Text(entry.speakerTag(totalPanelists: coordinator.detectedInterviewerCount))
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(
                                            entry.role == .interviewer
                                                ? interviewerColor(for: entry.interviewerIndex)
                                                : Color(red: 0.45, green: 0.85, blue: 0.62)
                                        )
                                    Text(entry.text)
                                        .font(.system(size: 10.5))
                                        .foregroundColor(
                                            entry.role == .interviewer
                                                ? .white.opacity(0.88)
                                                : .white.opacity(0.58)
                                        )
                                        .lineLimit(2)
                                    Spacer(minLength: 0)
                                    if entry.role == .candidate {
                                        Text("mem")
                                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                            .foregroundColor(Color(red: 0.45, green: 0.85, blue: 0.62).opacity(0.75))
                                    } else if entry.triggeredAnswer {
                                        Image(systemName: "bolt.fill")
                                            .font(.system(size: 8))
                                            .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.30))
                                    }
                                }
                                .id(entry.id)
                            }

                            if let partial = coordinator.partialTranscript {
                                let partialTag: String = {
                                    if partial.role == .interviewer {
                                        if coordinator.detectedInterviewerCount > 1,
                                           let idx = coordinator.partialInterviewerIndex {
                                            return "[INT \(idx)…]"
                                        }
                                        return "[INT…]"
                                    }
                                    return "[YOU…]"
                                }()
                                HStack(alignment: .top, spacing: 5) {
                                    Text(partialTag)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.45))
                                    Text(partial.text)
                                        .font(.system(size: 10.5))
                                        .italic()
                                        .foregroundColor(.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                                .id("partial")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: 92)
                    .onChange(of: coordinator.transcriptEntries.count) { _, _ in
                        if let last = coordinator.transcriptEntries.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.32))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
        )
    }

    private func interviewerColor(for index: Int?) -> Color {
        guard coordinator.detectedInterviewerCount > 1, let idx = index else {
            return Color(red: 0.36, green: 0.82, blue: 0.98)
        }
        switch idx {
        case 1: return Color(red: 0.36, green: 0.82, blue: 0.98)
        case 2: return Color(red: 0.74, green: 0.66, blue: 1.0)
        case 3: return Color(red: 0.98, green: 0.78, blue: 0.38)
        default: return Color(red: 0.38, green: 0.90, blue: 0.82)
        }
    }
}
