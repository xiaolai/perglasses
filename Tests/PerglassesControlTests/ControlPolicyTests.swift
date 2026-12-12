import Foundation
import Testing
@testable import PerglassesControl

@Suite struct ControlPolicyTests {
    @Test func denylistBlocksVaultsAndSelfTargeting() throws {
        let mgr = ControlSessionManager()
        for (bid, name) in [
            ("com.lixiaolai.claviger.macOS", "Claviger"),
            ("com.apple.keychainaccess", "Keychain Access"),
            ("com.apple.Passwords", "Passwords"),
            ("com.apple.SecurityAgent", "SecurityAgent"),
            ("com.perglasses.app.macOS", "Perglasses"),
        ] {
            #expect(throws: ControlErrorCode.denylistedApp) {
                try mgr.mintGrant(bundleID: bid, appName: name, mode: .safe)
            }
        }
        // Shell is blocked for interactive mode
        #expect(throws: ControlErrorCode.denylistedApp) {
            try mgr.mintGrant(bundleID: "com.apple.Terminal", appName: "Terminal", mode: .interactive)
        }
    }

    @Test func safeControlEnforcesGrantTTLModeAndFailClosedInvariants() throws {
        let mgr = ControlSessionManager()
        let t0: Double = 1_800_000_000
        let grant = try mgr.mintGrant(bundleID: "com.apple.finder", appName: "Finder", mode: .safe, idleTTLSeconds: 900, now: t0)

        // Safe operations succeed
        _ = try mgr.validate(
            grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.finder",
            targetPID: 4242, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
            isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 10
        )

        // Interactive mutation refused under Safe Control
        #expect(throws: ControlErrorCode.modeInsufficient) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActPress, targetBundleID: "com.apple.finder",
                targetPID: 4242, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 10
            )
        }

        // Self-target (Perglasses PID) refused
        #expect(throws: ControlErrorCode.selfTargetForbidden) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.finder",
                targetPID: 1000, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 10
            )
        }

        // Wrong app refused
        #expect(throws: ControlErrorCode.wrongTargetApp) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.Safari",
                targetPID: 5555, perglassesPID: 1000, frontmostBundleID: "com.apple.Safari",
                isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 10
            )
        }

        // Secure input refused
        #expect(throws: ControlErrorCode.secureInputActive) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.finder",
                targetPID: 4242, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: false, isSecureInput: true, tccTrusted: true, sheetOpen: false, now: t0 + 10
            )
        }

        // App switch auto-pauses grant
        mgr.handleFrontmostAppChanged(bundleID: "com.apple.Safari")
        #expect(throws: ControlErrorCode.grantPaused) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.finder",
                targetPID: 4242, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 20
            )
        }
        mgr.handleFrontmostAppChanged(bundleID: "com.apple.finder")

        // TTL expiration revokes grant
        #expect(throws: ControlErrorCode.grantExpired) {
            try mgr.validate(
                grantID: grant.grantID, operation: .uiActFocus, targetBundleID: "com.apple.finder",
                targetPID: 4242, perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: false, isSecureInput: false, tccTrusted: true, sheetOpen: false, now: t0 + 950
            )
        }
    }

    @Test func screenLockAndTCCLossFailClosedAndRevokeGrant() throws {
        let mgr = ControlSessionManager()
        let grant = try mgr.mintGrant(bundleID: "com.apple.finder", appName: "Finder", mode: .safe)
        #expect(throws: ControlErrorCode.screenLocked) {
            try mgr.validate(
                grantID: grant.grantID, operation: .osOverview, targetBundleID: "com.apple.finder",
                perglassesPID: 1000, frontmostBundleID: "com.apple.finder",
                isLocked: true, isSecureInput: false, tccTrusted: true, sheetOpen: false
            )
        }
        #expect(mgr.currentGrant == nil)
    }

    @Test func auditLogWritesMetadataOnlyWith0600Permissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesAudit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("control-audit.jsonl")
        let log = ControlAuditLog(fileURL: file)
        log.append(ControlAuditEntry(operation: "mint_grant", bundleID: "com.apple.finder", grantID: "g1", outcome: "ok"))
        log.append(ControlAuditEntry(operation: "revoke_all", outcome: "revoked", errorCode: "kill_switch_hotkey"))

        let recent = log.recent(limit: 10)
        #expect(recent.count == 2)
        #expect(recent[0].operation == "revoke_all")
        #expect(recent[1].operation == "mint_grant")

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test("Interactive Control unlocks press/set_value/menu_invoke while keeping shells denied")
    func interactiveGrantModeAndShellDenial() throws {
        let mgr = ControlSessionManager()
        #expect(throws: ControlErrorCode.denylistedApp) {
            try mgr.mintGrant(bundleID: "com.apple.Terminal", appName: "Terminal", mode: .interactive)
        }
        let grant = try mgr.mintGrant(bundleID: "com.apple.Notes", appName: "Notes", mode: .interactive)
        for op in [ControlOperation.uiActPress, .uiActSetValue, .uiActMenuInvoke] {
            let validated = try mgr.validate(
                grantID: grant.grantID,
                operation: op,
                targetBundleID: "com.apple.Notes",
                targetAppName: "Notes",
                targetPID: 400,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false
            )
            #expect(validated.mode == .interactive)
        }
    }

    @Test("Irreversible verb & System Settings unlock classifier")
    func irreversibleVerbClassifier() {
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.Safari", title: "Send Message", label: nil) == .irreversibleVerb)
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.Safari", title: "Publish Post", label: nil) == .irreversibleVerb)
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.finder", title: nil, label: nil, menuPath: ["File", "Move to Trash"]) == .irreversibleVerb)
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.Safari", title: "Pay Now", label: nil) == .irreversibleVerb)
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.systempreferences", title: "Unlock", label: nil) == .systemSettingsUnlock)
        #expect(ControlConfirmationPolicy.requiresConfirmation(bundleID: "com.apple.Notes", title: "New Note", label: "Create") == nil)
    }

    @Test("Fuzzy menu matcher handles ellipsis variants and AX identifiers")
    func fuzzyMenuMatcher() {
        #expect(ControlMenuMatcher.matches(candidateTitle: "Export as PDF…", candidateIdentifier: nil, query: "Export as PDF..."))
        #expect(ControlMenuMatcher.matches(candidateTitle: "Export as PDF…", candidateIdentifier: nil, query: "Export as PDF"))
        #expect(ControlMenuMatcher.matches(candidateTitle: "Save As…", candidateIdentifier: "AXSaveAsMenuItem", query: "axsaveasmenuitem"))
        #expect(!ControlMenuMatcher.matches(candidateTitle: "Close Window", candidateIdentifier: nil, query: "Delete"))
    }

    @Test("Browser origin change pauses active grant until human resume")
    func browserOriginChangePause() throws {
        let mgr = ControlSessionManager()
        let grant = try mgr.mintGrant(bundleID: "com.apple.Safari", appName: "Safari", mode: .interactive)
        #expect(mgr.observeBrowserHost("github.com") == false)
        #expect(mgr.observeBrowserHost("github.com") == false)
        #expect(mgr.observeBrowserHost("evil.example") == true)
        #expect(throws: ControlErrorCode.browserOriginChanged) {
            try mgr.validate(
                grantID: grant.grantID,
                operation: .uiActPress,
                targetBundleID: "com.apple.Safari",
                targetPID: 401,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Safari",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false
            )
        }
        mgr.resumeGrant()
        let resumed = try mgr.validate(
            grantID: grant.grantID,
            operation: .uiActPress,
            targetBundleID: "com.apple.Safari",
            targetPID: 401,
            perglassesPID: 999,
            frontmostBundleID: "com.apple.Safari",
            isLocked: false,
            isSecureInput: false,
            tccTrusted: true,
            sheetOpen: false
        )
        #expect(resumed.pausedReason == nil)
    }

    @Test("Global modal lockout and physical takeover pause fail closed")
    func modalLockoutAndPhysicalTakeover() throws {
        let mgr = ControlSessionManager()
        let grant = try mgr.mintGrant(bundleID: "com.apple.Notes", appName: "Notes", mode: .interactive)
        mgr.setSheetOpen(true)
        #expect(throws: ControlErrorCode.confirmationSheetOpen) {
            try mgr.validate(
                grantID: grant.grantID,
                operation: .uiActPress,
                targetBundleID: "com.apple.Notes",
                targetPID: 402,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false
            )
        }
        mgr.setSheetOpen(false)
        mgr.pauseGrant(reason: "physical_takeover")
        #expect(throws: ControlErrorCode.physicalTakeoverPaused) {
            try mgr.validate(
                grantID: grant.grantID,
                operation: .appControl,
                targetBundleID: "com.apple.Notes",
                targetPID: 402,
                perglassesPID: 999,
                frontmostBundleID: "com.apple.Notes",
                isLocked: false,
                isSecureInput: false,
                tccTrusted: true,
                sheetOpen: false
            )
        }
    }

    @Test("Single-use approval token is consumed exactly once for matching grant and fingerprint")
    func singleUseApprovalToken() throws {
        let mgr = ControlSessionManager()
        let grant = try mgr.mintGrant(bundleID: "com.apple.Safari", appName: "Safari", mode: .interactive)
        let fp = "press:com.apple.Safari:snap1:n14"
        let tok = mgr.issueSingleUseApproval(grantID: grant.grantID, fingerprint: fp, ttlSeconds: 30, now: 1000)
        #expect(mgr.consumeSingleUseApproval(token: tok, grantID: grant.grantID, fingerprint: "wrong", now: 1005) == false)
        #expect(mgr.consumeSingleUseApproval(token: tok, grantID: grant.grantID, fingerprint: fp, now: 1005) == true)
        #expect(mgr.consumeSingleUseApproval(token: tok, grantID: grant.grantID, fingerprint: fp, now: 1006) == false)
    }

    @Test("Minting with explicit grantID synchronizes UI and broker session IDs")
    func explicitGrantIDPreserved() throws {
        let uiMgr = ControlSessionManager()
        let brokerMgr = ControlSessionManager()
        let uiGrant = try uiMgr.mintGrant(bundleID: "com.apple.Notes", appName: "Notes", mode: .interactive)
        let brokerGrant = try brokerMgr.mintGrant(
            grantID: uiGrant.grantID,
            bundleID: "com.apple.Notes",
            appName: "Notes",
            mode: .interactive
        )
        #expect(brokerGrant.grantID == uiGrant.grantID)

        // Blank explicit grantID falls back to a fresh UUID
        let fallback = try brokerMgr.mintGrant(grantID: "   ", bundleID: "com.apple.Notes", appName: "Notes", mode: .safe)
        #expect(!fallback.grantID.isEmpty)
        #expect(fallback.grantID != "   ")
    }
}
