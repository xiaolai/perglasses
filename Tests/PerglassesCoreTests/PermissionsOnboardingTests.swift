import CoreGraphics
import Foundation
import Testing
@testable import PerglassesCore

@Suite("Permissions Onboarding & TCC State Machine")
struct PermissionsOnboardingTests {
    @Test("Permission inventory covers all Perglasses TCC categories with valid System Settings URLs")
    func permissionInventoryAndDeepLinks() {
        #expect(PerglassesPermissionID.recommendedPermissions == [.accessibility, .fullDiskAccess])
        #expect(PerglassesPermissionID.optionalFeaturePermissions == [
            .microphone, .speechRecognition, .screenRecording, .automation, .inputMonitoring,
        ])

        for id in PerglassesPermissionID.allCases {
            #expect(id.macSystemSettingsURL.hasPrefix("x-apple.systempreferences:com.apple.preference.security?Privacy_"))
            #expect(!id.title.isEmpty)
            #expect(!id.benefitCopy.isEmpty)
            #expect(!id.symbolName.isEmpty)
        }

        #expect(PerglassesPermissionID.accessibility.usesDragHelper)
        #expect(PerglassesPermissionID.fullDiskAccess.usesDragHelper)
        #expect(PerglassesPermissionID.screenRecording.usesDragHelper)
        #expect(PerglassesPermissionID.inputMonitoring.usesDragHelper)
        #expect(!PerglassesPermissionID.microphone.usesDragHelper)
        #expect(!PerglassesPermissionID.speechRecognition.usesDragHelper)
        #expect(!PerglassesPermissionID.automation.usesDragHelper)

        #expect(PerglassesPermissionID.fullDiskAccess.requiresAppRelaunch)
        #expect(PerglassesPermissionID.screenRecording.requiresAppRelaunch)
        #expect(PerglassesPermissionID.inputMonitoring.requiresAppRelaunch)
        #expect(!PerglassesPermissionID.accessibility.requiresAppRelaunch)
        #expect(PerglassesPermissionID.microphone.supportsNativePrompt)
        #expect(PerglassesPermissionID.speechRecognition.supportsNativePrompt)
        #expect(PerglassesPermissionID.accessibility.isBrokerSharedPermission)
    }

    @Test("Full Disk Access read-only probe returns granted when any protected path is readable")
    func fullDiskAccessProbe() {
        let paths = FullDiskAccessProbe.defaultCandidatePaths(homeDirectory: "/tmp/perglasses-test-home")
        #expect(paths.contains("/tmp/perglasses-test-home/Library/Safari/Bookmarks.plist"))
        #expect(paths.contains("/tmp/perglasses-test-home/Library/Application Support/com.apple.TCC/TCC.db"))

        let granted = FullDiskAccessProbe.probe(candidatePaths: paths) { path in
            path.hasSuffix("Bookmarks.plist")
        }
        #expect(granted == .granted)

        let missing = FullDiskAccessProbe.probe(candidatePaths: paths) { _ in false }
        #expect(missing == .notDetermined)
    }

    @Test("Dual-process Accessibility policy surfaces broker mismatch when app is trusted but broker is not")
    func dualProcessAccessibilityPolicy() {
        #expect(DualProcessAccessibilityPolicy.status(appTrusted: false, brokerTrusted: nil) == .notDetermined)
        #expect(DualProcessAccessibilityPolicy.status(appTrusted: false, brokerTrusted: true) == .notDetermined)
        #expect(DualProcessAccessibilityPolicy.status(appTrusted: true, brokerTrusted: nil) == .granted)
        #expect(DualProcessAccessibilityPolicy.status(appTrusted: true, brokerTrusted: true) == .granted)
        #expect(DualProcessAccessibilityPolicy.status(appTrusted: true, brokerTrusted: false) == .brokerMismatch)
    }

    @Test("Drag target resolves Perglasses.app for drag-enabled permissions and bare helper on non-bundle mismatch")
    func dragTargetResolution() {
        let appURL = URL(fileURLWithPath: "/Applications/Perglasses.app")
        let target = PermissionsDragTarget.resolve(for: .fullDiskAccess, appBundleURL: appURL)
        #expect(target?.fileURL == appURL)
        #expect(target?.displayName == "Perglasses")
        #expect(target?.captionPath == nil)
        #expect(target?.isAppBundle == true)

        #expect(PermissionsDragTarget.resolve(for: .microphone, appBundleURL: appURL) == nil)
        #expect(PermissionsDragTarget.resolve(for: .speechRecognition, appBundleURL: appURL) == nil)
        #expect(PermissionsDragTarget.resolve(for: .automation, appBundleURL: appURL) == nil)

        let devExec = URL(fileURLWithPath: "/tmp/PerglassesApp")
        let devBroker = URL(fileURLWithPath: "/tmp/perglasses-control")
        let mismatchTarget = PermissionsDragTarget.resolve(
            for: .accessibility,
            appBundleURL: devExec,
            brokerBinaryURL: devBroker,
            brokerAttributionMismatch: true
        )
        #expect(mismatchTarget?.fileURL == devBroker)
        #expect(mismatchTarget?.displayName == "perglasses-control")
        #expect(mismatchTarget?.isAppBundle == false)
        #expect(mismatchTarget?.captionPath == "/tmp/perglasses-control")
    }

    @Test("Slot state machine handles awaiting, single-active exclusivity, cancel, restart, and reconcile")
    func stateMachineTransitions() {
        var sm = PerglassesPermissionsStateMachine()
        #expect(sm.activeSlot == nil)
        #expect(sm.slotState(for: .accessibility) == .idle)

        sm.beginAwaiting(.accessibility)
        #expect(sm.activeSlot == .accessibility)
        #expect(sm.slotState(for: .accessibility) == .awaitingSystemSettings)

        // Switching to another slot resets the previous awaiting slot
        sm.beginAwaiting(.fullDiskAccess)
        #expect(sm.activeSlot == .fullDiskAccess)
        #expect(sm.slotState(for: .accessibility) == .idle)
        #expect(sm.slotState(for: .fullDiskAccess) == .awaitingSystemSettings)

        // Reconcile preserves active awaiting slot until granted, and surfaces broker mismatch
        sm.reconcile(
            grantedIDs: [.microphone],
            restartRequiredIDs: [.accessibility: .restartControlBrokerForAccessibility]
        )
        #expect(sm.slotState(for: .microphone) == .granted)
        #expect(sm.slotState(for: .accessibility) == .needsRestart(.restartControlBrokerForAccessibility))
        #expect(sm.slotState(for: .fullDiskAccess) == .awaitingSystemSettings)
        #expect(sm.activeSlot == .fullDiskAccess)

        // Granting the active slot clears activeSlot
        sm.reconcile(grantedIDs: [.microphone, .fullDiskAccess])
        #expect(sm.slotState(for: .fullDiskAccess) == .granted)
        #expect(sm.activeSlot == nil)

        // Beginning awaiting on an already-granted slot is a no-op
        sm.beginAwaiting(.fullDiskAccess)
        #expect(sm.slotState(for: .fullDiskAccess) == .granted)
        #expect(sm.activeSlot == nil)

        // Cancel active restores idle
        sm.beginAwaiting(.screenRecording)
        #expect(sm.activeSlot == .screenRecording)
        sm.cancelActive()
        #expect(sm.slotState(for: .screenRecording) == .idle)
        #expect(sm.activeSlot == nil)
    }

    @Test("SystemSettingsWindowGeometry converts CG to AppKit coordinates and clamps within visible screen")
    func systemSettingsWindowGeometry() {
        let primaryHeight: CGFloat = 1080
        let cgBounds = CGRect(x: 200, y: 120, width: 720, height: 640)
        let appKit = SystemSettingsWindowGeometry.cgToAppKitRect(
            cgBounds: cgBounds,
            primaryScreenHeight: primaryHeight
        )
        #expect(appKit.origin.x == 200)
        #expect(appKit.origin.y == 320) // 1080 - (120 + 640)
        #expect(appKit.size == CGSize(width: 720, height: 640))

        let visible = CGRect(x: 0, y: 40, width: 1728, height: 1000)
        let anchored = SystemSettingsWindowGeometry.anchorFrame(
            settingsCGBounds: cgBounds,
            primaryScreenHeight: primaryHeight,
            visibleScreenFrame: visible
        )
        #expect(anchored.minX >= visible.minX)
        #expect(anchored.maxX <= visible.maxX)
        #expect(anchored.minY >= visible.minY)
        #expect(anchored.maxY <= visible.maxY)
        #expect(anchored.height == 104)
        #expect(anchored.width >= 380 && anchored.width <= 440)

        // Off-screen System Settings still clamps gracefully inside visibleFrame
        let offscreenCG = CGRect(x: 1600, y: 900, width: 720, height: 640)
        let clamped = SystemSettingsWindowGeometry.anchorFrame(
            settingsCGBounds: offscreenCG,
            primaryScreenHeight: primaryHeight,
            visibleScreenFrame: visible
        )
        #expect(clamped.maxX <= visible.maxX)
        #expect(clamped.minY >= visible.minY)

        let fallback = SystemSettingsWindowGeometry.fallbackFrame(visibleScreenFrame: visible)
        #expect(fallback.minX == 48)
        #expect(fallback.minY == 88)
        #expect(fallback.width == 400)
        #expect(fallback.height == 104)
    }
}
