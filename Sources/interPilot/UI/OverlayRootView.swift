import InterPilotCore
import SwiftUI

public enum OverlayTab: String, Sendable, Equatable {
    case live
    case voice
    case settings
}

@MainActor
public final class OverlayNavigationState: ObservableObject {
    @Published public var activeTab: OverlayTab = .live

    public init(activeTab: OverlayTab = .live) {
        self.activeTab = activeTab
    }
}

public struct OverlayRootView: View {
    @ObservedObject var coordinator: InterviewSessionCoordinator
    @ObservedObject var settings: AppSettings
    @ObservedObject var navState: OverlayNavigationState
    public let onCaptureScreen: () -> Void
    public let onSelectScreenRegion: () -> Void
    public let onHideStealth: () -> Void
    public let onQuitApp: () -> Void

    public init(
        coordinator: InterviewSessionCoordinator,
        settings: AppSettings,
        navState: OverlayNavigationState,
        onCaptureScreen: @escaping () -> Void,
        onSelectScreenRegion: @escaping () -> Void,
        onHideStealth: @escaping () -> Void,
        onQuitApp: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.navState = navState
        self.onCaptureScreen = onCaptureScreen
        self.onSelectScreenRegion = onSelectScreenRegion
        self.onHideStealth = onHideStealth
        self.onQuitApp = onQuitApp
    }

    public var body: some View {
        VStack(spacing: 8) {
            topWindowChrome
            secondaryBar

            if let banner = coordinator.statusBanner, navState.activeTab == .live {
                statusBannerView(banner)
            }

            switch navState.activeTab {
            case .live:
                liveContentView
            case .voice:
                VoiceEnrollmentWizardView(
                    coordinator: coordinator,
                    settings: settings,
                    onClose: { navState.activeTab = .live }
                )
            case .settings:
                SettingsView(
                    coordinator: coordinator,
                    settings: settings,
                    onOpenEnrollment: { navState.activeTab = .voice },
                    onSelectScreenRegion: onSelectScreenRegion,
                    onClose: { navState.activeTab = .live }
                )
            }
        }
        .padding(11)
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
        .preferredColorScheme(.dark)
    }

    // MARK: - Row 1: Unified Top Window Chrome

    private var topWindowChrome: some View {
        HStack(spacing: 5) {
            statusPill(
                label: "Stealth",
                color: Color(red: 0.36, green: 0.82, blue: 0.98),
                dot: true
            )

            listeningStatusPill

            statusPill(
                label: coordinator.isModelWarm
                    ? (coordinator.lastTTFTMs.map { "Warm \($0)ms" } ?? "Warm")
                    : coordinator.modelStatusText,
                color: coordinator.isModelWarm ? Color(red: 0.65, green: 0.58, blue: 1.0) : .orange,
                dot: coordinator.isModelWarm
            )

            if coordinator.isClickThrough {
                statusPill(label: "Pass-Thru", color: .yellow, dot: true)
            }

            Spacer(minLength: 4)

            // Inline mode tabs: Live | Voice | Settings
            HStack(spacing: 3) {
                tabButton(tab: .live, symbol: "bolt.horizontal.circle", help: "Live Feed")
                tabButton(
                    tab: .voice,
                    symbol: coordinator.isEnrolled ? "person.wave.2.fill" : "person.badge.plus",
                    help: "Voice Calibration",
                    showGreenDot: coordinator.isEnrolled
                )
                tabButton(tab: .settings, symbol: "gearshape.fill", help: "Settings")
            }
            .padding(2)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1, height: 15)
                .padding(.horizontal, 1)

            // Stealth Hide (keeps app running)
            windowActionButton(
                symbol: "eye.slash",
                tint: .white.opacity(0.76),
                background: Color.white.opacity(0.08),
                help: "Hide Temporarily (⌘⇧H)",
                action: onHideStealth
            )

            // True Close / Quit App (terminates process & llama-server completely)
            windowActionButton(
                symbol: "xmark",
                tint: Color(red: 1.0, green: 0.45, blue: 0.48),
                background: Color(red: 0.95, green: 0.30, blue: 0.35).opacity(0.18),
                help: "Close & Quit App Completely (⌘Q)",
                action: onQuitApp
            )
        }
    }

    // MARK: - Row 2: Quick Action Bar (Live) or Sub-Header (Voice / Settings)

    @ViewBuilder
    private var secondaryBar: some View {
        switch navState.activeTab {
        case .live:
            HStack(spacing: 5) {
                quickActionPill(
                    label: coordinator.isListening ? "Pause" : "Listen",
                    symbol: coordinator.isListening ? "pause.fill" : "play.fill",
                    accent: coordinator.isListening ? Color(red: 0.35, green: 0.90, blue: 0.58) : nil,
                    help: "Start / Pause Listening (⌘⇧L)",
                    action: { coordinator.toggleListening() }
                )
                quickActionPill(
                    label: "Screen",
                    symbol: "viewfinder",
                    accent: Color(red: 0.72, green: 0.65, blue: 1.0),
                    help: "Capture Preset Screen (⌘⇧S)",
                    action: onCaptureScreen
                )
                quickActionPill(
                    label: "Region",
                    symbol: "crop",
                    help: "Preset Capture Region (⌘⇧P)",
                    action: onSelectScreenRegion
                )
                quickActionPill(
                    label: "Force",
                    symbol: "bolt.fill",
                    help: "Force Answer Latest Question (⌘⇧Enter)",
                    action: { coordinator.forceAnswerLatestInterviewer() }
                )
                Spacer(minLength: 2)
                quickActionPill(
                    label: "Clear",
                    symbol: "trash",
                    help: "Clear Session & Cache (⌘⇧K)",
                    action: { coordinator.clearMemory() }
                )
            }
        case .voice:
            subHeader(title: "Voice Calibration", symbol: "person.wave.2.fill")
        case .settings:
            subHeader(title: "Settings", symbol: "gearshape.fill")
        }
    }

    private func subHeader(title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Button {
                navState.activeTab = .live
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .bold))
                    Text("Live")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(Color(red: 0.36, green: 0.82, blue: 0.98))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(red: 0.36, green: 0.82, blue: 0.98).opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.65))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }

            Spacer()

            Text("⌘⇧H Hide")
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(.white.opacity(0.35))
        }
        .padding(.vertical, 2)
    }

    // MARK: - Live Feed Content

    private var liveContentView: some View {
        VStack(spacing: 8) {
            ScrollView(.vertical, showsIndicators: false) {
                if coordinator.answers.isEmpty {
                    emptyStateView
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(coordinator.answers.enumerated()), id: \.element.id) { idx, card in
                            AnswerCardView(
                                card: card,
                                isTopCard: idx == 0,
                                showInterviewerBadge: coordinator.detectedInterviewerCount > 1,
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
    }

    private func statusBannerView(_ banner: String) -> some View {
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

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 28)
            Image(systemName: coordinator.isEnrolled ? "waveform" : "person.wave.2")
                .font(.system(size: 24, weight: .light))
                .foregroundColor(.white.opacity(0.32))
            Text(coordinator.isListening ? "Listening for interviewer questions…" : "Press ⌘⇧L or click Listen to start")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.68))
            Text(coordinator.isEnrolled
                 ? "Your voice is filtered locally. Press ⌘⇧S to solve preset screen questions."
                 : "Run Voice Calibration so your own answers never trigger prompts.")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            if !coordinator.isEnrolled {
                Button("Calibrate My Voice (20s)") {
                    navState.activeTab = .voice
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
            Text("⌘⌥↑↓ Scroll")
            Text("✕ Quit")
            Spacer()
            Text(coordinator.activeAudioBackend)
                .foregroundColor(.white.opacity(0.38))
        }
        .font(.system(size: 8.8, weight: .medium, design: .monospaced))
        .foregroundColor(.white.opacity(0.35))
        .padding(.horizontal, 2)
    }

    // MARK: - Components

    private var listeningStatusPill: some View {
        let color: Color = coordinator.isListening ? Color(red: 0.35, green: 0.90, blue: 0.58) : .gray
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(coordinator.isListening ? "Live" : "Paused")
                .font(.system(size: 9.2, weight: .semibold))
                .foregroundColor(color.opacity(0.95))
                .lineLimit(1)
            HStack(spacing: 2) {
                audioBar(level: coordinator.micLevel, color: Color(red: 0.35, green: 0.90, blue: 0.58))
                audioBar(level: coordinator.systemLevel, color: Color(red: 0.36, green: 0.82, blue: 0.98))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
        .help("Mic (green) / System Audio (cyan) levels")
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
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.white.opacity(0.15))
            .frame(width: 3, height: 10)
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: 3, height: max(2, CGFloat(level) * 10))
            }
    }

    private func tabButton(tab: OverlayTab, symbol: String, help: String, showGreenDot: Bool = false) -> some View {
        let isActive = navState.activeTab == tab
        return Button {
            navState.activeTab = (isActive && tab != .live) ? .live : tab
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(isActive ? Color(red: 0.36, green: 0.82, blue: 0.98) : .white.opacity(0.68))
                    .frame(width: 22, height: 20)
                    .background(isActive ? Color(red: 0.36, green: 0.82, blue: 0.98).opacity(0.18) : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                if showGreenDot && !isActive {
                    Circle()
                        .fill(Color(red: 0.35, green: 0.90, blue: 0.58))
                        .frame(width: 4.5, height: 4.5)
                        .offset(x: -2, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func windowActionButton(
        symbol: String,
        tint: Color,
        background: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.8, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 22, height: 22)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func quickActionPill(
        label: String,
        symbol: String,
        accent: Color? = nil,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 8.8, weight: .semibold))
                Text(label)
                    .font(.system(size: 9.6, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(accent ?? .white.opacity(0.76))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((accent ?? Color.white).opacity(accent != nil ? 0.14 : 0.07))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke((accent ?? Color.white).opacity(accent != nil ? 0.25 : 0.09), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
