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

    /// Minimum capability tier required to execute this operation.
    public var requiredTier: ControlCapabilityTier {
        switch self {
        case .osOverview, .uiSnapshot:
            return .t0ReadOnly
        case .appControl, .windowManage, .uiActFocus, .uiActScroll:
            return .t1ReversibleLocal
        case .uiActPress, .uiActSetValue, .uiActMenuInvoke:
            return .t3InteractiveOSUI
        }
    }

    /// True for mutating GUI actuation operations that MUST acquire `ForegroundControlLease`.
    /// Read-only `Observe` calls (`os_overview`, `ui_snapshot`) run concurrently without contending on the lease.
    public var requiresForegroundLease: Bool {
        switch self {
        case .osOverview, .uiSnapshot:
            return false
        case .appControl, .windowManage, .uiActFocus, .uiActScroll, .uiActPress, .uiActSetValue, .uiActMenuInvoke:
            return true
        }
    }

    /// True for operations with external side effects that require idempotency deduplication & receipt reconciliation.
    public var isMutating: Bool {
        requiresForegroundLease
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

/// Composite ledger key isolating concurrent agent/human principals and runs.
public struct PrincipalRunKey: Hashable, Codable, Sendable, Comparable {
    public let principalID: String
    public let runID: String

    public static let defaultPrincipalID = "human:local"
    public static let defaultRunID = "default"
    public static let humanLocal = PrincipalRunKey(principalID: defaultPrincipalID, runID: defaultRunID)

    public init(principalID: String? = nil, runID: String? = nil) {
        let p = principalID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let r = runID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.principalID = p.isEmpty ? Self.defaultPrincipalID : p
        self.runID = r.isEmpty ? Self.defaultRunID : r
    }

    public static func < (lhs: PrincipalRunKey, rhs: PrincipalRunKey) -> Bool {
        if lhs.principalID != rhs.principalID { return lhs.principalID < rhs.principalID }
        return lhs.runID < rhs.runID
    }
}

/// A human-minted session grant bound to one verified `(principalID, runID)` with bundle scope, root scope,
/// capability tier ceiling, per-principal rate budget, and idle TTL.
public struct ControlGrant: Codable, Equatable, Sendable {
    public static let defaultPrincipalID = PrincipalRunKey.defaultPrincipalID
    public static let defaultRunID = PrincipalRunKey.defaultRunID
    public static let defaultMaxOpsPerMinute = 120

    public let grantID: String
    public let principalID: String
    public let runID: String
    public let bundleID: String
    public let allowedBundleIDs: Set<String>
    public let allowedRoots: [String]
    public let appName: String
    public let mode: ControlGrantMode
    public let tierCeiling: ControlCapabilityTier
    public let maxOpsPerMinute: Int
    public let mintedAt: Double
    public var lastActivityAt: Double
    public let idleTTLSeconds: Double
    public var pausedReason: String?

    public var principalRunKey: PrincipalRunKey {
        PrincipalRunKey(principalID: principalID, runID: runID)
    }

    public init(
        grantID: String = UUID().uuidString,
        principalID: String = ControlGrant.defaultPrincipalID,
        runID: String = ControlGrant.defaultRunID,
        bundleID: String,
        allowedBundleIDs: Set<String>? = nil,
        allowedRoots: [String] = [],
        appName: String,
        mode: ControlGrantMode = .safe,
        tierCeiling: ControlCapabilityTier? = nil,
        maxOpsPerMinute: Int = ControlGrant.defaultMaxOpsPerMinute,
        mintedAt: Double = Date().timeIntervalSince1970,
        idleTTLSeconds: Double = 900
    ) {
        let key = PrincipalRunKey(principalID: principalID, runID: runID)
        self.grantID = grantID
        self.principalID = key.principalID
        self.runID = key.runID
        self.bundleID = bundleID
        var bundles = Set((allowedBundleIDs ?? []).map { $0.lowercased() }.filter { !$0.isEmpty })
        bundles.insert(bundleID.lowercased())
        self.allowedBundleIDs = bundles
        self.allowedRoots = allowedRoots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.appName = appName
        self.mode = mode
        let defaultCeiling: ControlCapabilityTier = (mode == .interactive) ? .t3InteractiveOSUI : .t1ReversibleLocal
        self.tierCeiling = tierCeiling ?? defaultCeiling
        self.maxOpsPerMinute = max(1, min(maxOpsPerMinute, 6_000))
        self.mintedAt = mintedAt
        self.lastActivityAt = mintedAt
        self.idleTTLSeconds = max(60, min(idleTTLSeconds, 1200)) // 1m..20m cap
        self.pausedReason = nil
    }

    public func allowsBundle(_ targetBundleID: String) -> Bool {
        allowedBundleIDs.contains(targetBundleID.lowercased())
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
    case tierCeilingExceeded = "tier_ceiling_exceeded"
    case rateLimitExceeded = "rate_limit_exceeded"
    case foregroundBusy = "foreground_busy"
    case idempotencyConflict = "idempotency_conflict"
    case inFlight = "in_flight"
    case scopeDenied = "scope_denied"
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

/// Thread-safe multi-principal `GrantLedger` & policy state machine enforcing all Sovereign ABI invariants.
///
/// Evolves single `active: ControlGrant?` into a concurrent multi-principal ledger keyed by `(principalID, runID)`
/// while maintaining 100% backward compatibility for human-initiated local flows (`"human:local"`) and preserving
/// single-chord `⌃⌥⌘.` global revocation of ALL active principals.
public final class ControlSessionManager: @unchecked Sendable {
    private let lock = NSLock()
    private var grantsByKey: [PrincipalRunKey: ControlGrant] = [:]
    private var keyByGrantID: [String: PrincipalRunKey] = [:]
    private var rateWindowByKey: [PrincipalRunKey: [Double]] = [:]
    private var lastRevokeReason: String?
    private var sheetOpenFlag: Bool = false
    private var pinnedBrowserHostByGrantID: [String: String] = [:]
    private var singleUseApprovals: [String: (grantID: String, expiresAt: Double)] = [:]
    private var mostRecentKey: PrincipalRunKey?

    public init() {}

    /// Backward-compatible accessor returning the active local human grant (or the most recently minted active grant).
    public var currentGrant: ControlGrant? {
        lock.withLock {
            if let human = grantsByKey[.humanLocal] { return human }
            if let key = mostRecentKey, let recent = grantsByKey[key] { return recent }
            return grantsByKey.values.max(by: { $0.mintedAt < $1.mintedAt })
        }
    }

    /// All currently active principal grants in deterministic `(principalID, runID)` order.
    public var activeGrants: [ControlGrant] {
        lock.withLock {
            grantsByKey.keys.sorted().compactMap { grantsByKey[$0] }
        }
    }

    public var activeGrantCount: Int {
        lock.withLock { grantsByKey.count }
    }

    public func grant(forPrincipalID principalID: String, runID: String = ControlGrant.defaultRunID) -> ControlGrant? {
        let key = PrincipalRunKey(principalID: principalID, runID: runID)
        return lock.withLock { grantsByKey[key] }
    }

    public func grant(forGrantID grantID: String) -> ControlGrant? {
        lock.withLock {
            guard let key = keyByGrantID[grantID] else { return nil }
            return grantsByKey[key]
        }
    }

    /// Deterministic SHA-256 hash over all active grants for `ConstitutionEpoch.grantLedgerHash`.
    public func grantLedgerHash() -> String {
        let snapshot = activeGrants
        let canonical = snapshot.map { g in
            let bundles = g.allowedBundleIDs.sorted().joined(separator: ",")
            let roots = g.allowedRoots.sorted().joined(separator: ",")
            return "\(g.principalID)|\(g.runID)|\(g.grantID)|\(bundles)|\(roots)|\(g.mode.rawValue)|\(g.tierCeiling.rawValue)|\(g.maxOpsPerMinute)|\(g.pausedReason ?? "")"
        }.joined(separator: "\n")
        return ConstitutionEpoch.sha256Hex(canonical)
    }

    public var isSheetOpen: Bool {
        lock.withLock { sheetOpenFlag }
    }

    public var browserOriginHost: String? {
        lock.withLock {
            guard let grant = currentGrantLocked() else { return nil }
            let scopedKey = "\(grant.grantID)::\(grant.bundleID.lowercased())"
            return pinnedBrowserHostByGrantID[scopedKey] ?? pinnedBrowserHostByGrantID[grant.grantID]
        }
    }

    /// Hard-suspends all broker mutations globally while an anti-spoof confirmation sheet is visible.
    public func setSheetOpen(_ open: Bool) {
        lock.withLock { sheetOpenFlag = open }
    }

    /// Mints a human-authorized session grant for a `(principalID, runID)` bound to target app(s), root scopes,
    /// tier ceiling, and per-principal rate budget. Refuses denylisted apps (and shells in interactive/T3 mode).
    @discardableResult
    public func mintGrant(
        grantID: String? = nil,
        principalID: String = ControlGrant.defaultPrincipalID,
        runID: String = ControlGrant.defaultRunID,
        bundleID: String,
        allowedBundleIDs: Set<String>? = nil,
        allowedRoots: [String] = [],
        appName: String,
        mode: ControlGrantMode = .safe,
        tierCeiling: ControlCapabilityTier? = nil,
        maxOpsPerMinute: Int = ControlGrant.defaultMaxOpsPerMinute,
        idleTTLSeconds: Double = 900,
        now: Double = Date().timeIntervalSince1970
    ) throws -> ControlGrant {
        var allBundles = allowedBundleIDs ?? []
        allBundles.insert(bundleID)
        let effectiveCeiling = tierCeiling ?? ((mode == .interactive) ? .t3InteractiveOSUI : .t1ReversibleLocal)
        for bid in allBundles {
            if ControlDenylist.isHardDenied(bundleID: bid, appName: appName) {
                throw ControlErrorCode.denylistedApp
            }
            if (mode == .interactive || effectiveCeiling == .t3InteractiveOSUI), ControlDenylist.isShell(bundleID: bid) {
                throw ControlErrorCode.denylistedApp
            }
        }
        let trimmedProvided = grantID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedGrantID: String
        if let provided = trimmedProvided, !provided.isEmpty, !provided.hasPrefix("grant:") {
            resolvedGrantID = provided
        } else {
            resolvedGrantID = UUID().uuidString
        }
        let grant = ControlGrant(
            grantID: resolvedGrantID,
            principalID: principalID,
            runID: runID,
            bundleID: bundleID,
            allowedBundleIDs: allBundles,
            allowedRoots: allowedRoots,
            appName: appName,
            mode: mode,
            tierCeiling: effectiveCeiling,
            maxOpsPerMinute: maxOpsPerMinute,
            mintedAt: now,
            idleTTLSeconds: idleTTLSeconds
        )
        let key = grant.principalRunKey
        lock.withLock {
            if let existing = grantsByKey[key] {
                keyByGrantID.removeValue(forKey: existing.grantID)
                let prefix = "\(existing.grantID)::"
                pinnedBrowserHostByGrantID = pinnedBrowserHostByGrantID.filter { $0.key != existing.grantID && !$0.key.hasPrefix(prefix) }
                singleUseApprovals = singleUseApprovals.filter { $0.value.grantID != existing.grantID }
            }
            if let conflictingKey = keyByGrantID[grant.grantID], conflictingKey != key {
                grantsByKey.removeValue(forKey: conflictingKey)
            }
            grantsByKey[key] = grant
            keyByGrantID[grant.grantID] = key
            rateWindowByKey[key] = []
            mostRecentKey = key
            lastRevokeReason = nil
            sheetOpenFlag = false
        }
        return grant
    }

    /// Immediately revokes ALL active principal grants (kill-switch `⌃⌥⌘.`, screen lock, sleep, Fast User Switch, TCC loss, disconnect).
    public func revokeAll(reason: String) {
        lock.withLock {
            grantsByKey.removeAll()
            keyByGrantID.removeAll()
            rateWindowByKey.removeAll()
            pinnedBrowserHostByGrantID.removeAll()
            singleUseApprovals.removeAll()
            mostRecentKey = nil
            lastRevokeReason = reason
            sheetOpenFlag = false
        }
    }

    /// Revokes one specific principal (and optional runID; if `runID == nil`, revokes all runs of `principalID`).
    @discardableResult
    public func revokePrincipal(principalID: String, runID: String? = nil, reason: String) -> Int {
        lock.withLock {
            let matchingKeys = grantsByKey.keys.filter { key in
                key.principalID == principalID && (runID == nil || key.runID == runID)
            }
            for key in matchingKeys {
                if let removed = grantsByKey.removeValue(forKey: key) {
                    keyByGrantID.removeValue(forKey: removed.grantID)
                    let prefix = "\(removed.grantID)::"
                    pinnedBrowserHostByGrantID = pinnedBrowserHostByGrantID.filter { $0.key != removed.grantID && !$0.key.hasPrefix(prefix) }
                    singleUseApprovals = singleUseApprovals.filter { $0.value.grantID != removed.grantID }
                }
                rateWindowByKey.removeValue(forKey: key)
                if mostRecentKey == key { mostRecentKey = nil }
            }
            if !matchingKeys.isEmpty {
                lastRevokeReason = reason
            }
            return matchingKeys.count
        }
    }

    /// Pauses an active grant (or ALL active grants when `principalID == nil`, e.g., physical takeover).
    public func pauseGrant(reason: String, principalID: String? = nil, runID: String? = nil) {
        lock.withLock {
            for (key, var grant) in grantsByKey {
                if let principalID, key.principalID != principalID { continue }
                if let runID, key.runID != runID { continue }
                grant.pausedReason = reason
                grantsByKey[key] = grant
            }
        }
    }

    /// Resumes paused grant(s) after explicit human confirmation.
    public func resumeGrant(principalID: String? = nil, runID: String? = nil) {
        lock.withLock {
            for (key, var grant) in grantsByKey {
                if let principalID, key.principalID != principalID { continue }
                if let runID, key.runID != runID { continue }
                grant.pausedReason = nil
                grantsByKey[key] = grant
            }
        }
    }

    /// Pins the first observed browser host for a `(grant, browserBundleID)`; if host changes later, pauses that grant and returns `true`.
    @discardableResult
    public func observeBrowserHost(_ host: String?, grantID: String? = nil, bundleID: String? = nil) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return lock.withLock {
            let key: PrincipalRunKey?
            if let grantID, !grantID.isEmpty {
                key = keyByGrantID[grantID]
            } else {
                key = currentGrantLocked()?.principalRunKey
            }
            guard let key, var grant = grantsByKey[key] else {
                return false
            }
            let effectiveBundle = (bundleID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? grant.bundleID
            guard grant.allowsBundle(effectiveBundle),
                  ControlConfirmationPolicy.isBrowser(bundleID: effectiveBundle) else {
                return false
            }
            let pinKey = "\(grant.grantID)::\(effectiveBundle.lowercased())"
            if let pinned = pinnedBrowserHostByGrantID[pinKey] {
                if pinned != host {
                    grant.pausedReason = "browser_origin_changed"
                    grantsByKey[key] = grant
                    pinnedBrowserHostByGrantID[pinKey] = host
                    return true
                }
                return false
            } else {
                pinnedBrowserHostByGrantID[pinKey] = host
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

    /// Auto-pauses active grants whose authorized bundles do not match the newly frontmost app.
    public func handleFrontmostAppChanged(bundleID: String?) {
        lock.withLock {
            for (key, var grant) in grantsByKey {
                if let bid = bundleID, grant.allowsBundle(bid) {
                    if grant.pausedReason == "app_switched" {
                        grant.pausedReason = nil
                        grantsByKey[key] = grant
                    }
                } else if grant.pausedReason == nil {
                    grant.pausedReason = "app_switched"
                    grantsByKey[key] = grant
                }
            }
        }
    }

    /// Validates every hard security invariant (including multi-principal isolation, tier ceiling, and per-principal rate budget)
    /// before executing any OS-control operation.
    ///
    /// Security contract:
    /// - Non-`"human:local"` grants MUST present their minted capability `grantID` (never selectable by caller-supplied
    ///   `principalID`/`runID` alone, preventing cross-principal authority impersonation).
    /// - Implicit fallback without `grantID` is strictly limited to `.humanLocal` for human-initiated local flows.
    @discardableResult
    public func validate(
        grantID: String?,
        principalID: String? = nil,
        runID: String? = nil,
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
        consumeRateBudget: Bool = true,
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
            let trimmedGrantID = grantID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasGrantID = (trimmedGrantID?.isEmpty == false)
            let trimmedPrincipal = principalID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasPrincipal = (trimmedPrincipal?.isEmpty == false)
            let trimmedRunID = runID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasRunID = (trimmedRunID?.isEmpty == false)

            let resolvedKey: PrincipalRunKey
            if hasGrantID, let gid = trimmedGrantID {
                guard let mappedKey = keyByGrantID[gid] else {
                    throw ControlErrorCode.noActiveGrant
                }
                if hasPrincipal, let pid = trimmedPrincipal, mappedKey.principalID != pid {
                    throw ControlErrorCode.noActiveGrant
                }
                if hasRunID, let rid = trimmedRunID, mappedKey.runID != rid {
                    throw ControlErrorCode.noActiveGrant
                }
                resolvedKey = mappedKey
            } else if hasPrincipal, let pid = trimmedPrincipal {
                // Non-human principals MUST present their unguessable minted `grant_id` capability token.
                guard pid == ControlGrant.defaultPrincipalID else {
                    throw ControlErrorCode.noActiveGrant
                }
                let candidateKey = PrincipalRunKey(principalID: pid, runID: trimmedRunID)
                guard grantsByKey[candidateKey] != nil else {
                    throw ControlErrorCode.noActiveGrant
                }
                resolvedKey = candidateKey
            } else if !hasRunID, grantsByKey[.humanLocal] != nil {
                // Human-initiated local fallback ONLY (never selects an arbitrary agent grant!).
                resolvedKey = .humanLocal
            } else {
                throw ControlErrorCode.noActiveGrant
            }

            guard var grant = grantsByKey[resolvedKey] else {
                throw ControlErrorCode.noActiveGrant
            }
            if grant.isExpired(now: now) {
                grantsByKey.removeValue(forKey: resolvedKey)
                keyByGrantID.removeValue(forKey: grant.grantID)
                rateWindowByKey.removeValue(forKey: resolvedKey)
                let prefix = "\(grant.grantID)::"
                pinnedBrowserHostByGrantID = pinnedBrowserHostByGrantID.filter { $0.key != grant.grantID && !$0.key.hasPrefix(prefix) }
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
            if operation.requiredTier > grant.tierCeiling {
                throw ControlErrorCode.tierCeilingExceeded
            }
            if operation.requiresInteractiveMode {
                let checkBundle = targetBundleID ?? grant.bundleID
                if ControlDenylist.isShell(bundleID: checkBundle) {
                    throw ControlErrorCode.denylistedApp
                }
            }
            // Enforce authorized bundle_id scope for all non-overview operations
            if operation != .osOverview {
                if let targetBundleID, !grant.allowsBundle(targetBundleID) {
                    throw ControlErrorCode.wrongTargetApp
                }
                if operation != .appControl,
                   let frontmostBundleID,
                   !grant.allowsBundle(frontmostBundleID) {
                    throw ControlErrorCode.wrongTargetApp
                }
            }
            // Per-principal sliding-window 60-second rate budget enforcement
            let windowStart = now - 60.0
            var timestamps = (rateWindowByKey[resolvedKey] ?? []).filter { $0 > windowStart }
            if timestamps.count >= grant.maxOpsPerMinute {
                rateWindowByKey[resolvedKey] = timestamps
                throw ControlErrorCode.rateLimitExceeded
            }
            if consumeRateBudget {
                timestamps.append(now)
                rateWindowByKey[resolvedKey] = timestamps
                grant.lastActivityAt = now
                grantsByKey[resolvedKey] = grant
            }
            return grant
        }
    }

    private func currentGrantLocked() -> ControlGrant? {
        if let human = grantsByKey[.humanLocal] { return human }
        if let key = mostRecentKey, let recent = grantsByKey[key] { return recent }
        return grantsByKey.values.max(by: { $0.mintedAt < $1.mintedAt })
    }
}

/// Alias highlighting the multi-principal ledger semantics of `ControlSessionManager`.
public typealias GrantLedger = ControlSessionManager

/// Exclusive foreground GUI actuation mutex serializing `ui_act`, `window_manage`, and `app_control`
/// across concurrent principals while permitting concurrent read-only `Observe` calls (`os_overview`, `ui_snapshot`).
public final class ForegroundControlLease: @unchecked Sendable {
    public struct LeaseToken: Equatable, Sendable {
        public let id: UUID
        public let principalID: String
        public let runID: String
        public let operation: ControlOperation
        public let acquiredAt: Double
    }

    private let condition = NSCondition()
    private var activeLease: LeaseToken?
    private var holderRevoked = false
    private var revokedEpoch: UInt64 = 0

    public init() {}

    public var currentHolder: LeaseToken? {
        condition.lock()
        defer { condition.unlock() }
        return holderRevoked ? nil : activeLease
    }

    /// Acquires the exclusive foreground lease, blocking up to `timeoutSeconds` if another principal holds it.
    /// Throws `ControlErrorCode.foregroundBusy` if the timeout expires before the lease becomes free.
    public func acquire(
        principalID: String,
        runID: String,
        operation: ControlOperation,
        timeoutSeconds: Double = 2.0
    ) throws -> LeaseToken {
        condition.lock()
        defer { condition.unlock() }

        let deadline = Date().addingTimeInterval(max(0.01, timeoutSeconds))
        let startEpoch = revokedEpoch
        while activeLease != nil {
            if revokedEpoch != startEpoch {
                throw ControlErrorCode.noActiveGrant
            }
            if !condition.wait(until: deadline) {
                if activeLease != nil {
                    throw ControlErrorCode.foregroundBusy
                }
                break
            }
        }
        if revokedEpoch != startEpoch {
            throw ControlErrorCode.noActiveGrant
        }
        let token = LeaseToken(
            id: UUID(),
            principalID: principalID,
            runID: runID,
            operation: operation,
            acquiredAt: Date().timeIntervalSince1970
        )
        activeLease = token
        holderRevoked = false
        return token
    }

    /// Releases a previously acquired lease token and wakes the next waiting principal.
    public func release(_ token: LeaseToken) {
        condition.lock()
        defer { condition.unlock() }
        if activeLease?.id == token.id {
            activeLease = nil
            holderRevoked = false
            condition.broadcast()
        }
    }

    /// Executes `body` while holding the exclusive foreground GUI lease.
    public func withExclusiveLease<T>(
        principalID: String,
        runID: String,
        operation: ControlOperation,
        timeoutSeconds: Double = 2.0,
        _ body: () throws -> T
    ) throws -> T {
        let token = try acquire(
            principalID: principalID,
            runID: runID,
            operation: operation,
            timeoutSeconds: timeoutSeconds
        )
        defer { release(token) }
        return try body()
    }

    /// Immediately invalidates the active lease epoch and aborts waiting principals (invoked on global kill-switch `⌃⌥⌘.`).
    /// Keeps mutual-exclusion occupancy intact until the currently executing holder exits `release(_:)` so no new
    /// principal can ever overlap an in-flight GUI actuation.
    public func revokeAll() {
        condition.lock()
        defer { condition.unlock() }
        holderRevoked = true
        revokedEpoch &+= 1
        condition.broadcast()
    }
}

/// Thread-safe bounded receipt ledger deduplicating retried mutations by
/// `(principalID, runID, grantID, peerPID, idempotencyKey)` plus canonical `requestFingerprint` verification,
/// powering post-timeout receipt reconciliation so timed-out XPC mutations NEVER double-execute and NEVER alias
/// across different runs, grants, peer processes, or actions.
public final class IdempotencyLedger: @unchecked Sendable {
    public enum BeginOutcome: Equatable, Sendable {
        case proceed
        case alreadyCompleted(replyJSON: String, committedAt: Double)
        case inFlight(startedAt: Double)
        case conflict
    }

    private enum EntryState {
        case inFlight(startedAt: Double, fingerprint: String)
        case completed(replyJSON: String, committedAt: Double, fingerprint: String)

        var fingerprint: String {
            switch self {
            case let .inFlight(_, fp), let .completed(_, _, fp): return fp
            }
        }
    }

    private struct LedgerKey: Hashable {
        let principalID: String
        let runID: String
        let grantID: String
        let peerPID: Int32
        let idempotencyKey: String
    }

    private let lock = NSLock()
    private let ttlSeconds: Double
    private let maxEntries: Int
    private var entries: [LedgerKey: EntryState] = [:]
    private var insertionOrder: [LedgerKey] = []

    public init(ttlSeconds: Double = 900, maxEntries: Int = 2_048) {
        self.ttlSeconds = max(30, ttlSeconds)
        self.maxEntries = max(64, maxEntries)
    }

    public func begin(
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        grantID: String = "",
        peerPID: Int32 = 0,
        idempotencyKey: String,
        requestFingerprint: String = "",
        now: Double = Date().timeIntervalSince1970
    ) -> BeginOutcome {
        let key = LedgerKey(
            principalID: principalID,
            runID: runID.isEmpty ? ControlGrant.defaultRunID : runID,
            grantID: grantID,
            peerPID: peerPID,
            idempotencyKey: idempotencyKey
        )
        return lock.withLock {
            pruneLocked(now: now)
            if let existing = entries[key] {
                if !existing.fingerprint.isEmpty && !requestFingerprint.isEmpty && existing.fingerprint != requestFingerprint {
                    return .conflict
                }
                switch existing {
                case let .completed(replyJSON, committedAt, _):
                    return .alreadyCompleted(replyJSON: replyJSON, committedAt: committedAt)
                case let .inFlight(startedAt, _):
                    return .inFlight(startedAt: startedAt)
                }
            }
            entries[key] = .inFlight(startedAt: now, fingerprint: requestFingerprint)
            insertionOrder.append(key)
            trimCapacityLocked()
            return .proceed
        }
    }

    public func commit(
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        grantID: String = "",
        peerPID: Int32 = 0,
        idempotencyKey: String,
        requestFingerprint: String = "",
        replyJSON: String,
        now: Double = Date().timeIntervalSince1970
    ) {
        let key = LedgerKey(
            principalID: principalID,
            runID: runID.isEmpty ? ControlGrant.defaultRunID : runID,
            grantID: grantID,
            peerPID: peerPID,
            idempotencyKey: idempotencyKey
        )
        lock.withLock {
            let fp = requestFingerprint.isEmpty ? (entries[key]?.fingerprint ?? "") : requestFingerprint
            entries[key] = .completed(replyJSON: replyJSON, committedAt: now, fingerprint: fp)
            if !insertionOrder.contains(key) {
                insertionOrder.append(key)
                trimCapacityLocked()
            }
        }
    }

    /// Removes an `.inFlight` entry ONLY when a call failed before producing side effects (never overwrites `.completed`).
    public func abandonIfInFlight(
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        grantID: String = "",
        peerPID: Int32 = 0,
        idempotencyKey: String
    ) {
        let key = LedgerKey(
            principalID: principalID,
            runID: runID.isEmpty ? ControlGrant.defaultRunID : runID,
            grantID: grantID,
            peerPID: peerPID,
            idempotencyKey: idempotencyKey
        )
        lock.withLock {
            if case .inFlight = entries[key] {
                entries.removeValue(forKey: key)
            }
        }
    }

    public func reconcile(
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        grantID: String = "",
        peerPID: Int32 = 0,
        idempotencyKey: String,
        requestFingerprint: String = "",
        now: Double = Date().timeIntervalSince1970
    ) -> ControlReceiptReconciliation {
        let key = LedgerKey(
            principalID: principalID,
            runID: runID.isEmpty ? ControlGrant.defaultRunID : runID,
            grantID: grantID,
            peerPID: peerPID,
            idempotencyKey: idempotencyKey
        )
        return lock.withLock {
            pruneLocked(now: now)
            guard let existing = entries[key] else {
                return ControlReceiptReconciliation(
                    ok: true,
                    status: "not_found",
                    principal_id: principalID,
                    idempotency_key: idempotencyKey
                )
            }
            if !existing.fingerprint.isEmpty && existing.fingerprint != requestFingerprint {
                return ControlReceiptReconciliation(
                    ok: false,
                    status: "conflict",
                    principal_id: principalID,
                    idempotency_key: idempotencyKey
                )
            }
            switch existing {
            case let .completed(replyJSON, committedAt, _):
                return ControlReceiptReconciliation(
                    ok: true,
                    status: "completed",
                    principal_id: principalID,
                    idempotency_key: idempotencyKey,
                    reply_json: replyJSON,
                    committed_at: committedAt
                )
            case .inFlight:
                return ControlReceiptReconciliation(
                    ok: true,
                    status: "in_flight",
                    principal_id: principalID,
                    idempotency_key: idempotencyKey
                )
            }
        }
    }

    public func clear() {
        lock.withLock {
            entries.removeAll()
            insertionOrder.removeAll()
        }
    }

    private func pruneLocked(now: Double) {
        let cutoff = now - ttlSeconds
        var expired: [LedgerKey] = []
        for (k, state) in entries {
            // Never TTL-prune `.inFlight` entries while an operation is still executing.
            if case let .completed(_, committedAt, _) = state, committedAt < cutoff {
                expired.append(k)
            }
        }
        for k in expired { entries.removeValue(forKey: k) }
        if !expired.isEmpty {
            let expiredSet = Set(expired)
            insertionOrder.removeAll { expiredSet.contains($0) }
        }
    }

    private func trimCapacityLocked() {
        // NEVER evict `.inFlight` entries while their operations are still running; only evict oldest `.completed` entries.
        var idx = 0
        while entries.count > maxEntries && idx < insertionOrder.count {
            let candidate = insertionOrder[idx]
            if case .inFlight = entries[candidate] {
                idx += 1
                continue
            }
            insertionOrder.remove(at: idx)
            entries.removeValue(forKey: candidate)
        }
    }
}
