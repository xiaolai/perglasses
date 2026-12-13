import Carbon.HIToolbox
import Foundation

/// Status of macOS Spotlight's `⌘Space` shortcut relative to Perglasses.
public enum SpotlightHotkeyStatus: Equatable, Sendable {
    case takenBySpotlight
    case takenByOther(String)
    case claimedByPerglasses
    case available
}

/// Pure, unit-testable inspector for macOS `com.apple.symbolichotkeys` (`AppleSymbolicHotKeys`, key `64`)
/// and Carbon `CopySymbolicHotKeys` entries, powering live-polling `⌘Space` Spotlight handoff.
public enum SpotlightHotkeyInspector {
    public static let spotlightSymbolicHotKeyID = "64"
    public static let finderSearchSymbolicHotKeyID = "65"
    public static let spaceKeyCode = kVK_Space // 49
    public static let commandCocoaModifierMask = 0x100000 // NSEvent.ModifierFlags.command.rawValue
    public static let relevantCocoaModifierMask = 0x1E0000 // shift | control | option | command
    public static let commandCarbonModifierMask = UInt32(cmdKey) // 0x0100
    public static let relevantCarbonModifierMask: UInt32 = 0xFF00

    public static let keyboardShortcutsDeepLinkURL = URL(
        string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts"
    )!
    public static let keyboardSettingsFallbackURL = URL(
        string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    )!

    /// Synchronizes and reads `AppleSymbolicHotKeys` from `com.apple.symbolichotkeys` preferences.
    public static func readLivePlistSymbolicHotKeys() -> [String: Any]? {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any]
    }

    /// Reads Carbon's `CopySymbolicHotKeys` array.
    public static func readLiveCarbonSymbolicHotKeys() -> [[String: Any]]? {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr else { return nil }
        return list?.takeRetainedValue() as? [[String: Any]]
    }

    /// Evaluates live `⌘Space` handoff status combining `com.apple.symbolichotkeys` key `64` with `CopySymbolicHotKeys`.
    public static func liveStatus(currentHotkeySpec: String?) -> SpotlightHotkeyStatus {
        evaluate(
            currentHotkeySpec: currentHotkeySpec,
            symbolicHotKeyEntries: readLiveCarbonSymbolicHotKeys(),
            plistSymbolicHotKeys: readLivePlistSymbolicHotKeys()
        )
    }

    /// Returns a human-readable conflict description for `⌘Space` if macOS currently claims it, else `nil`.
    public static func liveCommandSpaceConflict() -> String? {
        commandSpaceConflict(
            symbolicHotKeyEntries: readLiveCarbonSymbolicHotKeys(),
            plistSymbolicHotKeys: readLivePlistSymbolicHotKeys()
        )
    }

    /// Pure deterministic evaluator suitable for unit tests and live polling.
    ///
    /// Precedence:
    /// 1. If Perglasses already owns `"cmd+space"`, returns `.claimedByPerglasses`.
    /// 2. If `com.apple.symbolichotkeys` explicitly contains key `"64"` (Spotlight Show Search):
    ///    - When enabled and bound to `⌘Space` (`keyCode == 49`, `modifiers == command`), returns `.takenBySpotlight`.
    ///    - When disabled (or rebound away from `⌘Space`), checks whether any *other* enabled plist entry owns `⌘Space`
    ///      (e.g. Input Sources key 60/61 or Finder Search key 65); if not, returns `.available` immediately without
    ///      waiting for stale Carbon caches.
    /// 3. If key `"64"` is absent from the plist (untouched macOS factory default), falls back to `CopySymbolicHotKeys`
    ///    entries (and any other explicit plist entries) to determine whether Spotlight or another system shortcut claims `⌘Space`.
    public static func evaluate(
        currentHotkeySpec: String?,
        symbolicHotKeyEntries: [[String: Any]]?,
        plistSymbolicHotKeys: [String: Any]?
    ) -> SpotlightHotkeyStatus {
        if currentHotkeySpec?.lowercased() == "cmd+space" {
            return .claimedByPerglasses
        }
        if let conflict = commandSpaceConflict(
            symbolicHotKeyEntries: symbolicHotKeyEntries,
            plistSymbolicHotKeys: plistSymbolicHotKeys
        ) {
            if conflict.localizedCaseInsensitiveContains("Spotlight") {
                return .takenBySpotlight
            }
            return .takenByOther(conflict)
        }
        return .available
    }

    /// Pure deterministic conflict check for `⌘Space` (`kVK_Space` + `cmdKey`).
    public static func commandSpaceConflict(
        symbolicHotKeyEntries: [[String: Any]]?,
        plistSymbolicHotKeys: [String: Any]?
    ) -> String? {
        if let plist = plistSymbolicHotKeys {
            // Check key "64" (Show Spotlight Search) explicitly first — this updates immediately when toggled in System Settings.
            if let entry64 = plist[spotlightSymbolicHotKeyID] as? [String: Any] {
                if isPlistEntryEnabledForCommandSpace(entry64, defaultIsCommandSpace: true) {
                    return "Spotlight uses ⌘Space"
                }
                // Key 64 is explicitly disabled or moved away from ⌘Space. Check if any OTHER plist entry claims ⌘Space.
                if let otherConflict = otherPlistCommandSpaceConflict(in: plist) {
                    return otherConflict
                }
                return nil
            }
            // Key 64 not explicitly written yet; still check if another explicit plist entry claims ⌘Space.
            if let otherConflict = otherPlistCommandSpaceConflict(in: plist) {
                return otherConflict
            }
        }

        // Fall back to Carbon CopySymbolicHotKeys (reflects factory defaults when key 64 is absent from plist).
        if let entries = symbolicHotKeyEntries {
            let taken = entries.contains { entry in
                (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                    && (entry[kHISymbolicHotKeyCode as String] as? Int) == spaceKeyCode
                    && (entry[kHISymbolicHotKeyModifiers as String] as? Int).map {
                        UInt32($0) & relevantCarbonModifierMask
                    } == commandCarbonModifierMask
            }
            if taken {
                return "Spotlight uses ⌘Space"
            }
        }
        return nil
    }

    private static func otherPlistCommandSpaceConflict(in plist: [String: Any]) -> String? {
        for (key, raw) in plist where key != spotlightSymbolicHotKeyID {
            guard let entry = raw as? [String: Any] else { continue }
            if isPlistEntryEnabledForCommandSpace(entry, defaultIsCommandSpace: false) {
                switch key {
                case "60", "61":
                    return "Switching input sources uses ⌘Space"
                case finderSearchSymbolicHotKeyID:
                    return "Finder's search window uses ⌘Space"
                default:
                    return "macOS uses ⌘Space for one of its shortcuts"
                }
            }
        }
        return nil
    }

    private static func isPlistEntryEnabledForCommandSpace(
        _ entry: [String: Any],
        defaultIsCommandSpace: Bool
    ) -> Bool {
        let enabled: Bool
        if let boolVal = entry["enabled"] as? Bool {
            enabled = boolVal
        } else if let numVal = entry["enabled"] as? NSNumber {
            enabled = numVal.boolValue
        } else {
            return false
        }
        guard enabled else { return false }

        guard let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Any],
              params.count >= 3,
              let keyCode = intValue(params[1]),
              let modifiers = intValue(params[2]) else {
            return defaultIsCommandSpace
        }
        return keyCode == spaceKeyCode && (modifiers & relevantCocoaModifierMask) == commandCocoaModifierMask
    }

    private static func intValue(_ any: Any) -> Int? {
        if let i = any as? Int { return i }
        if let n = any as? NSNumber { return n.intValue }
        return nil
    }
}

/// Deterministic bare-Command (`⌘`) double-tap state machine.
///
/// Guarantees zero misfires on normal chords (`⌘C`, `⌘V`, `⇧⌘Space`), slow taps, long `⌘`-holds,
/// `⌘`-clicks, or triple taps:
/// - Both taps must be bare `⌘` (zero Shift/Option/Control).
/// - Each tap hold duration must be `<= maxTapDuration` (default `250 ms`).
/// - Gap between first tap release and second tap press must be `<= maxDoubleTapInterval` (default `320 ms`).
/// - Any intervening `keyDown` or `mouseDown` immediately invalidates the sequence.
public struct DoubleCommandTapDetector: Equatable, Sendable {
    public let maxTapDuration: TimeInterval
    public let maxDoubleTapInterval: TimeInterval

    private enum State: Equatable, Sendable {
        case idle
        case firstPress(startedAt: TimeInterval)
        case awaitingSecondPress(firstReleasedAt: TimeInterval)
        case secondPress(startedAt: TimeInterval)
        case invalidatedWhileCommandHeld
    }

    private var state: State = .idle

    public init(maxTapDuration: TimeInterval = 0.25, maxDoubleTapInterval: TimeInterval = 0.32) {
        self.maxTapDuration = maxTapDuration
        self.maxDoubleTapInterval = maxDoubleTapInterval
    }

    public mutating func reset() {
        state = .idle
    }

    /// Call whenever any keyboard keyDown occurs (invalidates chords like `⌘C` / `⌘V` and intervening typing).
    public mutating func handleInterveningKeyDown() {
        switch state {
        case .firstPress, .secondPress, .invalidatedWhileCommandHeld:
            state = .invalidatedWhileCommandHeld
        case .idle, .awaitingSecondPress:
            state = .idle
        }
    }

    /// Call whenever any mouseDown occurs (invalidates `⌘`-click sequences).
    public mutating func handleInterveningMouseDown() {
        handleInterveningKeyDown()
    }

    /// Processes a `.flagsChanged` event at monotonic `timestamp` (seconds).
    ///
    /// Optional `lastSystemKeyDownAt` / `lastSystemMouseDownAt` (derived from `CGEventSource.secondsSinceLastEventType`)
    /// provide extra zero-permission protection when global `.keyDown` events are unavailable without Input Monitoring.
    /// Returns `true` strictly on the release of the second valid bare-`⌘` tap.
    public mutating func handleFlagsChanged(
        commandDown: Bool,
        otherModifiersDown: Bool,
        at timestamp: TimeInterval,
        lastSystemKeyDownAt: TimeInterval? = nil,
        lastSystemMouseDownAt: TimeInterval? = nil
    ) -> Bool {
        // Check system-wide intervening keyDown / mouseDown timestamps if supplied.
        let latestIntervening: TimeInterval? = [lastSystemKeyDownAt, lastSystemMouseDownAt]
            .compactMap { $0 }
            .max()

        // Any other modifier (`⇧`, `⌥`, `⌃`) immediately disqualifies a bare-Command tap.
        if otherModifiersDown {
            state = commandDown ? .invalidatedWhileCommandHeld : .idle
            return false
        }

        switch state {
        case .idle:
            if commandDown {
                state = .firstPress(startedAt: timestamp)
            }
            return false

        case .invalidatedWhileCommandHeld:
            if !commandDown {
                state = .idle
            }
            return false

        case let .firstPress(startedAt):
            // Ignore duplicate flagsChanged while Command remains down (e.g. tapping both L+R Command).
            guard !commandDown else { return false }
            if let latestIntervening, latestIntervening > startedAt - 0.005 {
                state = .idle
                return false
            }
            let heldDuration = timestamp - startedAt
            if heldDuration >= 0 && heldDuration <= maxTapDuration {
                state = .awaitingSecondPress(firstReleasedAt: timestamp)
            } else {
                state = .idle
            }
            return false

        case let .awaitingSecondPress(firstReleasedAt):
            guard commandDown else { return false }
            if let latestIntervening, latestIntervening > firstReleasedAt - 0.005 {
                state = .firstPress(startedAt: timestamp)
                return false
            }
            let gap = timestamp - firstReleasedAt
            if gap >= 0 && gap <= maxDoubleTapInterval {
                state = .secondPress(startedAt: timestamp)
            } else {
                state = .firstPress(startedAt: timestamp)
            }
            return false

        case let .secondPress(startedAt):
            // Ignore duplicate flagsChanged while Command remains down.
            guard !commandDown else { return false }
            state = .idle
            if let latestIntervening, latestIntervening > startedAt - 0.005 {
                return false
            }
            let heldDuration = timestamp - startedAt
            return heldDuration >= 0 && heldDuration <= maxTapDuration
        }
    }
}
