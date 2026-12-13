import CryptoKit
import Foundation
#if os(macOS)
import IOKit
#endif

/// Shared risk & authority tier classification across `ControlPolicy` and `RecipeIR`.
/// Kept in `PerglassesControl` so `perglasses-control` and `PerglassesCLI` enforce tier ceilings
/// without ever importing `PerglassesLauncher` or touching `RecipeIR` / `HumanGestureIssuer`.
public enum ControlCapabilityTier: Int, Codable, Comparable, CaseIterable, Sendable {
    case t0ReadOnly = 0               // Observe-only: search, os_overview, ui_snapshot
    case t1ReversibleLocal = 1        // Reversible local actuation: app_control, window_manage, focus/scroll
    case t2DestructiveOrExternal = 2  // Elevated or external actions requiring dry-run / confirmation
    case t3InteractiveOSUI = 3        // Broker-gated interactive OS UI actuation (press, set_value, menu_invoke)

    public static func < (lhs: ControlCapabilityTier, rhs: ControlCapabilityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .t0ReadOnly: "T0"
        case .t1ReversibleLocal: "T1"
        case .t2DestructiveOrExternal: "T2"
        case .t3InteractiveOSUI: "T3"
        }
    }
}

/// Cryptographic epoch snapshot binding a Perglasses host's sovereign state to one physical machine.
///
/// Matches `contracts/constitution-epoch.schema.json`.
/// Policy templates may replicate across machines, but `machineID`, `indexGenID`, `reflexDigest`
/// (locally approved recipe digests), and `grantLedgerHash` remain strictly bound to local metal.
public struct ConstitutionEpoch: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let machineID: String
    public let indexGenID: UInt64
    public let worldDigest: String
    public let reflexDigest: String
    public let grantLedgerHash: String
    public let issuedAt: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case machineID = "machine_id"
        case indexGenID = "index_gen_id"
        case worldDigest = "world_digest"
        case reflexDigest = "reflex_digest"
        case grantLedgerHash = "grant_ledger_hash"
        case issuedAt = "issued_at"
    }

    public init(
        schemaVersion: Int = ConstitutionEpoch.currentSchemaVersion,
        machineID: String,
        indexGenID: UInt64,
        worldDigest: String,
        reflexDigest: String,
        grantLedgerHash: String,
        issuedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.schemaVersion = schemaVersion
        self.machineID = machineID
        self.indexGenID = indexGenID
        self.worldDigest = worldDigest
        self.reflexDigest = reflexDigest
        self.grantLedgerHash = grantLedgerHash
        self.issuedAt = issuedAt
    }

    /// Computes a deterministic SHA-256 hex digest of UTF-8 text.
    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    /// Computes a deterministic SHA-256 hex digest of arbitrary bytes.
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Computes a deterministic `worldDigest` over active OS/display/frontmost context metadata (never raw secrets).
    public static func computeWorldDigest(
        frontmostBundleID: String?,
        locked: Bool,
        secureInput: Bool,
        tccTrusted: Bool,
        snapshotGeneration: Int
    ) -> String {
        let canonical = "front=\(frontmostBundleID ?? "")|locked=\(locked)|secure=\(secureInput)|tcc=\(tccTrusted)|snap=\(snapshotGeneration)"
        return sha256Hex(canonical)
    }

    /// Computes a stable, privacy-preserving SHA-256 `machineID` bound to this physical macOS host
    /// (hashed IOPlatformUUID so raw hardware UUID is never exposed directly).
    public static func localMachineID() -> String {
        #if os(macOS)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let uuidRef = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               !uuidRef.isEmpty {
                return "mac-" + String(sha256Hex("perglasses:machine:\(uuidRef)").prefix(32))
            }
        }
        #endif
        let host = ProcessInfo.processInfo.hostName
        return "host-" + String(sha256Hex("perglasses:host:\(host)").prefix(32))
    }
}
