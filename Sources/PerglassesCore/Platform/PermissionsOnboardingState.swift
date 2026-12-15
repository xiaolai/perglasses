import CoreGraphics
import Foundation

// MARK: - Permission Inventory & Tiers

public enum PerglassesPermissionTier: String, Sendable, Equatable, Hashable {
    case recommended
    case optionalFeatures

    public var sectionTitle: String {
        switch self {
        case .recommended:
            return "Recommended"
        case .optionalFeatures:
            return "Optional Features"
        }
    }
}

public enum PerglassesPermissionID: String, CaseIterable, Identifiable, Sendable, Hashable {
    case accessibility
    case fullDiskAccess
    case microphone
    case speechRecognition
    case screenRecording
    case automation
    case inputMonitoring

    public var id: String { rawValue }

    public static var recommendedPermissions: [PerglassesPermissionID] {
        [.accessibility, .fullDiskAccess]
    }

    public static var optionalFeaturePermissions: [PerglassesPermissionID] {
        [.microphone, .speechRecognition, .screenRecording, .automation, .inputMonitoring]
    }

    public var tier: PerglassesPermissionTier {
        switch self {
        case .accessibility, .fullDiskAccess:
            return .recommended
        case .microphone, .speechRecognition, .screenRecording, .automation, .inputMonitoring:
            return .optionalFeatures
        }
    }

    public var title: String {
        switch self {
        case .accessibility:
            return "Accessibility"
        case .fullDiskAccess:
            return "Full Disk Access"
        case .microphone:
            return "Microphone"
        case .speechRecognition:
            return "Speech Recognition"
        case .screenRecording:
            return "Screen Recording"
        case .automation:
            return "Automation"
        case .inputMonitoring:
            return "Input Monitoring"
        }
    }

    public var benefitCopy: String {
        switch self {
        case .accessibility:
            return "Auto-paste snippets, snap windows, search menu bars, and authorize OS Control."
        case .fullDiskAccess:
            return "Index Safari bookmarks and protected macOS folders without silent skips."
        case .microphone:
            return "Dictate local .pgflow workflows with on-device voice input."
        case .speechRecognition:
            return "Transcribe spoken workflow descriptions locally on your Mac."
        case .screenRecording:
            return "Show full window titles in Window Switcher on macOS 15 and newer."
        case .automation:
            return "Jump to exact moments in QuickTime Player and switch open browser tabs."
        case .inputMonitoring:
            return "Detect physical keyboard or mouse takeover instantly during Interactive OS Control."
        }
    }

    public var symbolName: String {
        switch self {
        case .accessibility:
            return "accessibility"
        case .fullDiskAccess:
            return "externaldrive.badge.checkmark"
        case .microphone:
            return "mic.fill"
        case .speechRecognition:
            return "waveform"
        case .screenRecording:
            return "rectangle.dashed.badge.record"
        case .automation:
            return "gearshape.2"
        case .inputMonitoring:
            return "keyboard"
        }
    }

    public var macSystemSettingsURL: String {
        switch self {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .fullDiskAccess:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .automation:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        }
    }

    /// True when the macOS System Settings privacy table supports dragging an app or helper binary into the list.
    public var usesDragHelper: Bool {
        switch self {
        case .accessibility, .fullDiskAccess, .screenRecording, .inputMonitoring:
            return true
        case .microphone, .speechRecognition, .automation:
            return false
        }
    }

    /// True when macOS requires relaunching the app process for a newly granted TCC entry to take effect.
    public var requiresAppRelaunch: Bool {
        switch self {
        case .fullDiskAccess, .screenRecording, .inputMonitoring:
            return true
        case .accessibility, .microphone, .speechRecognition, .automation:
            return false
        }
    }

    /// True when this permission can be requested natively in-process before falling back to System Settings.
    public var supportsNativePrompt: Bool {
        switch self {
        case .microphone, .speechRecognition:
            return true
        case .accessibility, .fullDiskAccess, .screenRecording, .automation, .inputMonitoring:
            return false
        }
    }

    /// True when the `perglasses-control` XPC broker also depends on this TCC permission.
    public var isBrokerSharedPermission: Bool {
        self == .accessibility
    }
}

// MARK: - Normalized Permission Status

public enum PerglassesPermissionStatus: String, Sendable, Equatable {
    case granted
    case notDetermined
    case denied
    case restricted
    case needsRelaunch
    case brokerMismatch
    case systemManaged

    public var badgeLabel: String {
        switch self {
        case .granted:
            return "Granted"
        case .notDetermined:
            return "Not Set"
        case .denied:
            return "Denied"
        case .restricted:
            return "Restricted"
        case .needsRelaunch:
            return "Relaunch Required"
        case .brokerMismatch:
            return "Helper Needs Refresh"
        case .systemManaged:
            return "On Demand"
        }
    }

    public var isGranted: Bool {
        self == .granted
    }
}

// MARK: - Full Disk Access Read-Only Probe

public enum FullDiskAccessProbe: Sendable {
    /// Default protected paths inside the current user's home directory that macOS TCC gates behind Full Disk Access.
    /// Read-only `access(path, R_OK)` or `FileHandle(forReadingAtPath:)` never mutates files or triggers a TCC prompt.
    public static func defaultCandidatePaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
        [
            "\(homeDirectory)/Library/Safari/Bookmarks.plist",
            "\(homeDirectory)/Library/Safari/CloudTabs.db",
            "\(homeDirectory)/Library/Application Support/com.apple.TCC/TCC.db",
            "\(homeDirectory)/Library/Mail",
        ]
    }

    /// Checks whether the current process can read at least one TCC-protected Full Disk Access path.
    /// Returns `.granted` when readable, `.notDetermined` when denied or unavailable.
    public static func probe(
        candidatePaths: [String] = defaultCandidatePaths(),
        isReadable: (String) -> Bool = defaultIsReadable
    ) -> PerglassesPermissionStatus {
        for path in candidatePaths {
            if isReadable(path) {
                return .granted
            }
        }
        return .notDetermined
    }

    public static func defaultIsReadable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            return false
        }
        if isDir.boolValue {
            return (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return false
        }
        defer { try? handle.close() }
        return true
    }
}

// MARK: - Dual-Process TCC Attribution Target

public struct PermissionsDragTarget: Equatable, Sendable {
    public let fileURL: URL
    public let displayName: String
    public let captionPath: String?
    public let isAppBundle: Bool

    public init(
        fileURL: URL,
        displayName: String,
        captionPath: String? = nil,
        isAppBundle: Bool
    ) {
        self.fileURL = fileURL
        self.displayName = displayName
        self.captionPath = captionPath
        self.isAppBundle = isAppBundle
    }

    /// Resolves the exact TCC-responsible target URL for a permission:
    /// - Standard app permissions (and bundled `Contents/Helpers/perglasses-control` inside `.app/`): `Perglasses.app`
    /// - Standalone dev/helper `perglasses-control` binary when broker attribution is mismatched outside `.app/`: the helper executable with an abbreviated parent path caption
    public static func resolve(
        for permission: PerglassesPermissionID,
        appBundleURL: URL,
        brokerBinaryURL: URL? = nil,
        brokerAttributionMismatch: Bool = false
    ) -> PermissionsDragTarget? {
        guard permission.usesDragHelper else { return nil }

        let appIsBundle = appBundleURL.pathExtension.lowercased() == "app"
        if permission.isBrokerSharedPermission,
           brokerAttributionMismatch,
           let brokerBinaryURL,
           !appIsBundle {
            return makeTarget(from: brokerBinaryURL)
        }

        return makeTarget(from: appBundleURL)
    }

    private static func makeTarget(from url: URL) -> PermissionsDragTarget {
        let isBundle = url.pathExtension.lowercased() == "app"
        let rawName = url.deletingPathExtension().lastPathComponent
        let fallbackName = url.lastPathComponent
        let displayName = isBundle
            ? (rawName.isEmpty ? "Perglasses" : rawName)
            : (fallbackName.isEmpty ? "perglasses-control" : fallbackName)
        let captionPath: String? = isBundle ? nil : abbreviatedPath(url.path)
        return PermissionsDragTarget(
            fileURL: url,
            displayName: displayName,
            captionPath: captionPath,
            isAppBundle: isBundle
        )
    }

    private static func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if !home.isEmpty, path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Slot State Machine

public enum PermissionRestartReason: Equatable, Sendable {
    case appRelaunchForFullDiskAccess
    case appRelaunchForScreenRecording
    case appRelaunchForInputMonitoring
    case restartControlBrokerForAccessibility

    public var guidanceCopy: String {
        switch self {
        case .appRelaunchForFullDiskAccess:
            return "Relaunch Perglasses to activate Full Disk Access."
        case .appRelaunchForScreenRecording:
            return "Relaunch Perglasses to activate Screen Recording."
        case .appRelaunchForInputMonitoring:
            return "Relaunch Perglasses to activate Input Monitoring."
        case .restartControlBrokerForAccessibility:
            return "Refresh the OS Control helper so Accessibility takes effect."
        }
    }

    public var actionButtonTitle: String {
        switch self {
        case .appRelaunchForFullDiskAccess, .appRelaunchForScreenRecording, .appRelaunchForInputMonitoring:
            return "Relaunch App"
        case .restartControlBrokerForAccessibility:
            return "Restart Helper"
        }
    }
}

public enum PermissionSlotState: Equatable, Sendable {
    case idle
    case awaitingSystemSettings
    case needsRestart(PermissionRestartReason)
    case granted
}

public struct PerglassesPermissionsStateMachine: Equatable, Sendable {
    public private(set) var slots: [PerglassesPermissionID: PermissionSlotState]
    public private(set) var activeSlot: PerglassesPermissionID?

    public init(
        initialStates: [PerglassesPermissionID: PermissionSlotState] = [:],
        activeSlot: PerglassesPermissionID? = nil
    ) {
        var resolved: [PerglassesPermissionID: PermissionSlotState] = [:]
        for id in PerglassesPermissionID.allCases {
            resolved[id] = initialStates[id] ?? .idle
        }
        self.slots = resolved
        if let activeSlot, resolved[activeSlot] == .awaitingSystemSettings {
            self.activeSlot = activeSlot
        } else {
            self.activeSlot = nil
        }
    }

    public func slotState(for id: PerglassesPermissionID) -> PermissionSlotState {
        slots[id] ?? .idle
    }

    public mutating func beginAwaiting(_ id: PerglassesPermissionID, force: Bool = false) {
        if let previous = activeSlot, previous != id, slots[previous] == .awaitingSystemSettings {
            slots[previous] = .idle
        }
        guard force || slots[id] != .granted else {
            activeSlot = nil
            return
        }
        slots[id] = .awaitingSystemSettings
        activeSlot = id
    }

    public mutating func cancelActive() {
        if let previous = activeSlot, slots[previous] == .awaitingSystemSettings {
            slots[previous] = .idle
        }
        activeSlot = nil
    }

    public mutating func markGranted(_ id: PerglassesPermissionID) {
        slots[id] = .granted
        if activeSlot == id {
            activeSlot = nil
        }
    }

    public mutating func markNeedsRestart(_ id: PerglassesPermissionID, reason: PermissionRestartReason) {
        slots[id] = .needsRestart(reason)
        if activeSlot == id {
            activeSlot = nil
        }
    }

    public mutating func reconcile(
        grantedIDs: Set<PerglassesPermissionID>,
        restartRequiredIDs: [PerglassesPermissionID: PermissionRestartReason] = [:]
    ) {
        for id in PerglassesPermissionID.allCases {
            if grantedIDs.contains(id) {
                slots[id] = .granted
                if activeSlot == id {
                    activeSlot = nil
                }
            } else if let reason = restartRequiredIDs[id] {
                if slots[id] != .awaitingSystemSettings {
                    slots[id] = .needsRestart(reason)
                }
            } else if slots[id] == .granted || slots[id] != .awaitingSystemSettings {
                slots[id] = .idle
            }
        }
    }
}

// MARK: - Dual-Process Accessibility Reconciliation Helper

public enum DualProcessAccessibilityPolicy: Sendable {
    /// Reconciles `Perglasses.app` Accessibility trust with `perglasses-control` XPC broker trust.
    /// - Both trusted (or broker not running/reachable while app is trusted): `.granted`
    /// - App trusted, broker explicitly reports `tcc_trusted == false`: `.brokerMismatch`
    /// - App untrusted: `.notDetermined`
    public static func status(
        appTrusted: Bool,
        brokerTrusted: Bool?
    ) -> PerglassesPermissionStatus {
        guard appTrusted else {
            return .notDetermined
        }
        if let brokerTrusted, !brokerTrusted {
            return .brokerMismatch
        }
        return .granted
    }
}

// MARK: - System Settings Window Geometry (CG -> AppKit)

public enum SystemSettingsWindowGeometry: Sendable {
    /// Converts a CoreGraphics global top-left rectangle (`CGWindowBounds`) into AppKit global
    /// bottom-left coordinates using the primary display's full height (`NSScreen.screens.first?.frame.height`).
    public static func cgToAppKitRect(
        cgBounds: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect {
        let appKitY = primaryScreenHeight - (cgBounds.origin.y + cgBounds.height)
        return CGRect(
            x: cgBounds.origin.x,
            y: appKitY,
            width: cgBounds.width,
            height: cgBounds.height
        )
    }

    /// Computes the anchored Drag-Helper `NSPanel` frame aligned over the bottom of System Settings'
    /// right-hand detail pane, clamped inside the enclosing screen's `visibleFrame`.
    public static func anchorFrame(
        settingsCGBounds: CGRect,
        primaryScreenHeight: CGFloat,
        visibleScreenFrame: CGRect,
        panelMinWidth: CGFloat = 380,
        panelMaxWidth: CGFloat = 440,
        panelHeight: CGFloat = 104,
        sidebarEstimate: CGFloat = 220,
        horizontalMargin: CGFloat = 24,
        bottomInset: CGFloat = 12
    ) -> CGRect {
        let settingsRect = cgToAppKitRect(
            cgBounds: settingsCGBounds,
            primaryScreenHeight: primaryScreenHeight
        )
        let preferredWidth = min(
            panelMaxWidth,
            max(panelMinWidth, settingsRect.width - sidebarEstimate - horizontalMargin)
        )
        let clampedWidth = min(preferredWidth, max(1, visibleScreenFrame.width))
        let clampedHeight = min(panelHeight, max(1, visibleScreenFrame.height))

        let rawX = settingsRect.minX + min(sidebarEstimate, settingsRect.width * 0.25)
        let rawY = settingsRect.minY + bottomInset

        let minX = visibleScreenFrame.minX
        let maxX = max(minX, visibleScreenFrame.maxX - clampedWidth)
        let minY = visibleScreenFrame.minY
        let maxY = max(minY, visibleScreenFrame.maxY - clampedHeight)

        let clampedX = min(max(rawX, minX), maxX)
        let clampedY = min(max(rawY, minY), maxY)

        return CGRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: clampedWidth.rounded(),
            height: clampedHeight.rounded()
        )
    }

    /// Graceful on-screen fallback frame when System Settings is still launching or on another Space.
    public static func fallbackFrame(
        visibleScreenFrame: CGRect,
        panelWidth: CGFloat = 400,
        panelHeight: CGFloat = 104,
        inset: CGFloat = 48
    ) -> CGRect {
        let clampedWidth = min(panelWidth, max(1, visibleScreenFrame.width))
        let clampedHeight = min(panelHeight, max(1, visibleScreenFrame.height))

        let rawX = visibleScreenFrame.minX + inset
        let rawY = visibleScreenFrame.minY + inset

        let maxX = max(visibleScreenFrame.minX, visibleScreenFrame.maxX - clampedWidth)
        let maxY = max(visibleScreenFrame.minY, visibleScreenFrame.maxY - clampedHeight)

        return CGRect(
            x: min(max(rawX, visibleScreenFrame.minX), maxX).rounded(),
            y: min(max(rawY, visibleScreenFrame.minY), maxY).rounded(),
            width: clampedWidth.rounded(),
            height: clampedHeight.rounded()
        )
    }
}
