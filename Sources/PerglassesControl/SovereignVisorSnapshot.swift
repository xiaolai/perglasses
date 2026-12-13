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
        self.grantID = grantID
        self.principalID = principalID
        self.runID = runID
        self.bundleID = bundleID
        self.appName = appName
        self.mode = mode
        self.tierCeiling = tierCeiling
        self.expiresInSeconds = expiresInSeconds
        self.pausedReason = pausedReason
    }

    public init(grant: ControlGrant, now: Double = Date().timeIntervalSince1970) {
        self.init(
            grantID: grant.grantID,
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
        self.activeLeases = activeLeases
        self.recentReceipts = recentReceipts
        self.pendingProposals = pendingProposals
    }
}
