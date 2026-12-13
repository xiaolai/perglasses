import Foundation

/// Read-only summary of one active `GrantLedger` lease displayed in the Sovereign Visor.
public struct VisorGrantLease: Codable, Equatable, Sendable, Identifiable {
    public var id: String { grantID }
    public let grantID: String
    public let principalID: String
    public let runID: String
    public let bundleID: String
    public let appName: String
    public let mode: String
    public let tierCeiling: Int
    public let expiresInSeconds: Int
    public let pausedReason: String?

    enum CodingKeys: String, CodingKey {
        case grantID = "grant_id"
        case principalID = "principal_id"
        case runID = "run_id"
        case bundleID = "bundle_id"
        case appName = "app_name"
        case mode
        case tierCeiling = "tier_ceiling"
        case expiresInSeconds = "expires_in_s"
        case pausedReason = "paused_reason"
    }

    public init(
        grantID: String,
        principalID: String,
        runID: String,
        bundleID: String,
        appName: String,
        mode: String,
        tierCeiling: Int,
        expiresInSeconds: Int,
        pausedReason: String? = nil
    ) {
        self.grantID = Self.redactedGrantID(grantID)
        self.principalID = principalID
        self.runID = runID
        self.bundleID = bundleID
        self.appName = appName
        self.mode = mode
        self.tierCeiling = tierCeiling
        self.expiresInSeconds = expiresInSeconds
        self.pausedReason = pausedReason
    }

    /// Converts a secret bearer `grant_id` into a non-secret display fingerprint (`"grant:<12-hex>"`).
    /// Prevents read-only Visor snapshots and XPC status calls from disclosing usable bearer capabilities.
    /// (Minting rejects caller-supplied IDs starting with `"grant:"`, so `"grant:<12-hex>"` is unambiguously a fingerprint.)
    public static func redactedGrantID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if Self.isFingerprintFormat(trimmed) { return trimmed }
        return "grant:\(ConstitutionEpoch.sha256Hex(trimmed).prefix(12))"
    }

    private static func isFingerprintFormat(_ value: String) -> Bool {
        guard value.hasPrefix("grant:") else { return false }
        let hex = value.dropFirst(6)
        return hex.count == 12 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    public init(grant: ControlGrant, now: Double = Date().timeIntervalSince1970) {
        self.init(
            grantID: Self.redactedGrantID(grant.grantID),
            principalID: grant.principalID,
            runID: grant.runID,
            bundleID: grant.bundleID,
            appName: grant.appName,
            mode: grant.mode.rawValue,
            tierCeiling: grant.tierCeiling.rawValue,
            expiresInSeconds: Int(grant.expiresInSeconds(now: now)),
            pausedReason: grant.pausedReason
        )
    }
}

/// Strictly read-only Sovereign Visor snapshot emitted by `perglasses visor --json` and MCP `sovereign/visor`.
///
/// Designed as a glass window for Gravitas/Legiod/Mochie sidecars: displays live `ConstitutionEpoch`,
/// active `GrantLedger` leases, recent `0600` Flight Recorder receipts, and staged proposals — while
/// keeping ALL Approve / Mint / Revoke authority strictly inside native `Perglasses.app` and `⌃⌥⌘.`.
public struct SovereignVisorSnapshot: Codable, Equatable, Sendable {
    public let readOnly: Bool
    public let approvalAuthority: String
    public let epoch: ConstitutionEpoch
    public let brokerReachable: Bool
    public let tccTrusted: Bool
    public let secureInput: Bool
    public let locked: Bool
    public let activeLeases: [VisorGrantLease]
    public let recentReceipts: [ControlAuditEntry]
    public let pendingProposals: [StagedProposal]

    enum CodingKeys: String, CodingKey {
        case readOnly = "read_only"
        case approvalAuthority = "approval_authority"
        case epoch
        case brokerReachable = "broker_reachable"
        case tccTrusted = "tcc_trusted"
        case secureInput = "secure_input"
        case locked
        case activeLeases = "active_leases"
        case recentReceipts = "recent_receipts"
        case pendingProposals = "pending_proposals"
    }

    public init(
        epoch: ConstitutionEpoch,
        brokerReachable: Bool,
        tccTrusted: Bool,
        secureInput: Bool,
        locked: Bool,
        activeLeases: [VisorGrantLease],
        recentReceipts: [ControlAuditEntry],
        pendingProposals: [StagedProposal]
    ) {
        self.readOnly = true
        self.approvalAuthority = "native:Perglasses.app+ctrl+opt+cmd+period"
        self.epoch = epoch
        self.brokerReachable = brokerReachable
        self.tccTrusted = tccTrusted
        self.secureInput = secureInput
        self.locked = locked
        // Guarantee read-only Visor snapshots NEVER expose raw bearer `grant_id` tokens.
        self.activeLeases = activeLeases.map { lease in
            VisorGrantLease(
                grantID: VisorGrantLease.redactedGrantID(lease.grantID),
                principalID: lease.principalID,
                runID: lease.runID,
                bundleID: lease.bundleID,
                appName: lease.appName,
                mode: lease.mode,
                tierCeiling: lease.tierCeiling,
                expiresInSeconds: lease.expiresInSeconds,
                pausedReason: lease.pausedReason
            )
        }
        self.recentReceipts = recentReceipts.map { $0.redactedForVisor() }
        self.pendingProposals = pendingProposals
    }
}
