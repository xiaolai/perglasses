import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PerglassesControl
import Foundation

/// Isolated Accessibility & Window Management broker running inside `perglasses-control`.
///
/// Enforces:
/// - Bounded AX walk: 250 ms/node timeout, depth cap 8, node cap 400, byte cap 32 KB.
/// - `AXSecureTextField` redaction (`"[REDACTED]"`).
/// - Denylist masking in `os_overview` (`"[REDACTED]"`).
/// - `Perglasses.app` PID self-target refusal.
/// - Explicit `partial`, `stale`, `tcc_lost`, `locked`, `secure_input` returns.
final class AXBroker: @unchecked Sendable {
    static let maxDepth = 8
    static let maxNodes = 400
    static let maxBytes = 32 * 1024
    static let nodeTimeoutSeconds: Float = 0.25

    let sessions = ControlSessionManager()
    let foregroundLease = ForegroundControlLease()
    let idempotency = IdempotencyLedger()
    let audit = ControlAuditLog()
    private let lock = NSLock()
    private var isScreenLocked = false
    private var snapshotGeneration = 0
    private var lastSnapshotID: String?
    private var lastSnapshotGrantID: String?
    private var lastSnapshotElements: [String: AXUIElement] = [:]
    private var lastSnapshotBundleID: String?

    init() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setLocked(true)
        }
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.setLocked(false)
        }
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.revokeAll(reason: "system_sleep")
        }
        wnc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.revokeAll(reason: "fast_user_switch")
        }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            if !AXIsProcessTrusted() {
                self?.revokeAll(reason: "tcc_lost_on_wake")
            }
        }
        wnc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.sessions.handleFrontmostAppChanged(bundleID: app?.bundleIdentifier)
        }
    }

    private func setLocked(_ locked: Bool) {
        lock.withLock { isScreenLocked = locked }
        if locked { revokeAll(reason: "screen_locked") }
    }

    func revokeAll(reason: String) {
        sessions.revokeAll(reason: reason)
        foregroundLease.revokeAll()
        lock.withLock {
            lastSnapshotID = nil
            lastSnapshotGrantID = nil
            lastSnapshotElements.removeAll()
            lastSnapshotBundleID = nil
        }
        audit.append(ControlAuditEntry(operation: "revoke_all", outcome: "revoked", errorCode: reason))
    }

    func reconcileReceipt(
        idempotencyKey: String,
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        grantID: String = "",
        requestFingerprint: String = "",
        authenticatedPeerPID: Int32 = 0
    ) -> String {
        let normalizedPrincipal = principalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ControlGrant.defaultPrincipalID
            : principalID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRun = runID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ControlGrant.defaultRunID
            : runID.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalizedGrant = grantID.trimmingCharacters(in: .whitespacesAndNewlines)
        // Non-human principals MUST supply their capability `grantID` to reconcile receipts.
        if normalizedPrincipal != ControlGrant.defaultPrincipalID && normalizedGrant.isEmpty {
            return encodeCodable(ControlReceiptReconciliation(
                ok: true,
                status: "not_found",
                principal_id: normalizedPrincipal,
                idempotency_key: idempotencyKey
            ))
        }
        // Grantless legacy `human:local` calls resolve against the active local human grant ID.
        if normalizedPrincipal == ControlGrant.defaultPrincipalID && normalizedGrant.isEmpty,
           let localGrant = sessions.grant(forPrincipalID: ControlGrant.defaultPrincipalID, runID: normalizedRun) {
            normalizedGrant = localGrant.grantID
        }
        let rec = idempotency.reconcile(
            principalID: normalizedPrincipal,
            runID: normalizedRun,
            grantID: normalizedGrant,
            peerPID: authenticatedPeerPID,
            idempotencyKey: idempotencyKey,
            requestFingerprint: requestFingerprint
        )
        return encodeCodable(rec)
    }

    func setSheetOpen(_ open: Bool) {
        sessions.setSheetOpen(open)
        audit.append(ControlAuditEntry(operation: "confirm_sheet", outcome: open ? "opened" : "closed"))
    }

    func pauseGrant(reason: String) {
        sessions.pauseGrant(reason: reason)
        audit.append(ControlAuditEntry(operation: "pause_grant", bundleID: sessions.currentGrant?.bundleID, grantID: sessions.currentGrant?.grantID, outcome: "paused", errorCode: reason))
    }

    func resumeGrant() {
        sessions.resumeGrant()
        audit.append(ControlAuditEntry(operation: "resume_grant", bundleID: sessions.currentGrant?.bundleID, grantID: sessions.currentGrant?.grantID, outcome: "ok"))
    }

    func approveActionOnce(grantID: String, fingerprint: String) -> String {
        let token = sessions.issueSingleUseApproval(grantID: grantID, fingerprint: fingerprint)
        audit.append(ControlAuditEntry(operation: "approve_once", bundleID: sessions.currentGrant?.bundleID, grantID: grantID, outcome: "ok"))
        return encodeJSON(["ok": true, "confirmation_token": token])
    }

    func mintGrant(_ request: MintGrantRequest) -> String {
        let mode = ControlGrantMode(rawValue: request.mode) ?? .safe
        let tierCeiling = request.tier_ceiling.flatMap(ControlCapabilityTier.init(rawValue:))
        do {
            let grant = try sessions.mintGrant(
                grantID: request.grant_id,
                principalID: request.principal_id ?? ControlGrant.defaultPrincipalID,
                runID: request.run_id ?? ControlGrant.defaultRunID,
                bundleID: request.bundle_id,
                allowedBundleIDs: request.allowed_bundle_ids.map(Set.init),
                allowedRoots: request.allowed_roots ?? [],
                appName: request.app_name,
                mode: mode,
                tierCeiling: tierCeiling,
                maxOpsPerMinute: request.max_ops_per_minute ?? ControlGrant.defaultMaxOpsPerMinute,
                idleTTLSeconds: request.idle_ttl_s
            )
            audit.append(ControlAuditEntry(
                operation: "mint_grant",
                bundleID: grant.bundleID,
                grantID: grant.grantID,
                principalID: grant.principalID,
                runID: grant.runID,
                outcome: "ok"
            ))
            return encodeJSON([
                "ok": true,
                "grant_id": grant.grantID,
                "principal_id": grant.principalID,
                "run_id": grant.runID,
                "bundle_id": grant.bundleID,
                "app_name": grant.appName,
                "mode": grant.mode.rawValue,
                "tier_ceiling": grant.tierCeiling.rawValue,
                "max_ops_per_minute": grant.maxOpsPerMinute,
                "expires_in_s": Int(grant.expiresInSeconds()),
                "grant_ledger_hash": sessions.grantLedgerHash(),
            ])
        } catch let err as ControlErrorCode {
            audit.append(ControlAuditEntry(
                operation: "mint_grant",
                bundleID: request.bundle_id,
                principalID: request.principal_id,
                runID: request.run_id,
                outcome: "denied",
                errorCode: err.rawValue
            ))
            return encodeError(err)
        } catch {
            return encodeJSON(["ok": false, "error": error.localizedDescription])
        }
    }

    func statusJSON(includeBearerGrantIDs: Bool = false) -> String {
        let tcc = AXIsProcessTrusted()
        let secure = IsSecureEventInputEnabled()
        let locked = lock.withLock { isScreenLocked }
        let snapGen = lock.withLock { snapshotGeneration }
        let front = NSWorkspace.shared.frontmostApplication
        let frontBundle = ControlDenylist.isHardDenied(bundleID: front?.bundleIdentifier, appName: front?.localizedName)
            ? "[REDACTED]"
            : front?.bundleIdentifier
        let grant = sessions.currentGrant
        var payload: [String: Any] = [
            "ok": true,
            "tcc_trusted": tcc,
            "secure_input": secure,
            "locked": locked,
            "active_grants_count": sessions.activeGrantCount,
            "grant_ledger_hash": sessions.grantLedgerHash(),
            "world_digest": ConstitutionEpoch.computeWorldDigest(
                frontmostBundleID: frontBundle,
                locked: locked,
                secureInput: secure,
                tccTrusted: tcc,
                snapshotGeneration: snapGen
            ),
        ]
        if let holder = foregroundLease.currentHolder {
            payload["foreground_holder"] = [
                "principal_id": holder.principalID,
                "run_id": holder.runID,
                "operation": holder.operation.rawValue,
            ]
        }
        let allGrants = sessions.activeGrants
        let leases: [[String: Any]] = allGrants.map { g in
            let exposedGrantID = includeBearerGrantIDs ? g.grantID : VisorGrantLease.redactedGrantID(g.grantID)
            var row: [String: Any] = [
                "grant_id": exposedGrantID,
                "principal_id": g.principalID,
                "run_id": g.runID,
                "bundle_id": g.bundleID,
                "app_name": g.appName,
                "mode": g.mode.rawValue,
                "tier_ceiling": g.tierCeiling.rawValue,
                "expires_in_s": Int(g.expiresInSeconds()),
            ]
            if let paused = g.pausedReason { row["paused_reason"] = paused }
            return row
        }
        payload["active_leases"] = leases
        if let grant {
            let exposedGrantID = includeBearerGrantIDs ? grant.grantID : VisorGrantLease.redactedGrantID(grant.grantID)
            payload["grant"] = [
                "grant_id": exposedGrantID,
                "principal_id": grant.principalID,
                "run_id": grant.runID,
                "bundle_id": grant.bundleID,
                "app_name": grant.appName,
                "mode": grant.mode.rawValue,
                "tier_ceiling": grant.tierCeiling.rawValue,
                "expires_in_s": Int(grant.expiresInSeconds()),
                "paused_reason": grant.pausedReason as Any,
            ]
        }
        return encodeJSON(payload)
    }

    func execute(_ request: ControlRPCRequest, authenticatedPeerPID: Int32 = 0) -> String {
        let tcc = AXIsProcessTrusted()
        let secure = IsSecureEventInputEnabled()
        let locked = lock.withLock { isScreenLocked }
        let front = NSWorkspace.shared.frontmostApplication
        // Resolve Perglasses's own live PID inside the broker rather than trusting caller-supplied `perglasses_pid`.
        let livePerglassesPID = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier?.caseInsensitiveCompare("com.perglasses.app.macOS") == .orderedSame
        }?.processIdentifier
        let perglassesPID = livePerglassesPID ?? request.perglasses_pid ?? -1

        let operation: ControlOperation
        switch request.tool {
        case "os_overview": operation = .osOverview
        case "app_control": operation = .appControl
        case "window_manage": operation = .windowManage
        case "ui_snapshot": operation = .uiSnapshot
        case "ui_act":
            switch request.action {
            case "focus": operation = .uiActFocus
            case "scroll_to_visible": operation = .uiActScroll
            case "press": operation = .uiActPress
            case "set_value": operation = .uiActSetValue
            case "menu_invoke": operation = .uiActMenuInvoke
            default:
                return encodeJSON(["ok": false, "error": "Unsupported ui_act action '\(request.action ?? "")'"])
            }
        default:
            return encodeJSON(["ok": false, "error": "Unknown control tool '\(request.tool)'"])
        }

        let idempotencyKey = (request.idempotency_key?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }

        // Resolve candidate grant strictly by capability `grant_id` or `.humanLocal` fallback.
        let candidateGrant: ControlGrant?
        if let gid = request.grant_id?.trimmingCharacters(in: .whitespacesAndNewlines), !gid.isEmpty {
            candidateGrant = sessions.grant(forGrantID: gid)
        } else if request.principal_id == nil || request.principal_id?.trimmingCharacters(in: .whitespacesAndNewlines) == ControlGrant.defaultPrincipalID {
            candidateGrant = sessions.grant(forPrincipalID: ControlGrant.defaultPrincipalID, runID: request.run_id ?? ControlGrant.defaultRunID)
        } else {
            candidateGrant = nil
        }

        let explicitBundle = (request.bundle_id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let initialTargetBundleID = explicitBundle ?? candidateGrant?.bundleID
        let initialTargetApp = initialTargetBundleID.flatMap { bid in
            NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier?.caseInsensitiveCompare(bid) == .orderedSame }
        }
        if let targetPID = initialTargetApp?.processIdentifier, targetPID == getpid() {
            return encodeError(.selfTargetForbidden)
        }

        var beganIdempotent = false
        var ledgerPrincipal = ControlGrant.defaultPrincipalID
        var ledgerRun = ControlGrant.defaultRunID
        var ledgerGrantID = ""
        var ledgerFingerprint = ""

        do {
            // 1. Validate caller authority BEFORE inspecting or writing the IdempotencyLedger or acquiring the foreground lease.
            // Mutating operations defer rate-budget consumption until re-validated inside the exclusive ForegroundControlLease.
            let initialGrant = try sessions.validate(
                grantID: request.grant_id,
                principalID: request.principal_id,
                runID: request.run_id,
                operation: operation,
                targetBundleID: initialTargetBundleID,
                targetAppName: initialTargetApp?.localizedName,
                targetPID: initialTargetApp?.processIdentifier,
                perglassesPID: perglassesPID,
                frontmostBundleID: front?.bundleIdentifier,
                isLocked: locked,
                isSecureInput: secure,
                tccTrusted: tcc,
                sheetOpen: sessions.isSheetOpen,
                consumeRateBudget: !operation.requiresForegroundLease
            )

            let effectiveBundleID = explicitBundle ?? initialGrant.bundleID
            ledgerPrincipal = initialGrant.principalID
            ledgerRun = initialGrant.runID
            ledgerGrantID = initialGrant.grantID
            // Hash wire request parameters identically to `ReconcilingControlClient` (never diverges when `bundle_id` is omitted).
            ledgerFingerprint = request.canonicalRequestFingerprint()

            // 2. Idempotency deduplication bound to verified `(principalID, runID, grantID, peerPID, idempotencyKey)` + request fingerprint.
            if operation.isMutating, let idempotencyKey {
                switch idempotency.begin(
                    principalID: ledgerPrincipal,
                    runID: ledgerRun,
                    grantID: ledgerGrantID,
                    peerPID: authenticatedPeerPID,
                    idempotencyKey: idempotencyKey,
                    requestFingerprint: ledgerFingerprint
                ) {
                case let .alreadyCompleted(replyJSON, _):
                    return replyJSON
                case .inFlight:
                    return encodeError(.inFlight)
                case .conflict:
                    return encodeError(.idempotencyConflict)
                case .proceed:
                    beganIdempotent = true
                }
            }

            let runBrowserOriginGuard: (ControlGrant, String, NSRunningApplication?) -> String? = { grant, bundleID, app in
                if operation != .osOverview && operation != .appControl,
                   ControlConfirmationPolicy.isBrowser(bundleID: bundleID),
                   let app,
                   let host = self.currentBrowserHost(for: app),
                   self.sessions.observeBrowserHost(host, grantID: grant.grantID, bundleID: bundleID) {
                    if beganIdempotent, let idempotencyKey {
                        self.idempotency.abandonIfInFlight(
                            principalID: ledgerPrincipal,
                            runID: ledgerRun,
                            grantID: ledgerGrantID,
                            peerPID: authenticatedPeerPID,
                            idempotencyKey: idempotencyKey
                        )
                        beganIdempotent = false
                    }
                    self.audit.append(ControlAuditEntry(
                        operation: operation.rawValue,
                        bundleID: bundleID,
                        grantID: grant.grantID,
                        principalID: grant.principalID,
                        runID: grant.runID,
                        idempotencyKey: idempotencyKey,
                        outcome: "paused",
                        errorCode: ControlErrorCode.browserOriginChanged.rawValue
                    ))
                    return self.encodeError(.browserOriginChanged)
                }
                return nil
            }

            let result: String
            var finalGrant = initialGrant
            if operation.requiresForegroundLease {
                result = try foregroundLease.withExclusiveLease(
                    principalID: initialGrant.principalID,
                    runID: initialGrant.runID,
                    operation: operation,
                    timeoutSeconds: 2.0
                ) {
                    // Re-read live system state and RE-VALIDATE the grant inside the exclusive lease so a queued
                    // mutation can NEVER run after revoke, pause, lock, or frontmost-app change!
                    let liveTCC = AXIsProcessTrusted()
                    let liveSecure = IsSecureEventInputEnabled()
                    let liveLocked = self.lock.withLock { self.isScreenLocked }
                    let liveFront = NSWorkspace.shared.frontmostApplication
                    let liveApp = NSWorkspace.shared.runningApplications.first {
                        $0.bundleIdentifier?.caseInsensitiveCompare(effectiveBundleID) == .orderedSame
                    }
                    if let livePID = liveApp?.processIdentifier, livePID == getpid() {
                        throw ControlErrorCode.selfTargetForbidden
                    }
                    let liveGrant = try self.sessions.validate(
                        grantID: initialGrant.grantID,
                        principalID: initialGrant.principalID,
                        runID: initialGrant.runID,
                        operation: operation,
                        targetBundleID: effectiveBundleID,
                        targetAppName: liveApp?.localizedName,
                        targetPID: liveApp?.processIdentifier,
                        perglassesPID: perglassesPID,
                        frontmostBundleID: liveFront?.bundleIdentifier,
                        isLocked: liveLocked,
                        isSecureInput: liveSecure,
                        tccTrusted: liveTCC,
                        sheetOpen: self.sessions.isSheetOpen,
                        consumeRateBudget: true
                    )
                    finalGrant = liveGrant
                    if let originErr = runBrowserOriginGuard(liveGrant, effectiveBundleID, liveApp) {
                        return originErr
                    }
                    let effectiveAppName = liveApp?.localizedName ?? liveGrant.appName
                    switch operation {
                    case .appControl:
                        return self.performAppControl(
                            action: request.action ?? "activate",
                            grant: liveGrant,
                            bundleID: effectiveBundleID,
                            app: liveApp
                        )
                    case .windowManage:
                        return self.performWindowManage(request: request, grant: liveGrant, app: liveApp)
                    case .uiActFocus, .uiActScroll:
                        return self.performSafeUIAct(
                            request: request,
                            grant: liveGrant,
                            effectiveBundleID: effectiveBundleID,
                            operation: operation
                        )
                    case .uiActPress, .uiActSetValue, .uiActMenuInvoke:
                        return self.performInteractiveUIAct(
                            request: request,
                            grant: liveGrant,
                            effectiveBundleID: effectiveBundleID,
                            effectiveAppName: effectiveAppName,
                            operation: operation,
                            app: liveApp
                        )
                    default:
                        return self.encodeError(.modeInsufficient)
                    }
                }
            } else {
                // Read-only Observe (`os_overview`, `ui_snapshot`) runs concurrently without foreground lock contention.
                if let originErr = runBrowserOriginGuard(initialGrant, effectiveBundleID, initialTargetApp) {
                    return originErr
                }
                switch operation {
                case .osOverview:
                    result = buildOSOverview(grant: initialGrant, locked: locked, secure: secure, tcc: tcc, front: front)
                case .uiSnapshot:
                    result = buildUISnapshot(bundleID: effectiveBundleID, grantID: initialGrant.grantID, app: initialTargetApp)
                default:
                    result = encodeError(.modeInsufficient)
                }
            }

            if beganIdempotent, let idempotencyKey {
                idempotency.commit(
                    principalID: ledgerPrincipal,
                    runID: ledgerRun,
                    grantID: ledgerGrantID,
                    peerPID: authenticatedPeerPID,
                    idempotencyKey: idempotencyKey,
                    requestFingerprint: ledgerFingerprint,
                    replyJSON: result
                )
            }

            let succeeded = !result.contains("\"ok\":false")
            audit.append(ControlAuditEntry(
                operation: operation.rawValue,
                bundleID: effectiveBundleID,
                grantID: finalGrant.grantID,
                principalID: finalGrant.principalID,
                runID: finalGrant.runID,
                idempotencyKey: idempotencyKey,
                outcome: succeeded ? "ok" : "failed"
            ))
            return result
        } catch let err as ControlErrorCode {
            if beganIdempotent, let idempotencyKey {
                idempotency.abandonIfInFlight(
                    principalID: ledgerPrincipal,
                    runID: ledgerRun,
                    grantID: ledgerGrantID,
                    peerPID: authenticatedPeerPID,
                    idempotencyKey: idempotencyKey
                )
            }
            audit.append(ControlAuditEntry(
                operation: operation.rawValue,
                bundleID: initialTargetBundleID,
                grantID: request.grant_id,
                principalID: request.principal_id,
                runID: request.run_id,
                idempotencyKey: idempotencyKey,
                outcome: "denied",
                errorCode: err.rawValue
            ))
            return encodeError(err)
        } catch {
            if beganIdempotent, let idempotencyKey {
                idempotency.abandonIfInFlight(
                    principalID: ledgerPrincipal,
                    runID: ledgerRun,
                    grantID: ledgerGrantID,
                    peerPID: authenticatedPeerPID,
                    idempotencyKey: idempotencyKey
                )
            }
            return encodeJSON(["ok": false, "error": error.localizedDescription])
        }
    }

    // MARK: - 1. os_overview

    private func buildOSOverview(
        grant: ControlGrant,
        locked: Bool,
        secure: Bool,
        tcc: Bool,
        front: NSRunningApplication?
    ) -> String {
        let frontBundle: String?
        if ControlDenylist.isHardDenied(bundleID: front?.bundleIdentifier, appName: front?.localizedName) {
            frontBundle = "[REDACTED]"
        } else {
            frontBundle = front?.bundleIdentifier
        }

        var windows: [WindowSummary] = []
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        if let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] {
            let appsByPID = Dictionary(
                uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
            )
            for info in infoList {
                let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                guard layer == 0 else { continue }
                let pid = (info[kCGWindowOwnerPID as String] as? Int32) ?? 0
                let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
                let bundleID = appsByPID[pid]?.bundleIdentifier ?? ""
                let isDenied = ControlDenylist.isHardDenied(bundleID: bundleID, appName: ownerName)
                let windowID = (info[kCGWindowNumber as String] as? Int) ?? 0
                let rawTitle = (info[kCGWindowName as String] as? String) ?? ""
                let boundsDict = (info[kCGWindowBounds as String] as? [String: Any]) ?? [:]
                let x = (boundsDict["X"] as? Double) ?? 0
                let y = (boundsDict["Y"] as? Double) ?? 0
                let w = (boundsDict["Width"] as? Double) ?? 0
                let h = (boundsDict["Height"] as? Double) ?? 0
                guard w >= 40, h >= 40 else { continue }
                let displayID = Self.displayID(for: CGRect(x: x, y: y, width: w, height: h))
                let screenFrame = Self.screenFrame(for: displayID)
                let isFullscreen = screenFrame.map { abs(w - $0.width) < 4 && abs(h - $0.height) < 4 } ?? false

                windows.append(WindowSummary(
                    window_id: windowID,
                    bundle_id: isDenied ? "[REDACTED]" : bundleID,
                    app_name: isDenied ? "[REDACTED]" : ownerName,
                    title: isDenied ? "[REDACTED]" : rawTitle,
                    display_id: displayID,
                    space_id: 0,
                    is_on_screen: true,
                    is_fullscreen: isFullscreen,
                    bounds: ControlRect(x: x, y: y, width: w, height: h)
                ))
            }
        }

        let resp = OSOverviewResponse(
            locked: locked,
            secure_input: secure,
            tcc_trusted: tcc,
            frontmost_bundle_id: frontBundle,
            granted_bundle_id: grant.bundleID,
            grant_id: grant.grantID,
            grant_mode: grant.mode.rawValue,
            grant_expires_in_s: Int(grant.expiresInSeconds()),
            windows: windows
        )
        return encodeCodable(resp)
    }

    // MARK: - 2. app_control

    private func performAppControl(action: String, grant: ControlGrant, bundleID: String, app: NSRunningApplication?) -> String {
        guard canMutate(grantID: grant.grantID, allowAppSwitched: true) else {
            return encodeError(.noActiveGrant)
        }
        switch action {
        case "activate":
            guard let app else { return encodeJSON(["ok": false, "error": "App \(bundleID) is not running"]) }
            let activated = awaitFocusBarrier(for: app, timeoutSeconds: 0.5) {
                app.activate(options: [.activateAllWindows])
            }
            if activated {
                return encodeJSON(["ok": true, "action": "activate", "bundle_id": bundleID])
            }
            return encodeJSON(["ok": true, "action": "activate", "bundle_id": bundleID, "note": "activation_pending"])
        case "hide":
            guard let app else { return encodeJSON(["ok": false, "error": "App \(bundleID) is not running"]) }
            app.hide()
            return encodeJSON(["ok": true, "action": "hide", "bundle_id": bundleID])
        case "quit":
            guard let app else { return encodeJSON(["ok": false, "error": "App \(bundleID) is not running"]) }
            app.terminate()
            return encodeJSON(["ok": true, "action": "quit", "bundle_id": bundleID])
        case "launch":
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: config)
                return encodeJSON(["ok": true, "action": "launch", "bundle_id": bundleID])
            }
            return encodeJSON(["ok": false, "error": "Application \(bundleID) not found"])
        default:
            return encodeJSON(["ok": false, "error": "Unsupported app_control action '\(action)'"])
        }
    }

    // MARK: - 3. window_manage

    private func performWindowManage(request: ControlRPCRequest, grant: ControlGrant, app: NSRunningApplication?) -> String {
        guard let app else { return encodeJSON(["ok": false, "error": "Target app is not running"]) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.nodeTimeoutSeconds)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let focusedRef else {
            return encodeError(.offScreenWindow)
        }
        // Re-validate grant + pause + sheet lockout right before issuing any AX mutation.
        guard canMutate(grantID: grant.grantID) else {
            return encodeError(.noActiveGrant)
        }
        let win = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(win, Self.nodeTimeoutSeconds)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let full = screen?.frame ?? visible
        // Convert Cocoa bottom-left visibleFrame into AX top-left coordinates.
        let axTopY = full.maxY - visible.maxY
        let action = request.action ?? "raise"

        switch action {
        case "raise":
            let err = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            return err == .success ? encodeJSON(["ok": true, "action": "raise"]) : encodeError(.outcomeUnknown)
        case "minimize":
            let err = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            return err == .success ? encodeJSON(["ok": true, "action": "minimize"]) : encodeError(.outcomeUnknown)
        case "move":
            var pt = CGPoint(
                x: max(visible.minX, min(request.x ?? visible.minX, visible.maxX - 100)),
                y: max(axTopY, min(request.y ?? axTopY, axTopY + visible.height - 100))
            )
            if let val = AXValueCreate(.cgPoint, &pt) {
                let err = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, val)
                if err != .success { return encodeError(.outcomeUnknown) }
            }
            return encodeJSON(["ok": true, "action": "move", "x": pt.x, "y": pt.y])
        case "resize":
            var sz = CGSize(
                width: max(200, min(request.width ?? visible.width, visible.width)),
                height: max(200, min(request.height ?? visible.height, visible.height))
            )
            if let val = AXValueCreate(.cgSize, &sz) {
                let err = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, val)
                if err != .success { return encodeError(.outcomeUnknown) }
            }
            return encodeJSON(["ok": true, "action": "resize", "width": sz.width, "height": sz.height])
        case "tile":
            let halfW = visible.width / 2
            var pt: CGPoint
            var sz: CGSize
            switch request.tile ?? "left" {
            case "right":
                pt = CGPoint(x: visible.minX + halfW, y: axTopY)
                sz = CGSize(width: halfW, height: visible.height)
            case "full":
                pt = CGPoint(x: visible.minX, y: axTopY)
                sz = CGSize(width: visible.width, height: visible.height)
            default:
                pt = CGPoint(x: visible.minX, y: axTopY)
                sz = CGSize(width: halfW, height: visible.height)
            }
            if let pVal = AXValueCreate(.cgPoint, &pt) {
                let err = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, pVal)
                if err != .success { return encodeError(.outcomeUnknown) }
            }
            // Re-verify grant is still active before issuing the second AX write in tile.
            guard canMutate(grantID: grant.grantID) else {
                return encodeError(.noActiveGrant)
            }
            if let sVal = AXValueCreate(.cgSize, &sz) {
                let err = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sVal)
                if err != .success { return encodeError(.outcomeUnknown) }
            }
            return encodeJSON(["ok": true, "action": "tile", "tile": request.tile ?? "left"])
        default:
            return encodeJSON(["ok": false, "error": "Unsupported window_manage action '\(action)'"])
        }
    }

    // MARK: - 4. ui_snapshot (Bounded AX Walker)

    private func buildUISnapshot(bundleID: String, grantID: String, app: NSRunningApplication?) -> String {
        guard let app else { return encodeJSON(["ok": false, "error": "Target app is not running"]) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.nodeTimeoutSeconds)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
              let focusedRef else {
            return encodeError(.offScreenWindow)
        }
        let rootWin = focusedRef as! AXUIElement

        var nodes: [UINode] = []
        var elementsByID: [String: AXUIElement] = [:]
        var visitedCount = 0
        var byteBudget = 256 // Reserve JSON envelope overhead
        var partial = false

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= Self.maxDepth else { partial = true; return }
            guard visitedCount < Self.maxNodes else { partial = true; return }
            guard byteBudget < Self.maxBytes else { partial = true; return }
            visitedCount += 1

            AXUIElementSetMessagingTimeout(element, Self.nodeTimeoutSeconds)
            let role = axString(element, kAXRoleAttribute as CFString) ?? "AXUnknown"
            let subrole = axString(element, kAXSubroleAttribute as CFString)
            let isSecureField = (role == "AXSecureTextField") || (subrole == "AXSecureTextField")
            // Check secure field BEFORE reading title/description/value!
            let title: String? = isSecureField ? "[REDACTED]" : axString(element, kAXTitleAttribute as CFString)
            let label: String? = isSecureField ? "[REDACTED]" : axString(element, kAXDescriptionAttribute as CFString)
            let rawValue: String? = isSecureField ? "[REDACTED]" : axString(element, kAXValueAttribute as CFString).map { String($0.prefix(120)) }
            let enabled = axBool(element, kAXEnabledAttribute as CFString) ?? true
            let focused = axBool(element, kAXFocusedAttribute as CFString) ?? false
            let frame = axFrame(element)

            let nodeID = "n\(nodes.count + 1)"
            let node = UINode(
                node_id: nodeID,
                role: isSecureField ? "AXSecureTextField" : role,
                title: title,
                label: label,
                value: rawValue,
                enabled: enabled,
                focused: focused,
                frame: frame,
                depth: depth
            )
            let encodedNodeBytes = (try? JSONEncoder().encode(node).count) ?? 256
            if byteBudget + encodedNodeBytes + 2 > Self.maxBytes {
                partial = true
                return
            }
            byteBudget += encodedNodeBytes + 2
            nodes.append(node)
            elementsByID[nodeID] = element

            var childrenRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef)
            if err == .cannotComplete {
                partial = true
                return
            }
            if let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if visitedCount >= Self.maxNodes || byteBudget >= Self.maxBytes {
                        partial = true
                        break
                    }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(rootWin, depth: 0)

        let snapID = UUID().uuidString
        let gen: Int = lock.withLock {
            snapshotGeneration += 1
            lastSnapshotID = snapID
            lastSnapshotGrantID = grantID
            lastSnapshotElements = elementsByID
            lastSnapshotBundleID = bundleID
            return snapshotGeneration
        }

        let resp = UISnapshotResponse(
            snapshot_id: snapID,
            generation: gen,
            bundle_id: bundleID,
            partial: partial,
            byte_size: byteBudget,
            nodes: nodes
        )
        return encodeCodable(resp)
    }

    // MARK: - 5. ui_act (Safe Control: focus | scroll_to_visible)

    private func performSafeUIAct(
        request: ControlRPCRequest,
        grant: ControlGrant,
        effectiveBundleID: String,
        operation: ControlOperation
    ) -> String {
        guard let snapID = request.snapshot_id, let reqGen = request.generation, let nodeID = request.node_id else {
            return encodeJSON(["ok": false, "error": "ui_act requires snapshot_id, generation, and node_id"])
        }
        let element: AXUIElement? = lock.withLock {
            guard lastSnapshotID == snapID,
                  lastSnapshotGrantID == grant.grantID,
                  snapshotGeneration == reqGen,
                  lastSnapshotBundleID?.caseInsensitiveCompare(effectiveBundleID) == .orderedSame else {
                return nil
            }
            return lastSnapshotElements[nodeID]
        }
        guard let element else { return encodeError(.staleSnapshot) }
        guard canMutate(grantID: grant.grantID, snapshotID: snapID, generation: reqGen) else {
            return encodeError(.grantPaused)
        }
        AXUIElementSetMessagingTimeout(element, Self.nodeTimeoutSeconds)

        switch operation {
        case .uiActFocus:
            let err = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if err == .success {
                return encodeJSON(["ok": true, "action": "focus", "node_id": nodeID])
            }
            return encodeError(.outcomeUnknown)
        case .uiActScroll:
            let err = AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
            if err == .success {
                return encodeJSON(["ok": true, "action": "scroll_to_visible", "node_id": nodeID])
            }
            return encodeError(.outcomeUnknown)
        default:
            return encodeError(.modeInsufficient)
        }
    }

    // MARK: - 6. ui_act (Interactive Control: press | set_value | menu_invoke)

    private func performInteractiveUIAct(
        request: ControlRPCRequest,
        grant: ControlGrant,
        effectiveBundleID: String,
        effectiveAppName: String,
        operation: ControlOperation,
        app: NSRunningApplication?
    ) -> String {
        guard grant.mode == .interactive else { return encodeError(.modeInsufficient) }
        guard !sessions.isSheetOpen else { return encodeError(.confirmationSheetOpen) }
        guard !IsSecureEventInputEnabled() else { return encodeError(.secureInputActive) }

        switch operation {
        case .uiActPress:
            guard let element = resolveSnapshotElement(request: request, grant: grant, effectiveBundleID: effectiveBundleID) else {
                return encodeError(.staleSnapshot)
            }
            guard !isSecureElement(element) else { return encodeError(.secureFieldForbidden) }
            let title = axString(element, kAXTitleAttribute as CFString)
            let label = axString(element, kAXDescriptionAttribute as CFString)
            if let reason = ControlConfirmationPolicy.requiresConfirmation(bundleID: effectiveBundleID, title: title, label: label) {
                let fp = "press:\(effectiveBundleID.lowercased()):\(request.snapshot_id ?? ""):\(request.node_id ?? "")"
                if !sessions.consumeSingleUseApproval(token: request.confirmation_token, grantID: grant.grantID, fingerprint: fp) {
                    let targetLabel = title ?? label ?? request.node_id ?? "control"
                    let summary = "Press \"\(targetLabel)\" in \(effectiveAppName)"
                    notifyConfirmationRequired(ControlConfirmationRequest(
                        grantID: grant.grantID,
                        appName: effectiveAppName,
                        bundleID: effectiveBundleID,
                        actionSummary: summary,
                        reason: reason,
                        fingerprint: fp
                    ))
                    return encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.confirmationRequired.rawValue,
                        "confirmation_reason": reason.rawValue,
                        "fingerprint": fp,
                        "summary": summary,
                    ])
                }
            }
            guard canMutate(grantID: grant.grantID, snapshotID: request.snapshot_id, generation: request.generation) else {
                return encodeError(.staleSnapshot)
            }
            AXUIElementSetMessagingTimeout(element, Self.nodeTimeoutSeconds)
            let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
            if err == .success {
                return encodeJSON(["ok": true, "action": "press", "node_id": request.node_id ?? ""])
            }
            return encodeError(.outcomeUnknown)

        case .uiActSetValue:
            guard let newValue = request.value else {
                return encodeJSON(["ok": false, "error": "set_value requires value"])
            }
            guard let element = resolveSnapshotElement(request: request, grant: grant, effectiveBundleID: effectiveBundleID) else {
                return encodeError(.staleSnapshot)
            }
            // Fail closed on AXSecureTextField & Secure Input BEFORE touching the element.
            guard !isSecureElement(element) else { return encodeError(.secureFieldForbidden) }
            guard !IsSecureEventInputEnabled() else { return encodeError(.secureInputActive) }
            guard canMutate(grantID: grant.grantID, snapshotID: request.snapshot_id, generation: request.generation) else {
                return encodeError(.staleSnapshot)
            }
            AXUIElementSetMessagingTimeout(element, Self.nodeTimeoutSeconds)
            // Typing goes strictly via AXSetValue (never raw keyboard injection in v1).
            let err = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, newValue as CFString)
            if err == .success {
                // Metadata-only return (never echo typed text into logs).
                return encodeJSON(["ok": true, "action": "set_value", "node_id": request.node_id ?? "", "char_count": newValue.count])
            }
            return encodeError(.outcomeUnknown)

        case .uiActMenuInvoke:
            guard let menuPath = request.menu_path, !menuPath.isEmpty else {
                return encodeJSON(["ok": false, "error": "menu_invoke requires non-empty menu_path"])
            }
            guard let app else { return encodeJSON(["ok": false, "error": "Target app is not running"]) }
            guard let menuItem = findMenuItem(app: app, path: menuPath) else {
                return encodeError(.menuNotFound)
            }
            let title = axString(menuItem, kAXTitleAttribute as CFString)
            let label = axString(menuItem, kAXDescriptionAttribute as CFString)
            if let reason = ControlConfirmationPolicy.requiresConfirmation(bundleID: effectiveBundleID, title: title, label: label, menuPath: menuPath) {
                let fp = "menu:\(effectiveBundleID.lowercased()):\(menuPath.joined(separator: ">"))"
                if !sessions.consumeSingleUseApproval(token: request.confirmation_token, grantID: grant.grantID, fingerprint: fp) {
                    let resolvedLabel = title ?? menuPath.last ?? "Menu Item"
                    let summary = "Invoke menu \"\(resolvedLabel)\" (\(menuPath.joined(separator: " → "))) in \(effectiveAppName)"
                    notifyConfirmationRequired(ControlConfirmationRequest(
                        grantID: grant.grantID,
                        appName: effectiveAppName,
                        bundleID: effectiveBundleID,
                        actionSummary: summary,
                        reason: reason,
                        fingerprint: fp
                    ))
                    return encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.confirmationRequired.rawValue,
                        "confirmation_reason": reason.rawValue,
                        "fingerprint": fp,
                        "summary": summary,
                    ])
                }
            }
            guard canMutate(grantID: grant.grantID) else {
                return encodeError(.grantPaused)
            }
            AXUIElementSetMessagingTimeout(menuItem, Self.nodeTimeoutSeconds)
            let err = AXUIElementPerformAction(menuItem, kAXPressAction as CFString)
            if err == .success {
                return encodeJSON(["ok": true, "action": "menu_invoke", "menu_path": menuPath])
            }
            return encodeError(.outcomeUnknown)

        default:
            return encodeError(.modeInsufficient)
        }
    }

    private func resolveSnapshotElement(request: ControlRPCRequest, grant: ControlGrant, effectiveBundleID: String) -> AXUIElement? {
        guard let snapID = request.snapshot_id, let reqGen = request.generation, let nodeID = request.node_id else {
            return nil
        }
        return lock.withLock {
            guard lastSnapshotID == snapID,
                  lastSnapshotGrantID == grant.grantID,
                  snapshotGeneration == reqGen,
                  lastSnapshotBundleID?.caseInsensitiveCompare(effectiveBundleID) == .orderedSame else {
                return nil
            }
            return lastSnapshotElements[nodeID]
        }
    }

    private func isSecureElement(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, Self.nodeTimeoutSeconds)
        let role = axString(element, kAXRoleAttribute as CFString)
        let subrole = axString(element, kAXSubroleAttribute as CFString)
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    /// Walks `kAXMenuBarAttribute` using fuzzy matching (`…`/`...` + `AXIdentifier`).
    private func findMenuItem(app: NSRunningApplication, path: [String]) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.nodeTimeoutSeconds)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else { return nil }
        var current: AXUIElement = menuBarRef as! AXUIElement

        for segment in path {
            guard let match = findMenuChild(in: current, query: segment) else { return nil }
            current = match
        }
        return current
    }

    /// Atomic pre-mutation check: verifies active grant, unpaused (no physical takeover / origin change),
    /// no open confirmation sheet, and (when provided) non-superseded snapshot_id + generation.
    private func canMutate(
        grantID: String,
        snapshotID: String? = nil,
        generation: Int? = nil,
        allowAppSwitched: Bool = false
    ) -> Bool {
        guard let current = sessions.grant(forGrantID: grantID),
              !sessions.isSheetOpen else {
            return false
        }
        if let paused = current.pausedReason {
            guard allowAppSwitched && paused == "app_switched" else { return false }
        }
        if let snapshotID, let generation {
            return lock.withLock {
                lastSnapshotID == snapshotID && lastSnapshotGrantID == grantID && snapshotGeneration == generation
            }
        }
        return true
    }

    private func notifyConfirmationRequired(_ req: ControlConfirmationRequest) {
        guard let data = try? JSONEncoder().encode(req),
              let json = String(data: data, encoding: .utf8) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.perglasses.app.control.confirmRequired"),
            object: json,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func findMenuChild(in container: AXUIElement, query: String) -> AXUIElement? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        let normQuery = ControlMenuMatcher.normalize(query)
        var prefixCandidate: AXUIElement?
        for child in children {
            AXUIElementSetMessagingTimeout(child, Self.nodeTimeoutSeconds)
            let role = axString(child, kAXRoleAttribute as CFString)
            // Descend transparently through AXMenu containers into AXMenuItem / AXMenuBarItem children.
            if role == "AXMenu" {
                if let nested = findMenuChild(in: child, query: query) {
                    return nested
                }
                continue
            }
            let title = axString(child, kAXTitleAttribute as CFString)
            let identifier = axString(child, "AXIdentifier" as CFString)
            // Pass 1: exact normalized title or AXIdentifier match always wins over prefix matches.
            if let id = identifier, ControlMenuMatcher.normalize(id) == normQuery {
                return child
            }
            if let title, ControlMenuMatcher.normalize(title) == normQuery {
                return child
            }
            if prefixCandidate == nil, ControlMenuMatcher.matches(candidateTitle: title, candidateIdentifier: identifier, query: query) {
                prefixCandidate = child
            }
        }
        return prefixCandidate
    }

    /// Reads the active browser window's URL host via `AXDocument` / `AXURL` for origin-change protection.
    private func currentBrowserHost(for app: NSRunningApplication) -> String? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.nodeTimeoutSeconds)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef else { return nil }
        let win = winRef as! AXUIElement
        AXUIElementSetMessagingTimeout(win, Self.nodeTimeoutSeconds)
        if let doc = axString(win, kAXDocumentAttribute as CFString),
           let host = ControlConfirmationPolicy.extractHost(from: doc) {
            return host
        }
        return nil
    }

    /// Awaits `kAXApplicationActivatedNotification` / `kAXFocusedWindowChangedNotification` via `AXObserver` (500 ms cap).
    private func awaitFocusBarrier(for app: NSRunningApplication, timeoutSeconds: TimeInterval, trigger: () -> Void) -> Bool {
        final class BarrierBox { var arrived = false }
        let box = BarrierBox()
        let boxPtr = Unmanaged.passUnretained(box).toOpaque()
        var observer: AXObserver?
        let cb: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<BarrierBox>.fromOpaque(refcon).takeUnretainedValue().arrived = true
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if AXObserverCreate(app.processIdentifier, cb, &observer) == .success, let observer {
            AXObserverAddNotification(observer, axApp, kAXApplicationActivatedNotification as CFString, boxPtr)
            AXObserverAddNotification(observer, axApp, kAXFocusedWindowChangedNotification as CFString, boxPtr)
            let src = AXObserverGetRunLoopSource(observer)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .defaultMode)
            trigger()
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                    box.arrived = true
                    break
                }
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            let isFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .defaultMode)
            AXObserverRemoveNotification(observer, axApp, kAXApplicationActivatedNotification as CFString)
            AXObserverRemoveNotification(observer, axApp, kAXFocusedWindowChangedNotification as CFString)
            return isFrontmost
        }
        trigger()
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    // MARK: - AX Helpers

    private func axString(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return val as? String
    }

    private func axBool(_ el: AXUIElement, _ attr: CFString) -> Bool? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return (val as? NSNumber)?.boolValue
    }

    private func axFrame(_ el: AXUIElement) -> ControlRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else { return nil }
        return ControlRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height)
    }

    private static func displayID(for rect: CGRect) -> UInt32 {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        for screen in NSScreen.screens {
            if screen.frame.contains(center),
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return num.uint32Value
            }
        }
        return CGMainDisplayID()
    }

    private static func screenFrame(for displayID: UInt32) -> CGRect? {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               num.uint32Value == displayID {
                return screen.frame
            }
        }
        return nil
    }

    // MARK: - JSON Helpers

    private func encodeError(_ code: ControlErrorCode) -> String {
        encodeJSON(["ok": false, "error_code": code.rawValue])
    }

    private func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return str
    }

    private func encodeCodable<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return str
    }
}
