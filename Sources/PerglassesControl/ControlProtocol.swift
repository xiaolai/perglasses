import Foundation

/// Bidirectional code-signing & XPC constants for `perglasses-control`.
public nonisolated enum ControlXPCConstants {
    public static let machServiceName = "com.perglasses.app.control"
    public static let teamID = "G5AR6VCNMA"
    /// Kernel-enforced `NSXPCConnection.setCodeSigningRequirement` pinning Team ID `G5AR6VCNMA`.
    public static let codeSigningRequirement =
        "anchor apple generic and certificate leaf[subject.OU] = \"G5AR6VCNMA\""
}

#if os(macOS)
/// Objective-C XPC protocol shared between `Perglasses.app`, `Helpers/perglasses mcp`, and `perglasses-control`.
@objc(PerglassesControlXPCProtocol)
public protocol PerglassesControlXPCProtocol {
    func executeControlJSON(_ requestJSON: String, reply: @escaping (String) -> Void)
    func mintGrantJSON(_ requestJSON: String, reply: @escaping (String) -> Void)
    func revokeGrants(_ reason: String, reply: @escaping (String) -> Void)
    func statusJSON(_ reply: @escaping (String) -> Void)
    func setSheetOpen(_ open: Bool, reply: @escaping (String) -> Void)
    func pauseGrant(_ reason: String, reply: @escaping (String) -> Void)
    func resumeGrant(_ reply: @escaping (String) -> Void)
    func approveActionOnce(_ grantID: String, fingerprint: String, reply: @escaping (String) -> Void)
    func reconcileReceiptJSON(_ idempotencyKey: String, principalID: String, runID: String, grantID: String, requestFingerprint: String, reply: @escaping (String) -> Void)
}
#endif

// MARK: - Typed Wire Payloads

public struct ControlRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public struct WindowSummary: Codable, Equatable, Sendable {
    public let window_id: Int
    public let bundle_id: String
    public let app_name: String
    public let title: String
    public let display_id: UInt32
    public let space_id: Int
    public let is_on_screen: Bool
    public let is_fullscreen: Bool
    public let bounds: ControlRect

    public init(
        window_id: Int,
        bundle_id: String,
        app_name: String,
        title: String,
        display_id: UInt32,
        space_id: Int = 0,
        is_on_screen: Bool,
        is_fullscreen: Bool,
        bounds: ControlRect
    ) {
        self.window_id = window_id
        self.bundle_id = bundle_id
        self.app_name = app_name
        self.title = title
        self.display_id = display_id
        self.space_id = space_id
        self.is_on_screen = is_on_screen
        self.is_fullscreen = is_fullscreen
        self.bounds = bounds
    }
}

public struct OSOverviewResponse: Codable, Equatable, Sendable {
    public let locked: Bool
    public let secure_input: Bool
    public let tcc_trusted: Bool
    public let frontmost_bundle_id: String?
    public let granted_bundle_id: String?
    public let grant_id: String?
    public let grant_mode: String?
    public let grant_expires_in_s: Int
    public let windows: [WindowSummary]

    public init(
        locked: Bool,
        secure_input: Bool,
        tcc_trusted: Bool,
        frontmost_bundle_id: String?,
        granted_bundle_id: String?,
        grant_id: String?,
        grant_mode: String?,
        grant_expires_in_s: Int,
        windows: [WindowSummary]
    ) {
        self.locked = locked
        self.secure_input = secure_input
        self.tcc_trusted = tcc_trusted
        self.frontmost_bundle_id = frontmost_bundle_id
        self.granted_bundle_id = granted_bundle_id
        self.grant_id = grant_id
        self.grant_mode = grant_mode
        self.grant_expires_in_s = grant_expires_in_s
        self.windows = windows
    }
}

public struct UINode: Codable, Equatable, Sendable {
    public let node_id: String
    public let role: String
    public let title: String?
    public let label: String?
    public let value: String?
    public let enabled: Bool
    public let focused: Bool
    public let frame: ControlRect?
    public let depth: Int

    public init(
        node_id: String,
        role: String,
        title: String?,
        label: String?,
        value: String?,
        enabled: Bool,
        focused: Bool,
        frame: ControlRect?,
        depth: Int
    ) {
        self.node_id = node_id
        self.role = role
        self.title = title
        self.label = label
        self.value = value
        self.enabled = enabled
        self.focused = focused
        self.frame = frame
        self.depth = depth
    }
}

public struct UISnapshotResponse: Codable, Equatable, Sendable {
    public let snapshot_id: String
    public let generation: Int
    public let bundle_id: String
    public let partial: Bool
    public let byte_size: Int
    public let nodes: [UINode]

    public init(snapshot_id: String, generation: Int, bundle_id: String, partial: Bool, byte_size: Int, nodes: [UINode]) {
        self.snapshot_id = snapshot_id
        self.generation = generation
        self.bundle_id = bundle_id
        self.partial = partial
        self.byte_size = byte_size
        self.nodes = nodes
    }
}

/// Envelope for XPC control requests (supports multi-principal routing, idempotency, and index freshness).
public struct ControlRPCRequest: Codable, Sendable {
    public let tool: String
    public let grant_id: String?
    public let principal_id: String?
    public let run_id: String?
    public let idempotency_key: String?
    public let expected_index_gen_id: UInt64?
    public let expected_index_scope: String?
    public let bundle_id: String?
    public let action: String?
    public let snapshot_id: String?
    public let generation: Int?
    public let node_id: String?
    public let value: String?
    public let menu_path: [String]?
    public let confirmation_token: String?
    public let x: Double?
    public let y: Double?
    public let width: Double?
    public let height: Double?
    public let tile: String?
    public let perglasses_pid: Int32?

    public init(
        tool: String,
        grant_id: String? = nil,
        principal_id: String? = nil,
        run_id: String? = nil,
        idempotency_key: String? = nil,
        expected_index_gen_id: UInt64? = nil,
        expected_index_scope: String? = nil,
        bundle_id: String? = nil,
        action: String? = nil,
        snapshot_id: String? = nil,
        generation: Int? = nil,
        node_id: String? = nil,
        value: String? = nil,
        menu_path: [String]? = nil,
        confirmation_token: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        tile: String? = nil,
        perglasses_pid: Int32? = nil
    ) {
        self.tool = tool
        self.grant_id = grant_id
        self.principal_id = principal_id
        self.run_id = run_id
        self.idempotency_key = idempotency_key
        self.expected_index_gen_id = expected_index_gen_id
        self.expected_index_scope = expected_index_scope
        self.bundle_id = bundle_id
        self.action = action
        self.snapshot_id = snapshot_id
        self.generation = generation
        self.node_id = node_id
        self.value = value
        self.menu_path = menu_path
        self.confirmation_token = confirmation_token
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tile = tile
        self.perglasses_pid = perglasses_pid
    }

    /// Canonical SHA-256 fingerprint of this request's wire parameters (hashes `value` without storing plaintext).
    /// Computed identically by both client (`ReconcilingControlClient`) and broker (`AXBroker`) so retries
    /// omitting `bundle_id` reconcile cleanly while altered payloads trigger `idempotency_conflict`.
    public func canonicalRequestFingerprint(resolvedBundleID: String? = nil) -> String {
        let valueDigest = value.map { ConstitutionEpoch.sha256Hex($0) } ?? ""
        let menuJoined = (menu_path ?? []).joined(separator: "\u{1F}")
        let bundleComponent = (resolvedBundleID ?? bundle_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = [
            tool,
            action ?? "",
            bundleComponent,
            snapshot_id ?? "",
            generation.map(String.init) ?? "",
            node_id ?? "",
            menuJoined,
            x.map { String(format: "%.3f", $0) } ?? "",
            y.map { String(format: "%.3f", $0) } ?? "",
            width.map { String(format: "%.3f", $0) } ?? "",
            height.map { String(format: "%.3f", $0) } ?? "",
            tile ?? "",
            valueDigest,
        ].joined(separator: "|")
        return ConstitutionEpoch.sha256Hex(canonical)
    }
}

/// Receipt reconciliation response returned by `perglasses-control` for a given `(principal_id, idempotency_key)`.
public struct ControlReceiptReconciliation: Codable, Equatable, Sendable {
    public let ok: Bool
    public let status: String          // "completed" | "in_flight" | "not_found"
    public let principal_id: String
    public let idempotency_key: String
    public let reply_json: String?
    public let committed_at: Double?

    public init(
        ok: Bool,
        status: String,
        principal_id: String,
        idempotency_key: String,
        reply_json: String? = nil,
        committed_at: Double? = nil
    ) {
        self.ok = ok
        self.status = status
        self.principal_id = principal_id
        self.idempotency_key = idempotency_key
        self.reply_json = reply_json
        self.committed_at = committed_at
    }
}

/// Request payload displayed in the anti-spoof native macOS 27 confirmation sheet.
public struct ControlConfirmationRequest: Codable, Equatable, Sendable {
    public let grantID: String
    public let appName: String
    public let bundleID: String
    public let actionSummary: String
    public let reason: ControlConfirmationReason
    public let fingerprint: String

    public init(
        grantID: String,
        appName: String,
        bundleID: String,
        actionSummary: String,
        reason: ControlConfirmationReason,
        fingerprint: String
    ) {
        self.grantID = grantID
        self.appName = appName
        self.bundleID = bundleID
        self.actionSummary = actionSummary
        self.reason = reason
        self.fingerprint = fingerprint
    }
}

public struct MintGrantRequest: Codable, Sendable {
    public let grant_id: String?
    public let principal_id: String?
    public let run_id: String?
    public let bundle_id: String
    public let app_name: String
    public let mode: String
    public let idle_ttl_s: Double
    public let allowed_bundle_ids: [String]?
    public let allowed_roots: [String]?
    public let tier_ceiling: Int?
    public let max_ops_per_minute: Int?

    public init(
        grant_id: String? = nil,
        principal_id: String? = nil,
        run_id: String? = nil,
        bundle_id: String,
        app_name: String,
        mode: String = "safe",
        idle_ttl_s: Double = 900,
        allowed_bundle_ids: [String]? = nil,
        allowed_roots: [String]? = nil,
        tier_ceiling: Int? = nil,
        max_ops_per_minute: Int? = nil
    ) {
        self.grant_id = grant_id
        self.principal_id = principal_id
        self.run_id = run_id
        self.bundle_id = bundle_id
        self.app_name = app_name
        self.mode = mode
        self.idle_ttl_s = idle_ttl_s
        self.allowed_bundle_ids = allowed_bundle_ids
        self.allowed_roots = allowed_roots
        self.tier_ceiling = tier_ceiling
        self.max_ops_per_minute = max_ops_per_minute
    }
}
