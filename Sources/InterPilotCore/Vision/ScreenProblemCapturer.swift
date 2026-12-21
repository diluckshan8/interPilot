import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct ShareableDisplayOption: Identifiable, Sendable, Equatable, Hashable {
    public let id: UInt32
    public let name: String
    public let width: Int
    public let height: Int

    public init(id: UInt32, name: String, width: Int, height: Int) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
    }
}

public struct ShareableWindowOption: Identifiable, Sendable, Equatable, Hashable {
    public let id: UInt32
    public let appBundleID: String
    public let appName: String
    public let title: String

    public init(id: UInt32, appBundleID: String, appName: String, title: String) {
        self.id = id
        self.appBundleID = appBundleID
        self.appName = appName
        self.title = title
    }

    public var displayLabel: String {
        if title.isEmpty {
            return appName
        }
        let clipped = title.count > 42 ? String(title.prefix(41)) + "…" : title
        return "\(appName) — \(clipped)"
    }
}

public enum ScreenProblemCaptureError: Error, LocalizedError {
    case noDisplayAvailable
    case captureFailed(String)
    case regionCropFailed

    public var errorDescription: String? {
        switch self {
        case .noDisplayAvailable:
            return "No active display found for screen capture."
        case .captureFailed(let message):
            return "Screen capture failed: \(message)"
        case .regionCropFailed:
            return "Could not crop the preset screen region."
        }
    }
}

public enum ScreenProblemCapturer {
    private static let maxEdgePixels = 3024

    public static func listTargets() async throws -> (displays: [ShareableDisplayOption], windows: [ShareableWindowOption]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let currentBundleID = Bundle.main.bundleIdentifier

        let displays = content.displays.enumerated().map { idx, display in
            let label = idx == 0 ? "Main Display (\(display.width)×\(display.height))" : "Display \(idx + 1) (\(display.width)×\(display.height))"
            return ShareableDisplayOption(
                id: display.displayID,
                name: label,
                width: display.width,
                height: display.height
            )
        }

        let windows = content.windows.compactMap { window -> ShareableWindowOption? in
            guard window.windowLayer == 0 else { return nil }
            guard window.frame.width >= 220, window.frame.height >= 160 else { return nil }
            guard let app = window.owningApplication else { return nil }
            if app.processID == currentPID { return nil }
            if let currentBundleID, app.bundleIdentifier == currentBundleID { return nil }
            let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !appName.isEmpty else { return nil }
            let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return ShareableWindowOption(
                id: window.windowID,
                appBundleID: app.bundleIdentifier,
                appName: appName,
                title: title
            )
        }
        .sorted { lhs, rhs in
            if lhs.appName != rhs.appName {
                return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return (displays, windows)
    }

    /// Captures the configured target strictly into RAM via `SCScreenshotManager`, excluding
    /// this app's own windows so the floating overlay never blocks the problem behind it.
    public static func captureCGImage(
        presetMode: ScreenCapturePresetMode,
        displayID: UInt32,
        windowID: UInt32,
        windowBundleID: String,
        region: NormalizedScreenRect
    ) async throws -> (image: CGImage, sourceLabel: String, effectiveMode: ScreenCapturePresetMode) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard !content.displays.isEmpty else {
            throw ScreenProblemCaptureError.noDisplayAvailable
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let currentBundleID = Bundle.main.bundleIdentifier
        let excludedApps = content.applications.filter { app in
            app.processID == currentPID || (currentBundleID != nil && app.bundleIdentifier == currentBundleID)
        }

        if presetMode == .window {
            let matchingWindow = resolveTargetWindow(
                in: content.windows,
                windowID: windowID,
                bundleID: windowBundleID,
                currentPID: currentPID,
                currentBundleID: currentBundleID
            )
            if let targetWindow = matchingWindow {
                let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
                let config = makeConfiguration(
                    pointWidth: max(1, Int(targetWindow.frame.width.rounded())),
                    pointHeight: max(1, Int(targetWindow.frame.height.rounded()))
                )
                do {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    let label = targetWindow.owningApplication?.applicationName ?? "Window"
                    return (image, label, .window)
                } catch {
                    // Fall through to display capture if the specific window disappeared mid-capture.
                }
            }
        }

        let targetDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays[0]
        let filter = SCContentFilter(display: targetDisplay, excludingApplications: excludedApps, exceptingWindows: [])
        let config = makeConfiguration(pointWidth: targetDisplay.width, pointHeight: targetDisplay.height)

        let fullImage: CGImage
        do {
            fullImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw ScreenProblemCaptureError.captureFailed(error.localizedDescription)
        }

        if presetMode == .region {
            let imgW = CGFloat(fullImage.width)
            let imgH = CGFloat(fullImage.height)
            let rawX = (CGFloat(region.x) * imgW).rounded(.down)
            let rawY = (CGFloat(region.y) * imgH).rounded(.down)
            let rawW = (CGFloat(region.width) * imgW).rounded(.up)
            let rawH = (CGFloat(region.height) * imgH).rounded(.up)

            let clampedX = min(max(rawX, 0), imgW - 1)
            let clampedY = min(max(rawY, 0), imgH - 1)
            let clampedW = min(max(rawW, 1), imgW - clampedX)
            let clampedH = min(max(rawH, 1), imgH - clampedY)

            let cropRect = CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
            guard let cropped = fullImage.cropping(to: cropRect) else {
                throw ScreenProblemCaptureError.regionCropFailed
            }
            return (cropped, "Preset Region", .region)
        }

        return (fullImage, "Display \(targetDisplay.width)×\(targetDisplay.height)", .display)
    }

    private static func resolveTargetWindow(
        in windows: [SCWindow],
        windowID: UInt32,
        bundleID: String,
        currentPID: pid_t,
        currentBundleID: String?
    ) -> SCWindow? {
        if windowID != 0,
           let exact = windows.first(where: { $0.windowID == windowID }) {
            return exact
        }

        guard !bundleID.isEmpty else { return nil }
        return windows
            .filter { window in
                guard window.windowLayer == 0,
                      window.frame.width >= 220,
                      window.frame.height >= 160,
                      let app = window.owningApplication else {
                    return false
                }
                if app.processID == currentPID { return false }
                if let currentBundleID, app.bundleIdentifier == currentBundleID { return false }
                return app.bundleIdentifier == bundleID
            }
            .max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })
    }

    private static func makeConfiguration(pointWidth: Int, pointHeight: Int) -> SCStreamConfiguration {
        let desiredW = max(2, pointWidth * 2)
        let desiredH = max(2, pointHeight * 2)
        let maxDim = max(desiredW, desiredH)
        let scale = maxDim > maxEdgePixels ? Double(maxEdgePixels) / Double(maxDim) : 1.0

        let config = SCStreamConfiguration()
        config.width = max(2, Int((Double(desiredW) * scale).rounded()))
        config.height = max(2, Int((Double(desiredH) * scale).rounded()))
        config.showsCursor = false
        config.capturesAudio = false
        return config
    }
}
