import InterPilotCore
import SwiftUI

public struct OverlayRootView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings
    public let onCaptureScreen: () -> Void
    public let onOpenEnrollment: () -> Void
    public let onOpenSettings: () -> Void
    public let onHideStealth: () -> Void
    public let onToggleClickThrough: () -> Void

    public init(
        coordinator: InterviewSessionCoordinator,
        settings: AppSettings,
        onCaptureScreen: @escaping () -> Void,
        onOpenEnrollment: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onHideStealth: @escaping () -> Void,
        onToggleClickThrough: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.onCaptureScreen = onCaptureScreen
        self.onOpenEnrollment = onOpenEnrollment
        self.onOpenSettings = onOpenSettings
        self.onHideStealth = onHideStealth
        self.onToggleClickThrough = onToggleClickThrough
    }

    public var body: some View {
        VStack(spacing: 8) {
            headerBar

            if let banner = coordinator.statusBanner {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                    Text(banner)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.82))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        coordinator.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // Reverse-chronological answer feed (newest pinned at top)
            ScrollView(.vertical, showsIndicators: false) {
                if coordinator.answers.isEmpty {
                    emptyStateView
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(coordinator.answers.enumerated()), id: \.element.id) { idx, card in
                            AnswerCardView(
                                card: card,
                                isTopCard: idx == 0,
                                onExpand: { coordinator.expandAnswer(id: card.id) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            LiveTranscriptStripView(coordinator: coordinator, settings: settings)

            footerHotkeyHint
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.06, green: 0.08, blue: 0.11).opacity(settings.overlayOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    coordinator.isClickThrough
                        ? Color.yellow.opacity(0.55)
                        : Color.white.opacity(0.16),
                    lineWidth: coordinator.isClickThrough ? 1.2 : 0.9
                )
        )
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            statusPill(
                label: "Stealth ON",
                color: Color(red: 0.36, green: 0.82, blue: 0.98),
                dot: true
            )

            statusPill(
                label: coordinator.isListening ? "Listening" : "Paused",
                color: coordinator.isListening ? Color(red: 0.35, green: 0.90, blue: 0.58) : .gray,
                dot: coordinator.isListening
            )

            statusPill(
                label: coordinator.isModelWarm ? (coordinator.lastTTFTMs.map { "Warm \($0)ms" } ?? "Model Warm") : coordinator.modelStatusText,
                color: coordinator.isModelWarm ? Color(red: 0.65, green: 0.58, blue: 1.0) : .orange,
                dot: coordinator.isModelWarm
            )

            if coordinator.isClickThrough {
                statusPill(label: "Click-Thru", color: .yellow, dot: true)
            }

            Spacer(minLength: 2)

            // Tiny dual audio level bars (Mic = green, System = cyan)
            HStack(spacing: 3) {
                audioBar(level: coordinator.micLevel, color: Color(red: 0.35, green: 0.90, blue: 0.58))
                audioBar(level: coordinator.systemLevel, color: Color(red: 0.36, green: 0.82, blue: 0.98))
            }
            .help("Mic (green) / System Audio (cyan) levels")

            headerButton(
                symbol: coordinator.isListening ? "pause.fill" : "play.fill",
                help: "Start / Pause Listening (⌘⇧L)",
                action: { coordinator.toggleListening() }
            )
            headerButton(
                symbol: "viewfinder",
                help: "Capture Preset Screen for Coding / SQL (⌘⇧S)",
                action: onCaptureScreen
            )
            headerButton(
                symbol: "bolt.fill",
                help: "Force Answer Latest Interviewer Utterance (⌘⇧Enter)",
                action: { coordinator.forceAnswerLatestInterviewer() }
            )
            headerButton(
                symbol: "trash",
                help: "Clear Memory / New Interview (⌘⇧K)",
                action: { coordinator.clearMemory() }
            )
            headerButton(
                symbol: coordinator.isEnrolled ? "person.wave.2.fill" : "person.badge.plus",
                help: "Voiceprint Enrollment Wizard",
                action: onOpenEnrollment
            )
            headerButton(
                symbol: "gearshape",
                help: "Settings",
                action: onOpenSettings
            )
            headerButton(
                symbol: "eye.slash",
                help: "Instant Stealth Hide (⌘⇧H)",
                action: onHideStealth
            )
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 28)
            Image(systemName: coordinator.isEnrolled ? "waveform" : "person.wave.2")
                .font(.system(size: 24, weight: .light))
                .foregroundColor(.white.opacity(0.32))
            Text(coordinator.isListening ? "Listening for interviewer questions…" : "Press ⌘⇧L to start listening")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.62))
            Text(coordinator.isEnrolled
                 ? "Your voice is filtered locally and retained in rolling memory only."
                 : "Tip: Run Voice Enrollment so your own answers never trigger prompts.")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.40))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            if !coordinator.isEnrolled {
                Button("Enroll My Voice (20s)") {
                    onOpenEnrollment()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 4)
            }
            Spacer(minLength: 28)
        }
        .frame(maxWidth: .infinity)
    }

    private var footerHotkeyHint: some View {
        HStack(spacing: 8) {
            Text("⌘⇧H Hide")
            Text("⌘⇧L Listen")
            Text("⌘⇧S Screen")
            Text("⌘⇧↵ Force")
            Text("⌘⇧M Pass-Thru")
            Spacer()
            Text(coordinator.activeAudioBackend)
                .foregroundColor(.white.opacity(0.38))
        }
        .font(.system(size: 8.8, weight: .medium, design: .monospaced))
        .foregroundColor(.white.opacity(0.35))
        .padding(.horizontal, 2)
    }

    private func statusPill(label: String, color: Color, dot: Bool) -> some View {
        HStack(spacing: 4) {
            if dot {
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(label)
                .font(.system(size: 9.2, weight: .semibold))
                .foregroundColor(color.opacity(0.95))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
    }

    private func audioBar(level: Float, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white.opacity(0.14))
            .frame(width: 4, height: 14)
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color)
                    .frame(width: 4, height: max(2, CGFloat(level) * 14))
            }
    }

    private func headerButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 21, height: 21)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
