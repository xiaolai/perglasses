import AppKit
import ApplicationServices
import PerglassesCore
import PerglassesControl
import Foundation
import Observation
import ServiceManagement

/// Human-facing OS-Control client in `Perglasses.app`.
///
/// Responsibilities:
/// - Connects to `perglasses-control` over bidirectional code-signed `NSXPCConnection` (`G5AR6VCNMA`).
/// - Registers the Carbon `⌃⌥⌘.` global kill-switch via `HotkeyCenter` (survives Secure Input & lock screen).
/// - Mints & revokes human-authorized `Safe Control` grants, re-checks `AXIsProcessTrusted` on wake,
///   and surfaces the metadata-only `~/.perglasses/control-audit.jsonl` log in Settings.
@Observable
final class ControlClient {
    private(set) var activeGrant: ControlGrant?
    private(set) var activeGrants: [ControlGrant] = []
    private(set) var grantLedgerHash: String = ConstitutionEpoch.sha256Hex("")
    private(set) var pendingProposals: [StagedProposal] = []
    private(set) var tccTrusted: Bool = AXIsProcessTrusted()
    private(set) var brokerTCCTrusted: Bool?
    private(set) var killSwitchRegistered: Bool = false
    private(set) var physicalTakeoverActive: Bool = false
    private(set) var confirmationSheetOpen: Bool = false
    private(set) var lastApprovedToken: String?
    private(set) var auditEntries: [ControlAuditEntry] = []
    private(set) var lastStatusNote: String?

    @ObservationIgnored private let killSwitch = HotkeyCenter()
    @ObservationIgnored private let takeoverMonitor = PhysicalTakeoverMonitor()
    @ObservationIgnored private let confirmSheet = ControlConfirmSheetController()
    @ObservationIgnored private let localSessions = ControlSessionManager()
    @ObservationIgnored private let auditLog = ControlAuditLog()
    @ObservationIgnored let proposalStore = ProposalStore()
    @ObservationIgnored private let xpcBridge = ControlXPCBridge()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var isPreviewMode = false

    func start() {
        refresh()
        takeoverMonitor.onTakeover = { [weak self] in
            DispatchQueue.main.async { self?.pauseForPhysicalTakeover() }
        }
        if let combo = KeyCombo("ctrl+opt+cmd+period") {
            let ok = killSwitch.register(id: "control.killSwitch", combo: combo) { [weak self] in
                self?.revokeAll(reason: "kill_switch_hotkey")
            }
            killSwitchRegistered = ok
            log(ok ? "control: kill-switch ⌃⌥⌘. registered" : "control: kill-switch ⌃⌥⌘. unavailable")
        }
        if Bundle.main.bundlePath.hasPrefix("/Applications/") {
            let service = SMAppService.agent(plistName: "com.perglasses.app.control.plist")
            if service.status == .notRegistered {
                try? service.register()
            }
        }

        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revokeAll(reason: "screen_locked") }
        })
        observers.append(dnc.addObserver(forName: NSNotification.Name("com.perglasses.app.control.confirmRequired"), object: nil, queue: .main) { [weak self] note in
            let json = note.object as? String
            MainActor.assumeIsolated {
                guard let self,
                      let json,
                      let data = json.data(using: .utf8),
                      let req = try? JSONDecoder().decode(ControlConfirmationRequest.self, from: data),
                      self.activeGrant?.grantID == req.grantID else { return }
                _ = self.confirmSheet.show(request: req, control: self) { _ in }
            }
        })
        let wnc = NSWorkspace.shared.notificationCenter
        observers.append(wnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revokeAll(reason: "system_sleep") }
        })
        observers.append(wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tccTrusted = AXIsProcessTrusted()
                if !self.tccTrusted {
                    self.revokeAll(reason: "tcc_lost_on_wake")
                }
            }
        })
    }

    func refresh() {
        tccTrusted = AXIsProcessTrusted()
        guard !isPreviewMode else { return }
        activeGrant = localSessions.currentGrant
        activeGrants = localSessions.activeGrants
        grantLedgerHash = localSessions.grantLedgerHash()
        auditEntries = auditLog.recent(limit: 20)
        pendingProposals = proposalStore.pending()
    }

    func refreshProposals() {
        pendingProposals = proposalStore.pending()
    }

    /// Marks an untrusted staged proposal as approved, promoted, or rejected strictly via native human action.
    func markProposalStatus(id: String, status: ProposalStatus) {
        _ = try? proposalStore.updateStatus(id: id, to: status)
        pendingProposals = proposalStore.pending()
        auditLog.append(ControlAuditEntry(
            operation: "proposal_\(status.rawValue)",
            grantID: id,
            outcome: "ok"
        ))
        auditEntries = auditLog.recent(limit: 20)
    }

    /// Mints a human-authorized 15-minute `Safe Control` or opt-in `Interactive Control` grant for one target app.
    /// Fails closed if the `⌃⌥⌘.` kill-switch failed to register.
    @discardableResult
    func mintGrant(bundleID: String, appName: String, mode: ControlGrantMode = .safe, ttlSeconds: Double = 900) -> String? {
        guard killSwitchRegistered else {
            lastStatusNote = "Cannot mint grant: ⌃⌥⌘. kill-switch failed to register."
            return "kill_switch_unavailable"
        }
        do {
            let grant = try localSessions.mintGrant(
                bundleID: bundleID,
                appName: appName,
                mode: mode,
                idleTTLSeconds: ttlSeconds
            )
            let tapStarted = takeoverMonitor.start()
            if mode == .interactive && !tapStarted {
                localSessions.revokeAll(reason: "takeover_tap_unavailable")
                activeGrant = nil
                physicalTakeoverActive = false
                lastStatusNote = "Cannot mint Interactive Control: physical takeover event tap unavailable."
                return "takeover_tap_unavailable"
            }
            activeGrant = grant
            physicalTakeoverActive = tapStarted
            let modeLabel = mode == .interactive ? "Interactive Control" : "Safe Control"
            lastStatusNote = "\(modeLabel) active for \(appName) (15m TTL · ⌃⌥⌘. to revoke)"
            auditLog.append(ControlAuditEntry(
                operation: "mint_grant",
                bundleID: bundleID,
                grantID: grant.grantID,
                outcome: "ok"
            ))
            auditEntries = auditLog.recent(limit: 20)
            forwardMintToBroker(grantID: grant.grantID, bundleID: bundleID, appName: appName, mode: mode, ttlSeconds: ttlSeconds)
            return nil
        } catch let err as ControlErrorCode {
            lastStatusNote = "Refused: \(err.rawValue)"
            auditLog.append(ControlAuditEntry(
                operation: "mint_grant",
                bundleID: bundleID,
                outcome: "denied",
                errorCode: err.rawValue
            ))
            auditEntries = auditLog.recent(limit: 20)
            return err.rawValue
        } catch {
            lastStatusNote = error.localizedDescription
            return error.localizedDescription
        }
    }

    /// Backwards-compatible helper for minting a `Safe Control` grant.
    @discardableResult
    func mintSafeGrant(bundleID: String, appName: String, ttlSeconds: Double = 900) -> String? {
        mintGrant(bundleID: bundleID, appName: appName, mode: .safe, ttlSeconds: ttlSeconds)
    }

    func pauseForPhysicalTakeover() {
        guard activeGrant != nil else { return }
        takeoverMonitor.stop()
        physicalTakeoverActive = false
        localSessions.pauseGrant(reason: "physical_takeover")
        activeGrant = localSessions.currentGrant
        lastStatusNote = "Paused automatically: physical input takeover detected"
        auditLog.append(ControlAuditEntry(
            operation: "pause_grant",
            bundleID: activeGrant?.bundleID,
            grantID: activeGrant?.grantID,
            outcome: "paused",
            errorCode: "physical_takeover"
        ))
        auditEntries = auditLog.recent(limit: 20)
        forwardPauseToBroker(reason: "physical_takeover")
    }

    func resumeActiveGrant() {
        guard let current = activeGrant else { return }
        let tapStarted = takeoverMonitor.start()
        if current.mode == .interactive && !tapStarted {
            lastStatusNote = "Cannot resume Interactive Control: physical takeover event tap unavailable."
            return
        }
        localSessions.resumeGrant()
        activeGrant = localSessions.currentGrant
        physicalTakeoverActive = tapStarted
        lastStatusNote = "Grant resumed by human"
        auditLog.append(ControlAuditEntry(
            operation: "resume_grant",
            bundleID: activeGrant?.bundleID,
            grantID: activeGrant?.grantID,
            outcome: "ok"
        ))
        auditEntries = auditLog.recent(limit: 20)
        forwardResumeToBroker()
    }

    func setConfirmationSheetOpen(_ open: Bool) {
        confirmationSheetOpen = open
        localSessions.setSheetOpen(open)
        forwardSheetOpenToBroker(open)
    }

    func approveConfirmationOnce(_ request: ControlConfirmationRequest) {
        _ = localSessions.issueSingleUseApproval(grantID: request.grantID, fingerprint: request.fingerprint)
        auditLog.append(ControlAuditEntry(
            operation: "approve_once",
            bundleID: request.bundleID,
            grantID: request.grantID,
            outcome: "ok"
        ))
        auditEntries = auditLog.recent(limit: 20)
        forwardApproveOnceToBroker(grantID: request.grantID, fingerprint: request.fingerprint)
    }

    /// Snapshot-only preview state for visual regression tests — NEVER forwards a grant to the real XPC broker.
    func previewGrant(bundleID: String, appName: String, mode: ControlGrantMode = .safe, pausedReason: String? = nil) {
        if let grant = try? localSessions.mintGrant(bundleID: bundleID, appName: appName, mode: mode, idleTTLSeconds: 900) {
            if let pausedReason, !pausedReason.isEmpty {
                localSessions.pauseGrant(reason: pausedReason)
            }
            activeGrant = localSessions.currentGrant
            activeGrants = localSessions.activeGrants
            grantLedgerHash = localSessions.grantLedgerHash()
            auditEntries = [
                ControlAuditEntry(operation: pausedReason != nil ? "pause_grant" : "ui_act.press", bundleID: bundleID, grantID: grant.grantID, outcome: pausedReason != nil ? "paused" : "ok", errorCode: pausedReason),
                ControlAuditEntry(operation: "mint_grant", bundleID: bundleID, grantID: grant.grantID, outcome: "ok"),
            ]
        }
    }

    /// Snapshot-only preview state for Sovereign Visor visual regression tests — never touches live user files or XPC.
    func previewVisorState() {
        isPreviewMode = true
        _ = try? localSessions.mintGrant(
            principalID: "agent:codex@legiod",
            runID: "run-42",
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .safe,
            maxOpsPerMinute: 60,
            idleTTLSeconds: 900
        )
        _ = try? localSessions.mintGrant(
            principalID: "agent:grok@legiod",
            runID: "run-17",
            bundleID: "com.apple.Safari",
            appName: "Safari",
            mode: .safe,
            maxOpsPerMinute: 30,
            idleTTLSeconds: 900
        )
        activeGrant = localSessions.currentGrant
        activeGrants = localSessions.activeGrants
        grantLedgerHash = localSessions.grantLedgerHash()
        auditEntries = [
            ControlAuditEntry(operation: "ui_snapshot", bundleID: "com.apple.Notes", grantID: activeGrants.first?.grantID, principalID: "agent:codex@legiod", runID: "run-42", outcome: "ok"),
            ControlAuditEntry(operation: "mint_grant", bundleID: "com.apple.Safari", grantID: activeGrants.last?.grantID, principalID: "agent:grok@legiod", runID: "run-17", outcome: "ok"),
            ControlAuditEntry(operation: "os_overview", bundleID: "com.apple.Notes", grantID: activeGrants.first?.grantID, principalID: "agent:codex@legiod", runID: "run-42", outcome: "ok"),
        ]
        pendingProposals = [
            StagedProposal(
                id: "prop-archive-01",
                principalID: "agent:codex@legiod",
                runID: "run-42",
                title: "Archive Duplicate Screen Recordings",
                rationale: "Found 2 older duplicate screen recordings (142 MB) in approved Downloads root.",
                suggestedKeyword: "arch",
                suggestedHotkey: nil,
                steps: [
                    ProposedStepPayload(kind: "move_or_rename_file", source: "~/Downloads/recording-copy.mov", destination: "~/Documents/Perglasses Archive/", createParents: true),
                    ProposedStepPayload(kind: "notify", title: "Archive Complete", body: "Moved duplicate recording safely (T1 undoable)."),
                ],
                status: .pending,
                indexGenID: 128
            ),
        ]
    }

    /// Snapshot-only preview state for visual regression tests — NEVER forwards a grant to the real XPC broker.
    func previewSafeGrant(bundleID: String, appName: String) {
        previewGrant(bundleID: bundleID, appName: appName, mode: .safe, pausedReason: nil)
    }

    func revokeAll(reason: String) {
        let hadGrant = activeGrant != nil || !activeGrants.isEmpty
        takeoverMonitor.stop()
        physicalTakeoverActive = false
        localSessions.revokeAll(reason: reason)
        activeGrant = nil
        activeGrants = []
        grantLedgerHash = localSessions.grantLedgerHash()
        if hadGrant || reason == "kill_switch_hotkey" {
            lastStatusNote = "All OS-Control grants revoked (\(reason))"
            auditLog.append(ControlAuditEntry(operation: "revoke_all", outcome: "revoked", errorCode: reason))
            auditEntries = auditLog.recent(limit: 20)
        }
        forwardRevokeToBroker(reason: reason)
    }

    func openAccessibilitySettings(prompt: Bool = false) {
        if prompt {
            let promptKey = "AXTrustedCheckOptionPrompt" as CFString
            let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Queries the live `perglasses-control` XPC broker for its independent `AXIsProcessTrusted()` status.
    /// Returns `nil` if the LaunchAgent broker is not installed or unreachable.
    @discardableResult
    func queryBrokerTCCStatus() async -> Bool? {
        let trusted = await xpcBridge.fetchBrokerTCCTrusted()
        brokerTCCTrusted = trusted
        return trusted
    }

    /// Re-registers the `perglasses-control` LaunchAgent and invalidates the XPC connection so newly granted
    /// Accessibility TCC entries take effect in the helper process.
    @discardableResult
    func restartControlBroker() async -> Bool {
        xpcBridge.invalidateConnection()
        if Bundle.main.bundlePath.hasPrefix("/Applications/") {
            let service = SMAppService.agent(plistName: "com.perglasses.app.control.plist")
            if service.status == .enabled {
                try? await service.unregister()
            }
            try? service.register()
        }
        try? await Task.sleep(for: .milliseconds(350))
        let refreshed = await queryBrokerTCCStatus()
        tccTrusted = AXIsProcessTrusted()
        return refreshed ?? tccTrusted
    }

    /// Returns running non-denylisted user applications eligible for a `Safe Control` grant.
    var eligibleApps: [(bundleID: String, name: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bid = app.bundleIdentifier, let name = app.localizedName else { continue }
            guard !ControlDenylist.isHardDenied(bundleID: bid, appName: name) else { continue }
            if seen.insert(bid).inserted {
                out.append((bid, name))
            }
        }
        if !seen.contains("com.apple.finder") {
            out.insert(("com.apple.finder", "Finder"), at: 0)
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    // MARK: - Code-Signed XPC Forwarding

    private func forwardMintToBroker(grantID: String, bundleID: String, appName: String, mode: ControlGrantMode, ttlSeconds: Double) {
        let req = MintGrantRequest(grant_id: grantID, bundle_id: bundleID, app_name: appName, mode: mode.rawValue, idle_ttl_s: ttlSeconds)
        guard let data = try? JSONEncoder().encode(req), let json = String(data: data, encoding: .utf8) else { return }
        xpcBridge.mintGrantJSON(json)
    }

    private func forwardRevokeToBroker(reason: String) {
        xpcBridge.revokeGrants(reason)
    }

    private func forwardPauseToBroker(reason: String) {
        xpcBridge.pauseGrant(reason)
    }

    private func forwardResumeToBroker() {
        xpcBridge.resumeGrant()
    }

    private func forwardSheetOpenToBroker(_ open: Bool) {
        xpcBridge.setSheetOpen(open)
    }

    private func forwardApproveOnceToBroker(grantID: String, fingerprint: String) {
        xpcBridge.approveActionOnce(grantID: grantID, fingerprint: fingerprint) { [weak self] token in
            DispatchQueue.main.async {
                self?.lastApprovedToken = token
            }
        }
    }
}

/// Nonisolated XPC bridge so `NSXPCConnection` reply/error/invalidation callbacks run safely on XPC queues
/// without triggering Swift 6 `-default-isolation MainActor` executor assertions (`SIGTRAP`).
private nonisolated final class ControlXPCBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    private func ensureConnection() -> NSXPCConnection {
        lock.withLock {
            if let existing = connection { return existing }
            let conn = NSXPCConnection(machServiceName: ControlXPCConstants.machServiceName, options: [])
            conn.setCodeSigningRequirement(ControlXPCConstants.codeSigningRequirement)
            conn.remoteObjectInterface = NSXPCInterface(with: PerglassesControlXPCProtocol.self)
            conn.invalidationHandler = { [weak self] in
                self?.lock.withLock { self?.connection = nil }
            }
            conn.resume()
            connection = conn
            return conn
        }
    }

    func mintGrantJSON(_ json: String) {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in } as? PerglassesControlXPCProtocol
        proxy?.mintGrantJSON(json) { _ in }
    }

    func revokeGrants(_ reason: String) {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in } as? PerglassesControlXPCProtocol
        proxy?.revokeGrants(reason) { _ in }
    }

    func pauseGrant(_ reason: String) {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in } as? PerglassesControlXPCProtocol
        proxy?.pauseGrant(reason) { _ in }
    }

    func resumeGrant() {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in } as? PerglassesControlXPCProtocol
        proxy?.resumeGrant { _ in }
    }

    func setSheetOpen(_ open: Bool) {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in } as? PerglassesControlXPCProtocol
        proxy?.setSheetOpen(open) { _ in }
    }

    func approveActionOnce(grantID: String, fingerprint: String, onToken: @escaping @Sendable (String?) -> Void) {
        let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in onToken(nil) } as? PerglassesControlXPCProtocol
        proxy?.approveActionOnce(grantID, fingerprint: fingerprint) { reply in
            guard let data = reply.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = obj["confirmation_token"] as? String else {
                onToken(nil)
                return
            }
            onToken(token)
        }
    }

    func invalidateConnection() {
        let existing: NSXPCConnection? = lock.withLock {
            let conn = connection
            connection = nil
            return conn
        }
        existing?.invalidate()
    }

    func fetchBrokerTCCTrusted() async -> Bool? {
        final class OnceContinuationBox: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Bool?, Never>?
            init(_ continuation: CheckedContinuation<Bool?, Never>) {
                self.continuation = continuation
            }
            func resumeOnce(returning value: Bool?) {
                let cont: CheckedContinuation<Bool?, Never>? = lock.withLock {
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.resume(returning: value)
            }
        }

        return await withCheckedContinuation { continuation in
            let box = OnceContinuationBox(continuation)

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                box.resumeOnce(returning: nil)
            }

            let proxy = ensureConnection().remoteObjectProxyWithErrorHandler { _ in
                box.resumeOnce(returning: nil)
            } as? PerglassesControlXPCProtocol

            guard let proxy else {
                box.resumeOnce(returning: nil)
                return
            }

            proxy.statusJSON { reply in
                guard let data = reply.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let trusted = obj["tcc_trusted"] as? Bool else {
                    box.resumeOnce(returning: nil)
                    return
                }
                box.resumeOnce(returning: trusted)
            }
        }
    }
}
