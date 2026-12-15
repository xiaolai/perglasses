import CoreGraphics
import Foundation

// MARK: - Issues #3 & #6: Settings Window Centering, Clamping & Safe Frame Persistence

/// Pure geometry and persistence helpers for centering, clamping, and safely restoring macOS window frames.
public enum WindowFramePlacer {
    /// Canonical AppKit autosave name for the Perglasses Settings window.
    public static let settingsAutosaveName = "PerglassesSettingsWindow"
    /// Corresponding `UserDefaults` key written by `NSWindow.saveFrame(usingName:)`.
    public static var settingsAutosaveDefaultsKey: String { "NSWindow Frame \(settingsAutosaveName)" }

    /// Effective minimum size capped to `visibleFrame.size` so very small displays never force off-screen overflow.
    public static func effectiveMinimumSize(_ minimumSize: CGSize, in visibleFrame: CGRect) -> CGSize {
        CGSize(
            width: min(max(0, minimumSize.width), max(0, visibleFrame.width)),
            height: min(max(0, minimumSize.height), max(0, visibleFrame.height))
        )
    }

    /// Returns `true` iff `frame` has finite coordinates and meets or exceeds `minimumSize`.
    public static func isValidFrame(_ frame: CGRect, minimumSize: CGSize) -> Bool {
        guard frame.minX.isFinite, frame.minY.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              minimumSize.width.isFinite, minimumSize.height.isFinite,
              minimumSize.width > 0, minimumSize.height > 0
        else {
            return false
        }
        return frame.width >= minimumSize.width && frame.height >= minimumSize.height
    }

    /// Guard for frame persistence: rejects degenerate frames (e.g. `1×1` pre-layout collapse) below `minimumSize`.
    public static func shouldPersistFrame(_ frame: CGRect, minimumSize: CGSize) -> Bool {
        isValidFrame(frame, minimumSize: minimumSize)
    }

    /// Centers `size` within `visibleFrame` and clamps both size and origin so no edge clips past `visibleFrame`.
    public static func centeredFrame(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        let clampedWidth = min(max(0, size.width), visibleFrame.width)
        let clampedHeight = min(max(0, size.height), visibleFrame.height)
        let rawX = visibleFrame.minX + (visibleFrame.width - clampedWidth) / 2.0
        let rawY = visibleFrame.minY + (visibleFrame.height - clampedHeight) / 2.0
        let clampedX = min(max(rawX, visibleFrame.minX), visibleFrame.maxX - clampedWidth)
        let clampedY = min(max(rawY, visibleFrame.minY), visibleFrame.maxY - clampedHeight)
        return CGRect(
            x: clampedX.rounded(.down),
            y: clampedY.rounded(.down),
            width: clampedWidth.rounded(.down),
            height: clampedHeight.rounded(.down)
        )
    }

    /// Clamps a restored or moved `frame` inside `visibleFrame` so no edge is clipped off-screen.
    public static func clampedFrame(_ frame: CGRect, in visibleFrame: CGRect) -> CGRect {
        clampedFrame(frame, minimumSize: .zero, in: visibleFrame)
    }

    /// Clamps `frame` inside `visibleFrame` while also enforcing `minimumSize` (capped to `visibleFrame.size`).
    public static func clampedFrame(_ frame: CGRect, minimumSize: CGSize, in visibleFrame: CGRect) -> CGRect {
        let effectiveMin = effectiveMinimumSize(minimumSize, in: visibleFrame)
        let clampedWidth = min(max(effectiveMin.width, frame.width), visibleFrame.width)
        let clampedHeight = min(max(effectiveMin.height, frame.height), visibleFrame.height)
        let clampedX = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - clampedWidth)
        let clampedY = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - clampedHeight)
        return CGRect(
            x: clampedX.rounded(.down),
            y: clampedY.rounded(.down),
            width: clampedWidth.rounded(.down),
            height: clampedHeight.rounded(.down)
        )
    }

    /// Resolves a restored frame against `minimumSize` and `visibleFrame`.
    /// If `restoredFrame` is `nil` or degenerate (e.g. `1×1` persisted by v0.5.3/v0.5.4), recovers to a centered `defaultSize` frame.
    public static func restoredOrDefaultFrame(
        restoredFrame: CGRect?,
        defaultSize: CGSize,
        minimumSize: CGSize,
        in visibleFrame: CGRect
    ) -> (frame: CGRect, didRecover: Bool) {
        let effectiveMin = effectiveMinimumSize(minimumSize, in: visibleFrame)
        if let restoredFrame, isValidFrame(restoredFrame, minimumSize: effectiveMin) {
            return (clampedFrame(restoredFrame, minimumSize: effectiveMin, in: visibleFrame), false)
        }
        return (centeredFrame(size: defaultSize, in: visibleFrame), restoredFrame != nil)
    }

    /// Parses an AppKit `NSWindow Frame <name>` string (`"x y w h [screenX screenY screenW screenH]"`).
    public static func parseAutosaveFrame(_ raw: String?) -> CGRect? {
        guard let raw else { return nil }
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 4,
              let x = Double(parts[0]), x.isFinite,
              let y = Double(parts[1]), y.isFinite,
              let width = Double(parts[2]), width.isFinite,
              let height = Double(parts[3]), height.isFinite
        else {
            return nil
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Formats a frame using AppKit's `NSWindow Frame` string layout.
    public static func formatAutosaveFrame(_ frame: CGRect, screenFrame: CGRect) -> String {
        let values: [Int] = [
            Int(frame.minX.rounded(.down)),
            Int(frame.minY.rounded(.down)),
            Int(frame.width.rounded(.down)),
            Int(frame.height.rounded(.down)),
            Int(screenFrame.minX.rounded(.down)),
            Int(screenFrame.minY.rounded(.down)),
            Int(screenFrame.width.rounded(.down)),
            Int(screenFrame.height.rounded(.down)),
        ]
        return values.map(String.init).joined(separator: " ") + " "
    }

    /// Persists `frame` to `defaults[key]` only when `shouldPersistFrame` passes; returns `true` if saved.
    @discardableResult
    public static func saveFrameIfValid(
        _ frame: CGRect,
        screenFrame: CGRect,
        minimumSize: CGSize,
        forKey key: String = settingsAutosaveDefaultsKey,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard shouldPersistFrame(frame, minimumSize: minimumSize) else {
            return false
        }
        defaults.set(formatAutosaveFrame(frame, screenFrame: screenFrame), forKey: key)
        return true
    }

    /// Loads and validates a persisted frame from `defaults[key]`, automatically healing corrupted/degenerate entries.
    public static func loadRestoredOrDefaultFrame(
        forKey key: String = settingsAutosaveDefaultsKey,
        defaults: UserDefaults = .standard,
        defaultSize: CGSize,
        minimumSize: CGSize,
        in visibleFrame: CGRect
    ) -> (frame: CGRect, didRecover: Bool) {
        let parsed = parseAutosaveFrame(defaults.string(forKey: key))
        let resolved = restoredOrDefaultFrame(
            restoredFrame: parsed,
            defaultSize: defaultSize,
            minimumSize: minimumSize,
            in: visibleFrame
        )
        if resolved.didRecover {
            _ = saveFrameIfValid(
                resolved.frame,
                screenFrame: visibleFrame,
                minimumSize: effectiveMinimumSize(minimumSize, in: visibleFrame),
                forKey: key,
                defaults: defaults
            )
        }
        return resolved
    }
}

// MARK: - Issue #4: Gravitas Bundle Resolution, Handoff Toast & MCP Installer

/// Resolves the installed Gravitas.app bundle URL in priority order.
public enum GravitasBundleResolver {
    /// Ordered bundle identifiers for Gravitas (`com.lixiaolai.gravitas.app` is primary).
    public static let bundleIdentifiers: [String] = [
        "com.lixiaolai.gravitas.app",
        "com.lixiaolai.gravitas",
        "com.lixiaolai.Gravitas",
    ]

    public static let defaultApplicationsPath = "/Applications/Gravitas.app"

    /// Resolves the first available Gravitas.app URL using injectable workspace/filesystem lookups.
    public static func resolveApplicationURL(
        lookup: (String) -> URL?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        for bundleID in bundleIdentifiers {
            if let url = lookup(bundleID) {
                return url
            }
        }
        if fileExists(defaultApplicationsPath) {
            return URL(fileURLWithPath: defaultApplicationsPath)
        }
        return nil
    }
}

/// Outcome of a `⌘T` / Talk to Result handoff, driving the non-blocking confirmation toast in the UI.
public struct GravitasHandoffResult: Sendable, Equatable {
    public let openedGravitas: Bool
    public let itemCount: Int
    public let indexGenID: UInt64
    public let prompt: String
    public let toastMessage: String

    public init(
        openedGravitas: Bool,
        itemCount: Int,
        indexGenID: UInt64,
        prompt: String,
        toastMessage: String
    ) {
        self.openedGravitas = openedGravitas
        self.itemCount = itemCount
        self.indexGenID = indexGenID
        self.prompt = prompt
        self.toastMessage = toastMessage
    }

    /// Default English toast copy for tests and non-localized callers.
    public static func defaultToastMessage(openedGravitas: Bool) -> String {
        if openedGravitas {
            return "Opened Gravitas — paste (⌘V) to chat"
        }
        return "Copied selection prompt — paste (⌘V) in Gravitas"
    }
}

/// Manages 1-click registration of the Perglasses MCP server in Gravitas / Antigravity `mcp_config.json`.
public enum GravitasMCPInstaller {
    public static let serverKey = "perglasses"
    public static let defaultHelperPath = "/Applications/Perglasses.app/Contents/Helpers/perglasses"

    /// Default Gravitas / Antigravity MCP config file path (`~/.gemini/antigravity/mcp_config.json`).
    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("mcp_config.json")
    }

    /// Resolves the best helper executable path (bundled helper if inside an `.app` bundle, else `/Applications/...`).
    public static func resolvedHelperPath(bundleURL: URL? = Bundle.main.bundleURL) -> String {
        if let bundleURL, bundleURL.pathExtension == "app" {
            let bundled = bundleURL.appendingPathComponent("Contents/Helpers/perglasses").path
            if FileManager.default.isExecutableFile(atPath: bundled) {
                return bundled
            }
        }
        return defaultHelperPath
    }

    /// Returns true if `mcp_config.json` already contains a valid `perglasses` MCP server entry.
    public static func isInstalled(at configURL: URL = defaultConfigURL) -> Bool {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any],
              let entry = servers[serverKey] as? [String: Any],
              let command = entry["command"] as? String,
              !command.isEmpty,
              let args = entry["args"] as? [String],
              args.contains("mcp")
        else {
            return false
        }
        return true
    }

    /// Returns a clean JSON snippet users can copy into any MCP client config.
    public static func configSnippet(helperPath: String = defaultHelperPath) -> String {
        """
        {
          "mcpServers": {
            "perglasses": {
              "command": "\(helperPath)",
              "args": ["mcp"]
            }
          }
        }
        """
    }

    /// Merges the `perglasses` MCP server entry into `configURL` without disturbing existing servers or keys.
    public static func install(
        at configURL: URL = defaultConfigURL,
        helperPath: String = defaultHelperPath
    ) throws {
        var root: [String: Any] = [:]
        if let existingData = try? Data(contentsOf: configURL),
           let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            root = parsed
        }
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        servers[serverKey] = [
            "command": helperPath,
            "args": ["mcp"],
        ]
        root["mcpServers"] = servers

        let parent = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: configURL, options: .atomic)
    }
}

// MARK: - Issue #5: Model Download Progress Formatting

/// Pure snapshot of the on-device embedding model download for UI & unit-test formatting.
public struct ModelDownloadSnapshot: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case needed
        case downloading
        case verifying
        case retrying(String)
        case failed(String)
        case ready
    }

    public let phase: Phase
    public let receivedBytes: Int64
    public let totalBytes: Int64
    public let bytesPerSecond: Double

    public init(phase: Phase, receivedBytes: Int64, totalBytes: Int64, bytesPerSecond: Double = 0) {
        self.phase = phase
        self.receivedBytes = max(0, receivedBytes)
        self.totalBytes = max(1, totalBytes)
        self.bytesPerSecond = max(0, bytesPerSecond)
    }

    public var fraction: Double {
        min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
    }

    public var percent: Int {
        Int((fraction * 100.0).rounded(.down))
    }

    /// True during `.downloading` before the first bytes arrive (shows indeterminate indicator).
    public var isIndeterminate: Bool {
        phase == .downloading && receivedBytes == 0
    }

    public var secondsLeft: Double? {
        guard phase == .downloading, bytesPerSecond > 0, receivedBytes < totalBytes else { return nil }
        return Double(totalBytes - receivedBytes) / bytesPerSecond
    }
}

/// Formats model download progress for Onboarding, Settings, and Menu Bar dropdown items.
public enum ModelDownloadProgressFormatter {
    private static let bytesPerMB: Double = 1_000_000.0

    /// Formats `"124 / 865 MB"` using decimal megabytes matching macOS Finder / `ByteCountFormatter(.file)`.
    public static func downloadedAndTotalMB(receivedBytes: Int64, totalBytes: Int64) -> String {
        let receivedMB = Int((Double(max(0, receivedBytes)) / bytesPerMB).rounded())
        let totalMB = Int((Double(max(1, totalBytes)) / bytesPerMB).rounded())
        return "\(receivedMB) / \(totalMB) MB"
    }

    /// Formats transfer speed in MB/s (e.g. `"18.4 MB/s"`), or `nil` if no rate sample yet.
    public static func speedMBps(_ bytesPerSecond: Double) -> String? {
        guard bytesPerSecond > 0 else { return nil }
        let mbps = bytesPerSecond / bytesPerMB
        return String(format: "%.1f MB/s", mbps)
    }

    /// Formats concise ETA text (e.g. `"40s left"`, `"2 min left"`, `"1h 5m left"`).
    public static func etaText(_ seconds: Double) -> String {
        let clamped = max(1, Int(seconds.rounded()))
        if clamped < 60 {
            return "\(clamped)s left"
        }
        let minutes = Int((Double(clamped) / 60.0).rounded())
        if minutes < 60 {
            return "\(minutes) min left"
        }
        let hours = clamped / 3600
        let remMinutes = (clamped % 3600) / 60
        return remMinutes > 0 ? "\(hours)h \(remMinutes)m left" : "\(hours)h left"
    }

    /// Detailed inline progress string for Onboarding & Settings:
    /// - 0 bytes: `"Starting download… (0 / 865 MB)"`
    /// - Mid-download: `"14% · 124 / 865 MB · 18.4 MB/s · 40s left"`
    /// - Verifying / Retrying / Failed / Ready
    public static func inlineDetail(_ snapshot: ModelDownloadSnapshot) -> String {
        switch snapshot.phase {
        case .needed:
            return "Not downloaded yet"
        case .downloading:
            let mb = downloadedAndTotalMB(receivedBytes: snapshot.receivedBytes, totalBytes: snapshot.totalBytes)
            if snapshot.isIndeterminate {
                return "Starting download… (\(mb))"
            }
            var parts: [String] = ["\(snapshot.percent)%", mb]
            if let speed = speedMBps(snapshot.bytesPerSecond) {
                parts.append(speed)
            }
            if let left = snapshot.secondsLeft {
                parts.append(etaText(left))
            }
            return parts.joined(separator: " · ")
        case .verifying:
            return "Checking the download…"
        case .retrying:
            return "Waiting for the network…"
        case .failed(let message):
            return message
        case .ready:
            return "Ready"
        }
    }

    /// Live disabled status item title for the Menu Bar dropdown while downloading/verifying/retrying,
    /// or `nil` when idle/ready/failed (so Decision #190 stays calm and menu bar icon stays static).
    public static func menuBarItemTitle(_ snapshot: ModelDownloadSnapshot) -> String? {
        switch snapshot.phase {
        case .downloading:
            let mb = downloadedAndTotalMB(receivedBytes: snapshot.receivedBytes, totalBytes: snapshot.totalBytes)
            if snapshot.isIndeterminate {
                return "Downloading AI Model… (\(mb))"
            }
            return "Downloading AI Model… \(snapshot.percent)% (\(mb))"
        case .verifying:
            return "Verifying AI Model…"
        case .retrying:
            return "Downloading AI Model… (waiting for network)"
        case .needed, .failed, .ready:
            return nil
        }
    }
}
