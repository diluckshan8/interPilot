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
                    Spacer()
                    if let role = coordinator.latestMatchedRole {
                        let simStr = coordinator.latestSimilarityScore.map { String(format: "%.2f", $0) } ?? "--"
                        Text("\(role.rawValue) · sim \(simStr)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(role == .interviewer ? Color(red: 0.36, green: 0.82, blue: 0.98) : Color(red: 0.45, green: 0.85, blue: 0.62))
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
                                    Text(entry.role == .interviewer ? "[INT]" : "[YOU]")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(
                                            entry.role == .interviewer
                                                ? Color(red: 0.36, green: 0.82, blue: 0.98)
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
                                HStack(alignment: .top, spacing: 5) {
                                    Text(partial.role == .interviewer ? "[INT…]" : "[YOU…]")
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
}
