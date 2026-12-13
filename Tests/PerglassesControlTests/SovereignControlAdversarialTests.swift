import Foundation
import Testing
@testable import PerglassesControl

/// Fault-injecting mock transport backed by a real broker `IdempotencyLedger` to test
/// forced XPC timeouts and post-timeout receipt reconciliation with zero duplicate mutations.
private final class FaultInjectingBrokerTransport: ControlTransportProtocol, @unchecked Sendable {
    let ledger = IdempotencyLedger()
    private let lock = NSLock()
    private var _executionCount = 0
    let simulatedLatencyMs: UInt64

    var executionCount: Int {
        lock.withLock { _executionCount }
    }

    init(simulatedLatencyMs: UInt64) {
        self.simulatedLatencyMs = simulatedLatencyMs
    }

    func executeControlJSON(_ requestJSON: String) async throws -> String {
        guard let data = requestJSON.data(using: .utf8),
              let req = try? JSONDecoder().decode(ControlRPCRequest.self, from: data) else {
            return "{\"ok\":false,\"error\":\"bad_json\"}"
        }
        let principal = req.principal_id ?? ControlGrant.defaultPrincipalID
        let runID = req.run_id ?? ControlGrant.defaultRunID
        let grantID = req.grant_id ?? ""
        let idemKey = req.idempotency_key ?? UUID().uuidString
        let fp = req.canonicalRequestFingerprint(resolvedBundleID: req.bundle_id ?? "")

        switch ledger.begin(
            principalID: principal,
            runID: runID,
            grantID: grantID,
            idempotencyKey: idemKey,
            requestFingerprint: fp
        ) {
        case let .alreadyCompleted(reply, _):
            return reply
        case .inFlight:
            return "{\"ok\":false,\"error_code\":\"in_flight\"}"
        case .conflict:
            return "{\"ok\":false,\"error_code\":\"idempotency_conflict\"}"
        case .proceed:
            break
        }

        // Simulate slow AX/XPC actuation exceeding client timeout while broker completes execution.
        let reply = await Task.detached { [self] () -> String in
            try? await Task.sleep(nanoseconds: self.simulatedLatencyMs * 1_000_000)
            let count: Int = self.lock.withLock {
                self._executionCount += 1
                return self._executionCount
            }
            let json = "{\"ok\":true,\"action\":\"\(req.action ?? "press")\",\"exec_seq\":\(count),\"idempotency_key\":\"\(idemKey)\"}"
            self.ledger.commit(
                principalID: principal,
                runID: runID,
                grantID: grantID,
                idempotencyKey: idemKey,
                requestFingerprint: fp,
                replyJSON: json
            )
            return json
        }.value

        return reply
    }

    func reconcileReceiptJSON(
        idempotencyKey: String,
        principalID: String,
        runID: String,
        grantID: String,
        requestFingerprint: String
    ) async throws -> String {
        let rec = ledger.reconcile(
            principalID: principalID,
            runID: runID,
            grantID: grantID,
            idempotencyKey: idempotencyKey,
            requestFingerprint: requestFingerprint
        )
        let data = try JSONEncoder().encode(rec)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }
}

@Suite("Sovereign Control Adversarial: Multi-Principal Ledger, Foreground Lease, Multiplexing & Timeout Reconciliation")
struct SovereignControlAdversarialTests {
    @Test("Multi-principal GrantLedger isolates principals, enforces tier ceilings, and revokes ALL N principals via single kill-switch")
    func multiPrincipalGrantLedgerIsolationAndGlobalKillSwitch() throws {
        let ledger = GrantLedger()
        let t0: Double = 1_800_000_000
        let emptyHash = ledger.grantLedgerHash()

        let gCodex = try ledger.mintGrant(
            principalID: "agent:codex@legiod",
            runID: "run-1",
            bundleID: "com.apple.Notes",
            allowedRoots: ["/Users/demo/Notes"],
            appName: "Notes",
            mode: .interactive,
            tierCeiling: .t3InteractiveOSUI,
            maxOpsPerMinute: 10,
            now: t0
        )
        let gGrok = try ledger.mintGrant(
            principalID: "agent:grok@legiod",
            runID: "run-2",
            bundleID: "com.apple.Safari",
            allowedRoots: ["/Users/demo/Research"],
            appName: "Safari",
            mode: .safe,
            tierCeiling: .t1ReversibleLocal,
            maxOpsPerMinute: 10,
            now: t0
        )
        let gAgy = try ledger.mintGrant(
            principalID: "agent:agy@legiod",
            runID: "run-3",
            bundleID: "com.apple.finder",
            allowedRoots: ["/Users/demo/Docs"],
            appName: "Finder",
            mode: .interactive,
            tierCeiling: .t1ReversibleLocal, // Ceiling below interactive T3!
            maxOpsPerMinute: 10,
            now: t0
        )
        #expect(ledger.activeGrantCount == 3)
        let activeHash = ledger.grantLedgerHash()
        #expect(activeHash != emptyHash)
        #expect(activeHash.count == 64)

        // Codex succeeds on its own Notes grant
        let vCodex = try ledger.validate(
            grantID: gCodex.grantID,
            principalID: "agent:codex@legiod",
            runID: "run-1",
            operation: .uiActPress,
            targetBundleID: "com.apple.Notes",
            targetPID: 400,
            perglassesPID: 999,
            frontmostBundleID: "com.apple.Notes",
            isLocked: false,
            isSecureInput: false,
            tccTrusted: true,
            sheetOpen: false,
            now: t0 + 1
        )
        #expect(vCodex.principalID == "agent:codex@legiod")

        // Cross-principal spoofing: Grok CANNOT use Codex's grantID
        #expect(throws: ControlErrorCode.noActiveGrant) {
            try ledger.validate(
                grantID: gCodex.grantID,
                principalID: "agent:grok@legiod",
                runID: "run-2",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 400,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 2
            )
        }

        // Cross-app targeting: Grok CANNOT target Notes under its Safari grant
        #expect(throws: ControlErrorCode.wrongTargetApp) {
            try ledger.validate(
                grantID: gGrok.grantID,
                principalID: "agent:grok@legiod",
                runID: "run-2",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 400,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 3
            )
        }

        // Tier ceiling enforcement: Agy has mode=.interactive but tierCeiling=.t1ReversibleLocal -> T3 press refused!
        #expect(throws: ControlErrorCode.tierCeilingExceeded) {
            try ledger.validate(
                grantID: gAgy.grantID,
                principalID: "agent:agy@legiod",
                runID: "run-3",
                operation: .uiActPress,
                targetBundleID: "com.apple.finder",
                targetPID: 401,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.finder",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 4
            )
        }

        // Ambiguous request with neither principal_id nor grant_id fails closed when multiple agents exist
        #expect(throws: ControlErrorCode.noActiveGrant) {
            try ledger.validate(
                grantID: nil,
                principalID: nil,
                runID: nil,
                operation: .osOverview,
                targetBundleID: "com.apple.finder",
                targetPID: 401,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.finder",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 5
            )
        }

        // Single-chord global kill-switch (`⌃⌥⌘.`) revokes ALL 3 active principals atomically!
        ledger.revokeAll(reason: "kill_switch_hotkey")
        #expect(ledger.activeGrantCount == 0)
        #expect(ledger.grantLedgerHash() == emptyHash)
        for (pid, rid, gid) in [
            ("agent:codex@legiod", "run-1", gCodex.grantID),
            ("agent:grok@legiod", "run-2", gGrok.grantID),
            ("agent:agy@legiod", "run-3", gAgy.grantID),
        ] {
            #expect(throws: ControlErrorCode.noActiveGrant) {
                try ledger.validate(
                    grantID: gid,
                    principalID: pid,
                    runID: rid,
                    operation: .osOverview,
                    targetBundleID: "com.apple.finder",
                    targetPID: 401,
                    perglassesPID: 999,
                    frontmostBundleID: "com.apple.finder",
                    isLocked: false,
                    isSecureInput: false,
                    tccTrusted: true,
                    sheetOpen: false,
                    now: t0 + 6
                )
            }
        }
    }

    @Test("Per-principal sliding-window rate budget isolates noisy principals without starving others")
    func perPrincipalRateBudgetEnforcementIsIsolated() throws {
        let ledger = GrantLedger()
        let t0: Double = 1_800_000_000
        let gA = try ledger.mintGrant(
            principalID: "agent:noisy",
            runID: "r1",
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .safe,
            maxOpsPerMinute: 3,
            now: t0
        )
        let gB = try ledger.mintGrant(
            principalID: "agent:polite",
            runID: "r1",
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .safe,
            maxOpsPerMinute: 5,
            now: t0
        )

        // Agent A consumes all 3 allowed ops in the 60s window
        for i in 0..<3 {
            _ = try ledger.validate(
                grantID: gA.grantID,
                principalID: "agent:noisy",
                runID: "r1",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 500,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + Double(i)
            )
        }
        // 4th op within 60s is rejected with rateLimitExceeded
        #expect(throws: ControlErrorCode.rateLimitExceeded) {
            try ledger.validate(
                grantID: gA.grantID,
                principalID: "agent:noisy",
                runID: "r1",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 500,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 10
            )
        }

        // Agent B is unaffected and succeeds cleanly
        for i in 0..<5 {
            _ = try ledger.validate(
                grantID: gB.grantID,
                principalID: "agent:polite",
                runID: "r1",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 500,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 10 + Double(i)
            )
        }

        // After sliding window expires (+65s), Agent A can operate again
        _ = try ledger.validate(
            grantID: gA.grantID,
            principalID: "agent:noisy",
            runID: "r1",
            operation: .uiActFocus,
            targetBundleID: "com.apple.Notes",
            targetPID: 500,
            perglassesPID: 999,
            frontmostBundleID: "com.apple.Notes",
            isLocked: false,
            isSecureInput: false,
            tccTrusted: true,
            sheetOpen: false,
            now: t0 + 65
        )
    }

    @Test("Exclusive ForegroundControlLease serializes concurrent GUI actuation while Observe stays non-blocking")
    func exclusiveForegroundControlLeaseSerializesActAndAllowsConcurrentObserve() throws {
        // Verify Observe ops never require the foreground lease, while Act ops always do
        #expect(ControlOperation.osOverview.requiresForegroundLease == false)
        #expect(ControlOperation.uiSnapshot.requiresForegroundLease == false)
        #expect(ControlOperation.uiActFocus.requiresForegroundLease == true)
        #expect(ControlOperation.uiActPress.requiresForegroundLease == true)
        #expect(ControlOperation.windowManage.requiresForegroundLease == true)
        #expect(ControlOperation.appControl.requiresForegroundLease == true)

        let lease = ForegroundControlLease()
        final class LeaseStats: @unchecked Sendable {
            private let lock = NSLock()
            private var current = 0
            private var maxObserved = 0
            private var completed = 0
            func enter() {
                lock.withLock {
                    current += 1
                    maxObserved = max(maxObserved, current)
                }
            }
            func leave() {
                lock.withLock {
                    current -= 1
                    completed += 1
                }
            }
            func snapshot() -> (maxObserved: Int, completed: Int) {
                lock.withLock { (maxObserved, completed) }
            }
        }
        let stats = LeaseStats()

        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        for idx in 0..<4 {
            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    try lease.withExclusiveLease(
                        principalID: "agent:p\(idx)",
                        runID: "r\(idx)",
                        operation: .uiActPress,
                        timeoutSeconds: 2.0
                    ) {
                        stats.enter()
                        Thread.sleep(forTimeInterval: 0.025)
                        stats.leave()
                    }
                } catch {
                    Issue.record("Unexpected lease failure: \(error)")
                }
            }
        }
        #expect(group.wait(timeout: .now() + 5) == .success)
        let snap = stats.snapshot()
        #expect(snap.maxObserved == 1)
        #expect(snap.completed == 4)

        // Contention timeout throws foregroundBusy
        let held = try lease.acquire(principalID: "agent:holder", runID: "r1", operation: .uiActPress, timeoutSeconds: 1.0)
        #expect(throws: ControlErrorCode.foregroundBusy) {
            _ = try lease.acquire(principalID: "agent:contender", runID: "r2", operation: .uiActPress, timeoutSeconds: 0.05)
        }
        lease.release(held)
    }

    @Test("Forced XPC timeout injection + retries with same idempotency_key produce 0 duplicate mutations via receipt reconciliation")
    func forcedXPCTimeoutInjectionAndRetryProducesZeroDuplicateMutations() async throws {
        // Broker takes 120ms to commit; client times out at 50ms and reconciles up to 5× every 40ms
        let transport = FaultInjectingBrokerTransport(simulatedLatencyMs: 120)
        let client = ReconcilingControlClient(
            transport: transport,
            timeoutSeconds: 0.05,
            reconcileAttempts: 5,
            reconcileDelaySeconds: 0.04
        )
        let req = ControlRPCRequest(
            tool: "ui_act",
            grant_id: "g-1",
            principal_id: "agent:codex@legiod",
            run_id: "run-99",
            idempotency_key: "idem-press-001",
            bundle_id: "com.apple.Notes",
            action: "press",
            snapshot_id: "snap-1",
            generation: 1,
            node_id: "n4"
        )

        // Call 1: times out at 50ms, then reconciles after broker commits at 120ms -> receives exact receipt!
        let (reply1, isErr1) = await client.execute(req)
        #expect(isErr1 == false)
        #expect(reply1.contains("\"exec_seq\":1"))
        #expect(transport.executionCount == 1)

        // Retries 2, 3, 4 with the SAME idempotency_key MUST return the cached receipt with ZERO extra executions!
        for _ in 0..<3 {
            let (retryReply, retryErr) = await client.execute(req)
            #expect(retryErr == false)
            #expect(retryReply == reply1)
        }
        #expect(transport.executionCount == 1)

        // Also test in_flight reconciliation when broker is still running past reconcile window
        let slowTransport = FaultInjectingBrokerTransport(simulatedLatencyMs: 250)
        let impatientClient = ReconcilingControlClient(
            transport: slowTransport,
            timeoutSeconds: 0.05,
            reconcileAttempts: 2,
            reconcileDelaySeconds: 0.02
        )
        let slowReq = ControlRPCRequest(
            tool: "ui_act",
            grant_id: "g-1",
            principal_id: "agent:codex@legiod",
            run_id: "run-99",
            idempotency_key: "idem-slow-002",
            bundle_id: "com.apple.Notes",
            action: "press"
        )
        let (inFlightReply, inFlightErr) = await impatientClient.execute(slowReq)
        #expect(inFlightErr == true)
        #expect(inFlightReply.contains("\"error_code\":\"in_flight\""))

        // Wait for broker to finish, then retry with same idempotency_key -> reconciles cleanly, STILL 1 execution!
        try await Task.sleep(nanoseconds: 250_000_000)
        let (recoveredReply, recoveredErr) = await impatientClient.execute(slowReq)
        #expect(recoveredErr == false)
        #expect(recoveredReply.contains("\"exec_seq\":1"))
        #expect(slowTransport.executionCount == 1)
    }

    @Test("Multiplexed JSON-RPC executes requests concurrently without head-of-line blocking and honors $/cancelRequest")
    func multiplexedJSONRPCConcurrentExecutionAndExplicitCancellation() async throws {
        final class OutputCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func append(_ line: String) { lock.withLock { lines.append(line) } }
            func snapshot() -> [String] { lock.withLock { lines } }
        }
        let collector = OutputCollector()

        let server = MultiplexedJSONRPCServer(
            handler: { req in
                switch req.method {
                case "slow":
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    return MultiplexedJSONRPCServer.responseJSON(idJSON: req.idJSON, result: ["kind": "slow"])
                case "fast":
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    return MultiplexedJSONRPCServer.responseJSON(idJSON: req.idJSON, result: ["kind": "fast"])
                case "cancellable":
                    do {
                        try await Task.sleep(nanoseconds: 5_000_000_000)
                        return MultiplexedJSONRPCServer.responseJSON(idJSON: req.idJSON, result: ["kind": "completed"])
                    } catch {
                        return MultiplexedJSONRPCServer.errorJSON(idJSON: req.idJSON, code: -32800, message: "Cancelled")
                    }
                default:
                    return MultiplexedJSONRPCServer.errorJSON(idJSON: req.idJSON, code: -32601, message: "Not found")
                }
            },
            writer: { line in
                collector.append(line)
            }
        )

        // Dispatch slow (#1), fast (#2), and cancellable (#3) concurrently, then cancel #3 immediately
        server.ingestLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"slow\",\"params\":{}}")
        server.ingestLine("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"fast\",\"params\":{}}")
        server.ingestLine("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"cancellable\",\"params\":{}}")
        try await Task.sleep(nanoseconds: 20_000_000)
        server.ingestLine("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":3}}")

        await server.waitForAll()

        let captured = collector.snapshot()
        #expect(captured.count == 3)

        // Request #2 ("fast") MUST finish BEFORE Request #1 ("slow") — zero head-of-line blocking!
        let idxFast = try #require(captured.firstIndex { $0.contains("\"id\":2") })
        let idxSlow = try #require(captured.firstIndex { $0.contains("\"id\":1") })
        #expect(idxFast < idxSlow)

        // Request #3 MUST return JSON-RPC error -32800 (Request cancelled) rather than blocking for 5s
        let cancelledLine = try #require(captured.first { $0.contains("\"id\":3") })
        #expect(cancelledLine.contains("-32800"))
    }

    @Test("ConstitutionEpoch encodes all canonical contract fields cleanly")
    func constitutionEpochEncodingMatchesSchemaContract() throws {
        let ledger = GrantLedger()
        let epoch = ConstitutionEpoch(
            machineID: ConstitutionEpoch.localMachineID(),
            indexGenID: 42,
            worldDigest: ConstitutionEpoch.computeWorldDigest(
                frontmostBundleID: "com.apple.Notes",
                locked: false,
                secureInput: false,
                tccTrusted: true,
                snapshotGeneration: 7
            ),
            reflexDigest: ConstitutionEpoch.sha256Hex("recipe:1"),
            grantLedgerHash: ledger.grantLedgerHash()
        )
        let data = try JSONEncoder().encode(epoch)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["schema_version"] as? Int == 1)
        #expect((obj["machine_id"] as? String)?.count ?? 0 >= 16)
        #expect(obj["index_gen_id"] as? Int == 42)
        #expect((obj["world_digest"] as? String)?.count == 64)
        #expect((obj["reflex_digest"] as? String)?.count == 64)
        #expect((obj["grant_ledger_hash"] as? String)?.count == 64)
        #expect((obj["issued_at"] as? String)?.isEmpty == false)
    }

    @Test("Forge P0-1: Non-human principals CANNOT select grants by principal_id/run_id alone without capability grant_id")
    func nonHumanPrincipalsMustPresentGrantCapabilityToken() throws {
        let ledger = GrantLedger()
        let t0: Double = 1_800_000_000
        let agentGrant = try ledger.mintGrant(
            principalID: "agent:codex@legiod",
            runID: "run-9",
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .safe,
            now: t0
        )

        // Caller supplying ONLY principal_id + run_id without grant_id MUST fail closed!
        #expect(throws: ControlErrorCode.noActiveGrant) {
            try ledger.validate(
                grantID: nil,
                principalID: "agent:codex@legiod",
                runID: "run-9",
                operation: .uiActFocus,
                targetBundleID: "com.apple.Notes",
                targetPID: 400,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 1
            )
        }

        // Caller supplying neither grant_id nor principal_id CANNOT silently adopt a sole non-human grant!
        #expect(throws: ControlErrorCode.noActiveGrant) {
            try ledger.validate(
                grantID: nil,
                principalID: nil,
                runID: nil,
                operation: .osOverview,
                targetBundleID: "com.apple.Notes",
                targetPID: 400,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false,
                now: t0 + 2
            )
        }

        // Presenting the exact capability grant_id succeeds
        let ok = try ledger.validate(
            grantID: agentGrant.grantID,
            principalID: "agent:codex@legiod",
            runID: "run-9",
            operation: .uiActFocus,
            targetBundleID: "com.apple.Notes",
            targetPID: 400,
            perglassesPID: 999,
            frontmostBundleID: "com.apple.Notes",
            isLocked: false,
            isSecureInput: false,
            tccTrusted: true,
            sheetOpen: false,
            now: t0 + 3
        )
        #expect(ok.grantID == agentGrant.grantID)
    }

    @Test("Forge P0-4: Multi-bundle grant pins browser origin host for secondary browser bundle")
    func multiBundleGrantEnforcesSecondaryBrowserOriginAndConfirmation() throws {
        let ledger = GrantLedger()
        let grant = try ledger.mintGrant(
            principalID: "agent:codex@legiod",
            runID: "run-multi",
            bundleID: "com.apple.Notes",
            allowedBundleIDs: ["com.apple.Notes", "com.apple.Safari", "com.apple.systempreferences"],
            appName: "Notes",
            mode: .interactive
        )

        // Secondary browser bundle (Safari) MUST pin origin host and pause grant on host drift
        #expect(ledger.observeBrowserHost("docs.swift.org", grantID: grant.grantID, bundleID: "com.apple.Safari") == false)
        #expect(ledger.observeBrowserHost("docs.swift.org", grantID: grant.grantID, bundleID: "com.apple.Safari") == false)
        #expect(ledger.observeBrowserHost("evil.example", grantID: grant.grantID, bundleID: "com.apple.Safari") == true)
        #expect(ledger.grant(forGrantID: grant.grantID)?.pausedReason == "browser_origin_changed")

        // Secondary System Settings bundle MUST trigger `.systemSettingsUnlock`
        let reason = ControlConfirmationPolicy.requiresConfirmation(
            bundleID: "com.apple.systempreferences",
            title: "Allow Privacy Access",
            label: nil
        )
        #expect(reason == .systemSettingsUnlock)
    }

    @Test("Forge P1-2: IdempotencyLedger isolates runs/grants/peers and rejects conflicting action payloads")
    func idempotencyLedgerIsolatesScopeAndRejectsPayloadConflict() {
        let ledger = IdempotencyLedger()
        let reqPress = ControlRPCRequest(tool: "ui_act", grant_id: "g1", principal_id: "agent:a", run_id: "r1", idempotency_key: "k1", bundle_id: "com.apple.Notes", action: "press", node_id: "n1")
        let reqDifferent = ControlRPCRequest(tool: "ui_act", grant_id: "g1", principal_id: "agent:a", run_id: "r1", idempotency_key: "k1", bundle_id: "com.apple.Notes", action: "press", node_id: "n2")
        let fp1 = reqPress.canonicalRequestFingerprint(resolvedBundleID: "com.apple.Notes")
        let fp2 = reqDifferent.canonicalRequestFingerprint(resolvedBundleID: "com.apple.Notes")
        #expect(fp1 != fp2)

        #expect(ledger.begin(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 1001, idempotencyKey: "k1", requestFingerprint: fp1) == .proceed)
        ledger.commit(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 1001, idempotencyKey: "k1", requestFingerprint: fp1, replyJSON: "{\"ok\":true,\"node\":\"n1\"}")

        // Reusing same key with DIFFERENT action payload returns `.conflict`
        #expect(ledger.begin(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 1001, idempotencyKey: "k1", requestFingerprint: fp2) == .conflict)

        // Different runID, grantID, or peerPID MUST NOT see peer 1001's receipt!
        #expect(ledger.reconcile(principalID: "agent:a", runID: "r2", grantID: "g1", peerPID: 1001, idempotencyKey: "k1").status == "not_found")
        #expect(ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g2", peerPID: 1001, idempotencyKey: "k1").status == "not_found")
        #expect(ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 2002, idempotencyKey: "k1").status == "not_found")

        // Omitting requestFingerprint when an entry carries one fails closed with conflict
        let missingFp = ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 1001, idempotencyKey: "k1")
        #expect(missingFp.status == "conflict")

        // Exact matching tuple + requestFingerprint reconciles cleanly
        let rec = ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 1001, idempotencyKey: "k1", requestFingerprint: fp1)
        #expect(rec.status == "completed")
        #expect(rec.reply_json == "{\"ok\":true,\"node\":\"n1\"}")
    }

    @Test("Forge P1-3: ReconcilingControlClient enforces hard deadline when reconcileReceiptJSON itself hangs")
    func reconcilingClientBoundsHungReconciliationTransport() async {
        final class HungTransport: ControlTransportProtocol, @unchecked Sendable {
            func executeControlJSON(_ requestJSON: String) async throws -> String {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "{\"ok\":true}"
            }
            func reconcileReceiptJSON(
                idempotencyKey: String,
                principalID: String,
                runID: String,
                grantID: String,
                requestFingerprint: String
            ) async throws -> String {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "{\"ok\":true}"
            }
        }

        let client = ReconcilingControlClient(
            transport: HungTransport(),
            timeoutSeconds: 0.08,
            reconcileAttempts: 3,
            reconcileDelaySeconds: 0.02,
            reconcileAttemptTimeoutSeconds: 0.06,
            reconcileTotalDeadlineSeconds: 0.20
        )
        let start = Date()
        let (reply, isError) = await client.execute(
            ControlRPCRequest(
                tool: "ui_act",
                grant_id: "g-hung",
                principal_id: "agent:codex@legiod",
                run_id: "r-hung",
                idempotency_key: "hung-key-1",
                action: "press"
            )
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(isError == true)
        #expect(reply.contains("\"error_code\":\"timeout\""))
        #expect(elapsed < 1.5, "Hung reconciliation exceeded bounded deadline: \(elapsed)s")
    }

    @Test("Forge P1-1: MultiplexedJSONRPCServer flushes ALL replies before waitForAll() returns under burst load")
    func multiplexedServerFlushesAllRepliesBeforeEOFDrain() async {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func append(_ line: String) { lock.withLock { lines.append(line) } }
            func count() -> Int { lock.withLock { lines.count } }
        }
        let collector = Collector()
        let server = MultiplexedJSONRPCServer(
            handler: { req in
                // Mix instant completions with tiny async yields to exercise fast-finish race paths
                if req.idJSON.hasSuffix("0") {
                    try? await Task.sleep(nanoseconds: 2_000_000)
                }
                return MultiplexedJSONRPCServer.responseJSON(idJSON: req.idJSON, result: ["ok": true])
            },
            writer: { line in collector.append(line) }
        )

        let total = 50
        for i in 1...total {
            server.ingestLine("{\"jsonrpc\":\"2.0\",\"id\":\(i),\"method\":\"ping\",\"params\":{}}")
        }
        await server.waitForAll()
        #expect(collector.count() == total)
    }

    @Test("Forge R2: IdempotencyLedger preserves in-flight entries under capacity pressure and detects fingerprint conflict on reconcile")
    func idempotencyLedgerPreservesInFlightAndDetectsReconcileConflict() {
        let ledger = IdempotencyLedger(ttlSeconds: 600, maxEntries: 64)
        #expect(ledger.begin(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 10, idempotencyKey: "inflight-0", requestFingerprint: "fp-orig") == .proceed)

        // Fill ledger beyond maxEntries (64) with completed entries
        for i in 1...80 {
            let k = "done-\(i)"
            #expect(ledger.begin(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 10, idempotencyKey: k, requestFingerprint: "fp-\(i)") == .proceed)
            ledger.commit(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 10, idempotencyKey: k, requestFingerprint: "fp-\(i)", replyJSON: "{\"ok\":true}")
        }

        // In-flight entry MUST NOT have been evicted!
        let recInFlight = ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 10, idempotencyKey: "inflight-0", requestFingerprint: "fp-orig")
        #expect(recInFlight.status == "in_flight")

        // Reconciling with a mismatched fingerprint MUST return conflict!
        let recConflict = ledger.reconcile(principalID: "agent:a", runID: "r1", grantID: "g1", peerPID: 10, idempotencyKey: "inflight-0", requestFingerprint: "fp-tampered")
        #expect(recConflict.status == "conflict")
        #expect(recConflict.ok == false)
    }

    @Test("Forge R2: ForegroundControlLease revokeAll never allows a second holder to overlap an executing holder")
    func foregroundLeaseRevokePreventsOverlappingExecution() throws {
        let lease = ForegroundControlLease()
        let token1 = try lease.acquire(principalID: "agent:a", runID: "r1", operation: .uiActPress, timeoutSeconds: 0.5)
        lease.revokeAll()
        #expect(lease.currentHolder == nil)

        // While token1 has not yet released, another acquire MUST time out with foregroundBusy rather than overlapping!
        #expect(throws: ControlErrorCode.foregroundBusy) {
            _ = try lease.acquire(principalID: "agent:b", runID: "r2", operation: .uiActPress, timeoutSeconds: 0.05)
        }

        // Once token1 finishes and releases, the next acquire succeeds cleanly.
        lease.release(token1)
        let token2 = try lease.acquire(principalID: "agent:b", runID: "r2", operation: .uiActPress, timeoutSeconds: 0.2)
        lease.release(token2)
    }
}
