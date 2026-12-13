import Foundation
import PerglassesControl
import PerglassesCore

/// Strictly read-only builder for `SovereignVisorSnapshot` (`perglasses visor --json` and MCP `sovereign/visor`).
/// Never imports `PerglassesLauncher`, never mints grants, never approves proposals, and never mutates state.
enum SovereignVisorBuilder {
    static func buildSnapshot(
        indexDirectory: URL,
        auditLogURL: URL = ControlAuditLog.defaultURL,
        proposalStoreURL: URL = ProposalStore.defaultURL,
        queryBroker: Bool = true
    ) -> SovereignVisorSnapshot {
        let indexGenID: UInt64
        let mainDB = indexDirectory.appendingPathComponent(IndexStore.mainFile)
        if FileManager.default.fileExists(atPath: mainDB.path),
           let store = try? IndexStore(directory: indexDirectory, file: IndexStore.mainFile),
           let gen = try? store.indexGenID() {
            indexGenID = gen
        } else {
            indexGenID = 0
        }

        let brokerStatus = queryBroker ? fetchBrokerStatusSync(timeoutSeconds: 0.75) : nil
        let brokerReachable = brokerStatus != nil
        let tccTrusted = (brokerStatus?["tcc_trusted"] as? Bool) ?? false
        let secureInput = (brokerStatus?["secure_input"] as? Bool) ?? false
        let locked = (brokerStatus?["locked"] as? Bool) ?? false
        let worldDigest = (brokerStatus?["world_digest"] as? String)
            ?? ConstitutionEpoch.computeWorldDigest(
                frontmostBundleID: nil,
                locked: locked,
                secureInput: secureInput,
                tccTrusted: tccTrusted,
                snapshotGeneration: 0
            )
        let grantLedgerHash = (brokerStatus?["grant_ledger_hash"] as? String)
            ?? ConstitutionEpoch.sha256Hex("")

        var activeLeases: [VisorGrantLease] = []
        if let rawLeases = brokerStatus?["active_leases"] as? [[String: Any]] {
            for row in rawLeases {
                if let data = try? JSONSerialization.data(withJSONObject: row),
                   let lease = try? JSONDecoder().decode(VisorGrantLease.self, from: data) {
                    activeLeases.append(lease)
                }
            }
        }

        let reflexDigest = computeLocalTrustDigest(indexDirectory: indexDirectory)
        let epoch = ConstitutionEpoch(
            machineID: ConstitutionEpoch.localMachineID(),
            indexGenID: indexGenID,
            worldDigest: worldDigest,
            reflexDigest: reflexDigest,
            grantLedgerHash: grantLedgerHash
        )

        let receipts = ControlAuditLog(fileURL: auditLogURL).recent(limit: 20)
        let pending = ProposalStore(fileURL: proposalStoreURL).pending()

        return SovereignVisorSnapshot(
            epoch: epoch,
            brokerReachable: brokerReachable,
            tccTrusted: tccTrusted,
            secureInput: secureInput,
            locked: locked,
            activeLeases: activeLeases,
            recentReceipts: receipts,
            pendingProposals: pending
        )
    }

    /// Computes SHA-256 over device-local `recipe-trust.json` canonical digests without importing `PerglassesLauncher`.
    private static func computeLocalTrustDigest(indexDirectory: URL) -> String {
        let trustURL = indexDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("recipe-trust.json")
        guard let data = try? Data(contentsOf: trustURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return ConstitutionEpoch.sha256Hex("")
        }
        let canonical = raw.keys.sorted().compactMap { id -> String? in
            guard let digest = raw[id]?["canonicalDigest"] as? String else { return nil }
            return "\(id):\(digest)"
        }.joined(separator: "\n")
        return ConstitutionEpoch.sha256Hex(canonical)
    }

    private static func fetchBrokerStatusSync(timeoutSeconds: Double) -> [String: Any]? {
        #if os(macOS)
        let conn = NSXPCConnection(machServiceName: ControlXPCConstants.machServiceName, options: [])
        conn.setCodeSigningRequirement(ControlXPCConstants.codeSigningRequirement)
        conn.remoteObjectInterface = NSXPCInterface(with: PerglassesControlXPCProtocol.self)
        conn.resume()
        defer { conn.invalidate() }

        final class ReplyBox: @unchecked Sendable {
            private let lock = NSLock()
            private var raw: String?
            private var done = false
            func set(_ value: String?) -> Bool {
                lock.withLock {
                    guard !done else { return false }
                    done = true
                    raw = value
                    return true
                }
            }
            func get() -> String? { lock.withLock { raw } }
        }
        let box = ReplyBox()
        let sema = DispatchSemaphore(value: 0)

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in
            if box.set(nil) { sema.signal() }
        }) as? PerglassesControlXPCProtocol else {
            return nil
        }
        proxy.statusJSON { reply in
            if box.set(reply) { sema.signal() }
        }
        guard sema.wait(timeout: .now() + timeoutSeconds) == .success,
              let json = box.get(),
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
        #else
        return nil
        #endif
    }
}

func visorCommand(_ args: Arguments) throws -> Int32 {
    let skipBroker = args.flags.contains("--offline")
    let snapshot = SovereignVisorBuilder.buildSnapshot(
        indexDirectory: args.indexFolder,
        queryBroker: !skipBroker
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = args.flags.contains("--json")
        ? [.sortedKeys, .withoutEscapingSlashes]
        : [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(snapshot)
    if let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    return 0
}
