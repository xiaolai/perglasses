import Foundation

/// Grant mode for human-minted OS-Control sessions.
public enum ControlGrantMode: String, Codable, Equatable, Sendable {
    /// Phase 2 default: os_overview, app_control, window_manage, ui_snapshot, ui_act(focus | scroll_to_visible).
    case safe
    /// Phase 3 opt-in: unlocks press | set_value | menu_invoke with anti-spoof confirmation sheet.
    case interactive
}

/// Supported OS-Control verbs exposed through the 7-tool MCP contract.
public enum ControlOperation: String, Codable, Equatable, Sendable {
    case osOverview = "os_overview"
    case appControl = "app_control"
    case windowManage = "window_manage"
    case uiSnapshot = "ui_snapshot"
    case uiActFocus = "ui_act.focus"
    case uiActScroll = "ui_act.scroll_to_visible"
    case uiActPress = "ui_act.press"
    case uiActSetValue = "ui_act.set_value"
    case uiActMenuInvoke = "ui_act.menu_invoke"

    public var requiresInteractiveMode: Bool {
        switch self {
        case .uiActPress, .uiActSetValue, .uiActMenuInvoke: return true
        default: return false
        }
    }
}

/// Hard-denied applications that MUST NEVER be targeted or inspected (masked to "[REDACTED]" in os_overview).
public nonisolated enum ControlDenylist {
    public static let hardDeniedBundlePrefixes: [String] = [
        "com.lixiaolai.claviger",
        "com.perglasses.app",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.SecurityAgent",
        "com.apple.LocalAuthentication",
        "com.apple.CoreAuthUI",
        "com.agilebits.onepassword",
        "com.1password.",
        "com.bitwarden.",
        "org.keepassxc.",
    ]

    public static let hardDeniedAppNames: Set<String> = [
        "claviger",
        "perglasses",
        "keychain access",
        "passwords",
        "securityagent",
        "1password",
        "bitwarden",
        "keepassxc",
    ]

    /// Shells are hard-denied for interactive mutations (never allow agent typing into shells).
    public static let shellBundlePrefixes: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
    ]

    public static func isHardDenied(bundleID: String?, appName: String?) -> Bool {
        if let bid = bundleID?.lowercased() {
            for prefix in hardDeniedBundlePrefixes where bid.hasPrefix(prefix.lowercased()) {
                return true
            }
        }
        if let name = appName?.lowercased(), hardDeniedAppNames.contains(name) {
            return true
        }
        return false
    }

    public static func isShell(bundleID: String?) -> Bool {
        guard let bid = bundleID?.lowercased() else { return false }
        return shellBundlePrefixes.contains { bid.hasPrefix($0.lowercased()) }
    }
}

/// A human-minted per-app session grant bound to one target `bundleID` with idle TTL.
public struct ControlGrant: Codable, Equatable, Sendable {
    public let grantID: String
    public let bundleID: String
    public let appName: String
    public let mode: ControlGrantMode
    public let mintedAt: Double
    public var lastActivityAt: Double
    public let idleTTLSeconds: Double
    public var pausedReason: String?

    public init(
        grantID: String = UUID().uuidString,
        bundleID: String,
        appName: String,
        mode: ControlGrantMode = .safe,
        mintedAt: Double = Date().timeIntervalSince1970,
        idleTTLSeconds: Double = 900
    ) {
        self.grantID = grantID
        self.bundleID = bundleID
        self.appName = appName
        self.mode = mode
        self.mintedAt = mintedAt
        self.lastActivityAt = mintedAt
        self.idleTTLSeconds = max(60, min(idleTTLSeconds, 1200)) // 1m..20m cap
        self.pausedReason = nil
    }

    public func expiresInSeconds(now: Double = Date().timeIntervalSince1970) -> Double {
        max(0, (lastActivityAt + idleTTLSeconds) - now)
    }

    public func isExpired(now: Double = Date().timeIntervalSince1970) -> Bool {
        expiresInSeconds(now: now) <= 0
    }
}

/// Explicit failure codes returned by `ControlPolicy` and `perglasses-control`.
public enum ControlErrorCode: String, Error, Codable, Equatable, Sendable {
    case noActiveGrant = "no_active_grant"
    case grantExpired = "grant_expired"
    case grantPaused = "grant_paused"
    case wrongTargetApp = "wrong_target_app"
    case denylistedApp = "denylisted_app"
    case selfTargetForbidden = "self_target_forbidden"
    case modeInsufficient = "mode_insufficient"
    case screenLocked = "locked"
    case secureInputActive = "secure_input"
    case tccLost = "tcc_lost"
    case confirmationSheetOpen = "sheet_open"
    case confirmationRequired = "confirmation_required"
    case secureFieldForbidden = "secure_field_forbidden"
    case menuNotFound = "menu_not_found"
    case physicalTakeoverPaused = "physical_takeover_paused"
    case browserOriginChanged = "browser_origin_changed"
    case staleSnapshot = "stale"
    case offScreenWindow = "off_screen"
    case timeout = "timeout"
    case outcomeUnknown = "outcome_unknown"
    case unauthorizedCaller = "unauthorized_caller"
}

/// Reasons why an interactive action requires a human single-use anti-spoof confirmation sheet.
public enum ControlConfirmationReason: String, Codable, Equatable, Sendable {
    case irreversibleVerb = "irreversible_verb"
    case browserOriginChange = "browser_origin_change"
    case systemSettingsUnlock = "system_settings_unlock"

    public var displayTitle: String {
        switch self {
        case .irreversibleVerb: return "Irreversible Action"
        case .browserOriginChange: return "Browser Origin Changed"
        case .systemSettingsUnlock: return "System Settings Unlock"
        }
    }
}

/// Classifier for irreversible UI verbs, System Settings unlocks, and browser origin changes.
public nonisolated enum ControlConfirmationPolicy {
    public static let irreversibleVerbs: [String] = [
        "send", "publish", "pay", "purchase", "buy", "checkout", "confirm",
        "delete", "remove", "trash", "erase", "destroy", "reset", "format", "wipe", "submit",
    ]

    public static let systemSettingsBundleIDs: Set<String> = [
        "com.apple.systempreferences",
        "com.apple.settings",
    ]

    public static let browserBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.google.chrome",
        "company.thebrowser.browser",
        "org.mozilla.firefox",
        "com.brave.browser",
        "com.microsoft.edgemac",
    ]

    public static let unlockVerbs: [String] = [
        "unlock", "authenticate", "allow", "modify", "authorize",
    ]

    public static func isBrowser(bundleID: String?) -> Bool {
        guard let bid = bundleID?.lowercased() else { return false }
        return browserBundleIDs.contains(bid)
    }

    public static func requiresConfirmation(
        bundleID: String?,
        title: String?,
        label: String?,
        menuPath: [String]? = nil
    ) -> ControlConfirmationReason? {
        let combined = ([title, label].compactMap { $0 } + (menuPath ?? []))
            .joined(separator: " ")
            .lowercased()

        if let bid = bundleID?.lowercased(), systemSettingsBundleIDs.contains(bid) {
            if unlockVerbs.contains(where: { combined.contains($0) }) {
                return .systemSettingsUnlock
            }
        }
        for verb in irreversibleVerbs {
            if containsVerb(combined, verb: verb) {
                return .irreversibleVerb
            }
        }
        return nil
    }

    private static func containsVerb(_ haystack: String, verb: String) -> Bool {
        let tokens = haystack.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return tokens.contains(verb)
    }

    public static func extractHost(from urlString: String?) -> String? {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let url = URL(string: raw), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        if let url = URL(string: "https://" + raw), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        return nil
    }
}

/// Fuzzy menu-item matcher handling `…` / `...` ellipsis variants and AX identifiers.
public nonisolated enum ControlMenuMatcher {
    public static func normalize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    public static func matches(candidateTitle: String?, candidateIdentifier: String?, query: String) -> Bool {
        let q = normalize(query)
        guard !q.isEmpty else { return false }
        if let id = candidateIdentifier, normalize(id) == q {
            return true
        }
        guard let title = candidateTitle else { return false }
        let norm = normalize(title)
        if norm == q { return true }
        if norm.hasPrefix(q) || q.hasPrefix(norm) { return true }
        return false
    }
}

/// Thread-safe policy & grant state machine enforcing all 3-model consensus security invariants.
public final class ControlSessionManager: @unchecked Sendable {
    private let lock = NSLock()
    private var active: ControlGrant?
    private var lastRevokeReason: String?
    private var sheetOpenFlag: Bool = false
    private var pinnedBrowserHost: String?
    private var singleUseApprovals: [String: (grantID: String, expiresAt: Double)] = [:]

    public init() {}

    public var currentGrant: ControlGrant? {
        lock.withLock { active }
    }

    public var isSheetOpen: Bool {
        lock.withLock { sheetOpenFlag }
    }

    public var browserOriginHost: String? {
        lock.withLock { pinnedBrowserHost }
    }

    /// Hard-suspends all broker mutations globally while an anti-spoof confirmation sheet is visible.
    public func setSheetOpen(_ open: Bool) {
        lock.withLock { sheetOpenFlag = open }
    }

    /// Mints a human-authorized session grant for one target app. Refuses denylisted apps (and shells in interactive mode).
    @discardableResult
    public func mintGrant(
        grantID: String? = nil,
        bundleID: String,
        appName: String,
        mode: ControlGrantMode = .safe,
        idleTTLSeconds: Double = 900,
        now: Double = Date().timeIntervalSince1970
    ) throws -> ControlGrant {
        if ControlDenylist.isHardDenied(bundleID: bundleID, appName: appName) {
            throw ControlErrorCode.denylistedApp
        }
        if mode == .interactive, ControlDenylist.isShell(bundleID: bundleID) {
            throw ControlErrorCode.denylistedApp
        }
        let resolvedGrantID = (grantID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let grant = ControlGrant(
            grantID: resolvedGrantID,
            bundleID: bundleID,
            appName: appName,
            mode: mode,
            mintedAt: now,
            idleTTLSeconds: idleTTLSeconds
        )
        lock.withLock {
            active = grant
            lastRevokeReason = nil
            sheetOpenFlag = false
            pinnedBrowserHost = nil
            singleUseApprovals.removeAll()
        }
        return grant
    }

    /// Immediately revokes any active grant (kill-switch `⌃⌥⌘.`, screen lock, sleep, Fast User Switch, TCC loss, disconnect).
    public func revokeAll(reason: String) {
        lock.withLock {
            active = nil
            lastRevokeReason = reason
            sheetOpenFlag = false
            pinnedBrowserHost = nil
            singleUseApprovals.removeAll()
        }
    }

    /// Pauses an active grant (e.g., `"physical_takeover"`, `"browser_origin_changed"`, `"app_switched"`).
    public func pauseGrant(reason: String) {
        lock.withLock {
            guard var grant = active else { return }
            grant.pausedReason = reason
            active = grant
        }
    }

    /// Resumes a paused grant after explicit human confirmation.
    public func resumeGrant() {
        lock.withLock {
            guard var grant = active else { return }
            grant.pausedReason = nil
            active = grant
        }
    }

    /// Pins the first observed browser host; if host changes later, pauses grant and returns `true`.
    @discardableResult
    public func observeBrowserHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return lock.withLock {
            guard var grant = active, ControlConfirmationPolicy.isBrowser(bundleID: grant.bundleID) else {
                return false
            }
            if let pinned = pinnedBrowserHost {
                if pinned != host {
                    grant.pausedReason = "browser_origin_changed"
                    active = grant
                    pinnedBrowserHost = host
                    return true
                }
                return false
            } else {
                pinnedBrowserHost = host
                return false
            }
        }
    }

    /// Issues a 30-second single-use approval token after the human clicks "Approve Once" on the confirmation sheet.
    public func issueSingleUseApproval(
        grantID: String,
        fingerprint: String,
        ttlSeconds: Double = 30,
        now: Double = Date().timeIntervalSince1970
    ) -> String {
        let token = UUID().uuidString
        let key = "\(token)::\(fingerprint)"
        lock.withLock {
            singleUseApprovals[key] = (grantID: grantID, expiresAt: now + max(5, min(ttlSeconds, 60)))
        }
        return token
    }

    /// Consumes a single-use approval token (returns `true` at most once and only for the matching grant & fingerprint).
    public func consumeSingleUseApproval(
        token: String?,
        grantID: String,
        fingerprint: String,
        now: Double = Date().timeIntervalSince1970
    ) -> Bool {
        guard let token, !token.isEmpty else { return false }
        let key = "\(token)::\(fingerprint)"
        return lock.withLock {
            guard let entry = singleUseApprovals.removeValue(forKey: key) else { return false }
            return entry.grantID == grantID && entry.expiresAt >= now
        }
    }

    /// Auto-pauses an active grant when the user switches away from the granted app.
    public func handleFrontmostAppChanged(bundleID: String?) {
        lock.withLock {
            guard var grant = active else { return }
            if let bid = bundleID, bid.caseInsensitiveCompare(grant.bundleID) == .orderedSame {
                if grant.pausedReason == "app_switched" {
                    grant.pausedReason = nil
                    active = grant
                }
            } else if grant.pausedReason == nil {
                grant.pausedReason = "app_switched"
                active = grant
            }
        }
    }

    /// Validates every hard security invariant before executing any OS-control operation.
    @discardableResult
    public func validate(
        grantID: String?,
        operation: ControlOperation,
        targetBundleID: String?,
        targetAppName: String? = nil,
        targetPID: Int32? = nil,
        perglassesPID: Int32,
        frontmostBundleID: String?,
        isLocked: Bool,
        isSecureInput: Bool,
        tccTrusted: Bool,
        sheetOpen: Bool,
        now: Double = Date().timeIntervalSince1970
    ) throws -> ControlGrant {
        let effectiveSheetOpen = sheetOpen || isSheetOpen
        // 1. Fail-closed global environment checks
        if isLocked {
            revokeAll(reason: "screen_locked")
            throw ControlErrorCode.screenLocked
        }
        if isSecureInput {
            throw ControlErrorCode.secureInputActive
        }
        if !tccTrusted {
            revokeAll(reason: "tcc_lost")
            throw ControlErrorCode.tccLost
        }
        if effectiveSheetOpen {
            throw ControlErrorCode.confirmationSheetOpen
        }

        // 2. Zero self-approval: never allow targeting Perglasses.app's own PID
        if let targetPID, targetPID == perglassesPID {
            throw ControlErrorCode.selfTargetForbidden
        }

        // 3. Hard denylist check on target app
        if ControlDenylist.isHardDenied(bundleID: targetBundleID, appName: targetAppName) {
            throw ControlErrorCode.denylistedApp
        }

        return try lock.withLock {
            guard var grant = active else {
                throw ControlErrorCode.noActiveGrant
            }
            if let grantID, !grantID.isEmpty, grantID != grant.grantID {
                throw ControlErrorCode.noActiveGrant
            }
            if grant.isExpired(now: now) {
                active = nil
                throw ControlErrorCode.grantExpired
            }
            if let paused = grant.pausedReason, operation != .osOverview {
                // Only `app_switched` may be auto-resumed by `app_control`; physical takeover & origin change require human resume!
                if !(operation == .appControl && paused == "app_switched") {
                    if paused == "physical_takeover" {
                        throw ControlErrorCode.physicalTakeoverPaused
                    }
                    if paused == "browser_origin_changed" {
                        throw ControlErrorCode.browserOriginChanged
                    }
                    throw ControlErrorCode.grantPaused
                }
            }
            if operation.requiresInteractiveMode && grant.mode != .interactive {
                throw ControlErrorCode.modeInsufficient
            }
            if operation.requiresInteractiveMode && ControlDenylist.isShell(bundleID: grant.bundleID) {
                throw ControlErrorCode.denylistedApp
            }
            // Enforce single granted bundle_id for all non-overview operations
            if operation != .osOverview {
                if let targetBundleID, targetBundleID.caseInsensitiveCompare(grant.bundleID) != .orderedSame {
                    throw ControlErrorCode.wrongTargetApp
                }
                if operation != .appControl,
                   let frontmostBundleID,
                   frontmostBundleID.caseInsensitiveCompare(grant.bundleID) != .orderedSame {
                    throw ControlErrorCode.wrongTargetApp
                }
            }
            grant.lastActivityAt = now
            active = grant
            return grant
        }
    }
}
