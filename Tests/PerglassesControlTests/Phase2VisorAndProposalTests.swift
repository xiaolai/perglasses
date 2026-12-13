import Foundation
import Testing
@testable import PerglassesControl

@Suite("Phase 2 (v0.5): ProposalStore 0600 Isolation, Sovereign Visor & <50ms Kill-Switch SLA")
struct Phase2VisorAndProposalTests {
    @Test("ProposalStore writes 0600 permissions, forces pending status, and rejects shell/T3 escalation")
    func proposalStoreWrites0600ForcesPendingAndRejectsEscalation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesProposals-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("staged-proposals.json")
        let store = ProposalStore(fileURL: file)

        // Untrusted caller attempts to spoof `status: .approved` -> MUST be forced to `.pending`!
        let spoofed = StagedProposal(
            id: "prop-spoof",
            principalID: "agent:codex@legiod",
            runID: "run-1",
            title: "Tidy Exports",
            rationale: "Archive old exports safely",
            steps: [
                ProposedStepPayload(kind: "move_or_rename_file", source: "~/Downloads/old.pdf", destination: "~/Documents/Archive/", createParents: true),
            ],
            status: .approved,
            indexGenID: 14
        )
        let staged = try store.stage(spoofed)
        #expect(staged.status == .pending)
        #expect(staged.proposalDigest.count == 64)
        #expect(store.pending().count == 1)

        // Verify strict 0600 permissions on disk
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Reject shell execution, runSignedScript, brokerControlAction, and path traversal
        for forbiddenKind in ["run_signed_script", "broker_control_action", "bash", "osascript"] {
            let bad = StagedProposal(
                principalID: "agent:codex@legiod",
                title: "Escalation",
                steps: [ProposedStepPayload(kind: forbiddenKind)]
            )
            #expect(throws: ProposalValidationError.disallowedStepKind(forbiddenKind)) {
                _ = try store.stage(bad)
            }
        }
        let traversal = StagedProposal(
            principalID: "agent:codex@legiod",
            title: "Traversal",
            steps: [ProposedStepPayload(kind: "move_or_rename_file", source: "/tmp/../etc/passwd", destination: "~/Documents/")]
        )
        #expect(throws: ProposalValidationError.unsafePath("/tmp/../etc/passwd")) {
            _ = try store.stage(traversal)
        }

        // Native human promotion updates status cleanly and removes from pending queue
        let promoted = try store.updateStatus(id: staged.id, to: .promoted)
        #expect(promoted.status == .promoted)
        #expect(store.pending().isEmpty)
        #expect(store.all().count == 1)
    }

    @Test("SovereignVisorSnapshot is strictly read-only and serializes epoch, leases, receipts, and proposals")
    func sovereignVisorSnapshotIsStrictlyReadOnlyAndComplete() throws {
        let ledger = GrantLedger()
        let grant = try ledger.mintGrant(
            principalID: "agent:codex@legiod",
            runID: "run-9",
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .safe
        )
        let epoch = ConstitutionEpoch(
            machineID: ConstitutionEpoch.localMachineID(),
            indexGenID: 77,
            worldDigest: ConstitutionEpoch.computeWorldDigest(
                frontmostBundleID: "com.apple.Notes",
                locked: false,
                secureInput: false,
                tccTrusted: true,
                snapshotGeneration: 3
            ),
            reflexDigest: ConstitutionEpoch.sha256Hex("reflex"),
            grantLedgerHash: ledger.grantLedgerHash()
        )
        let snapshot = SovereignVisorSnapshot(
            epoch: epoch,
            brokerReachable: true,
            tccTrusted: true,
            secureInput: false,
            locked: false,
            activeLeases: [VisorGrantLease(grant: grant)],
            recentReceipts: [ControlAuditEntry(operation: "os_overview", bundleID: "com.apple.Notes", grantID: grant.grantID, principalID: "agent:codex@legiod", outcome: "ok")],
            pendingProposals: [
                StagedProposal(
                    principalID: "agent:codex@legiod",
                    title: "Snap Left",
                    steps: [ProposedStepPayload(kind: "window_action", windowAction: "leftHalf")]
                ),
            ]
        )

        let data = try JSONEncoder().encode(snapshot)
        let rawJSONString = try #require(String(data: data, encoding: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["read_only"] as? Bool == true)
        #expect(json["approval_authority"] as? String == "native:Perglasses.app+ctrl+opt+cmd+period")
        #expect((json["active_leases"] as? [Any])?.count == 1)
        #expect((json["recent_receipts"] as? [Any])?.count == 1)
        #expect((json["pending_proposals"] as? [Any])?.count == 1)
        // Forge R2 P0: Read-only Visor snapshots MUST NEVER disclose raw bearer grant_id tokens!
        #expect(!rawJSONString.contains(grant.grantID))
        #expect(snapshot.activeLeases.first?.grantID.hasPrefix("grant:") == true)
        #expect(snapshot.recentReceipts.first?.grantID?.hasPrefix("grant:") == true)
    }

    @Test("Kill-Switch SLA: single global revoke revokes 20 active agent principals + ForegroundControlLease in < 50ms")
    func multiPrincipalKillSwitchRevokes20PrincipalsUnder50msSLA() throws {
        let ledger = GrantLedger()
        let lease = ForegroundControlLease()
        for i in 1...20 {
            _ = try ledger.mintGrant(
                principalID: "agent:worker-\(i)@legiod",
                runID: "run-\(i)",
                bundleID: "com.apple.Notes",
                appName: "Notes",
                mode: i % 2 == 0 ? .interactive : .safe
            )
        }
        #expect(ledger.activeGrantCount == 20)
        _ = try lease.acquire(principalID: "agent:worker-1@legiod", runID: "run-1", operation: .uiActPress, timeoutSeconds: 1.0)
        #expect(lease.currentHolder != nil)

        let start = DispatchTime.now().uptimeNanoseconds
        ledger.revokeAll(reason: "kill_switch_hotkey")
        lease.revokeAll()
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

        #expect(ledger.activeGrantCount == 0)
        #expect(lease.currentHolder == nil)
        #expect(elapsedMs < 50.0, "Kill-switch revocation of 20 principals exceeded 50ms SLA: \(elapsedMs)ms")
    }

    @Test("Forge P0-6: Concurrent multi-instance ProposalStore writes serialize via flock without losing records")
    func concurrentMultiInstanceProposalStoreWritesNeverLoseRecords() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perglasses-proposal-flock-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("staged-proposals.json")

        let count = 20
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...count {
                group.addTask {
                    // Separate ProposalStore instance per task simulates distinct OS processes racing the same file.
                    let store = ProposalStore(fileURL: fileURL)
                    let proposal = StagedProposal(
                        id: "prop-\(i)",
                        principalID: "agent:worker-\(i)@legiod",
                        title: "Concurrent Workflow \(i)",
                        steps: [ProposedStepPayload(kind: "window_action", windowAction: "leftHalf")]
                    )
                    _ = try store.stage(proposal)
                }
            }
            try await group.waitForAll()
        }

        let reader = ProposalStore(fileURL: fileURL)
        let saved = reader.all()
        #expect(saved.count == count)
        for i in 1...count {
            #expect(saved.contains { $0.id == "prop-\(i)" })
        }
    }
}
