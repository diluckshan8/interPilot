import Darwin
import Foundation

/// Prevents persistent HTTP/window-state disk caches and releases freed transient session data
/// on Delete (`clearMemory`) and app Quit without touching enrolled voiceprints or user settings.
public enum SessionCacheCleaner {
    public static func configureZeroDiskCaching() {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0, diskPath: nil)
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    public static func purgeTransientSessionData(isAppQuitting: Bool) {
        URLCache.shared.removeAllCachedResponses()

        let fm = FileManager.default
        let bundleID = Bundle.main.bundleIdentifier ?? "com.local.interPilot"

        if let libraryURL = fm.urls(for: .libraryDirectory, in: .userDomainMask).first {
            // 1. Remove any transient HTTPStorages created by URLSession
            let httpStorage = libraryURL.appendingPathComponent("HTTPStorages/\(bundleID)", isDirectory: true)
            try? fm.removeItem(at: httpStorage)

            // 2. Remove Saved Application State on quit
            if isAppQuitting {
                let savedState = libraryURL.appendingPathComponent("Saved Application State/\(bundleID).savedState", isDirectory: true)
                try? fm.removeItem(at: savedState)
            }

            // 3. Remove transient items inside Caches/<bundleID>/ while preserving compiled Metal shader cache
            let appCacheDir = libraryURL.appendingPathComponent("Caches/\(bundleID)", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(
                at: appCacheDir,
                includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants]
            ) {
                for entry in entries {
                    let name = entry.lastPathComponent
                    if name == "com.apple.metal" || name.hasPrefix("com.apple.metal") {
                        continue
                    }
                    try? fm.removeItem(at: entry)
                }
            }
        }

        // 4. Remove any transient temp files scoped to this app
        let tempDir = fm.temporaryDirectory
        if let tempEntries = try? fm.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) {
            let lowerBundle = bundleID.lowercased()
            for entry in tempEntries {
                let lowerName = entry.lastPathComponent.lowercased()
                if lowerName.hasPrefix(lowerBundle) || lowerName.hasPrefix("interpilot") {
                    try? fm.removeItem(at: entry)
                }
            }
        }

        // 5. Return freed heap pages immediately to macOS unified memory
        _ = Darwin.malloc_zone_pressure_relief(nil, 0)
    }
}
