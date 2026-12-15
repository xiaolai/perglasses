import AppKit
import Foundation
import Observation
import PerglassesCore

@MainActor
@Observable
final class GuidedPermissionsCoordinator {
    let permissionCenter: PerglassesPermissionCenter

    private(set) var stateMachine = PerglassesPermissionsStateMachine()
    private(set) var activeSlotElapsedSeconds: TimeInterval = 0
    private(set) var isRestartingBroker = false
    private(set) var statusErrorMessage: String?

    @ObservationIgnored let dragHelperController = PermissionsDragHelperPanelController()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var reduceMotion = false
    @ObservationIgnored private var isDemoActiveSlotMode = false

    init(permissionCenter: PerglassesPermissionCenter) {
        self.permissionCenter = permissionCenter
    }

    // MARK: - Derived Properties

    var recommendedPermissions: [PerglassesPermissionID] {
        PerglassesPermissionID.recommendedPermissions
    }

    var optionalFeaturePermissions: [PerglassesPermissionID] {
        PerglassesPermissionID.optionalFeaturePermissions
    }

    var activeSlot: PerglassesPermissionID? {
        stateMachine.activeSlot
    }

    var recommendedGrantedCount: Int {
        recommendedPermissions.filter { stateMachine.slotState(for: $0) == .granted }.count
    }

    var allRecommendedGranted: Bool {
        recommendedGrantedCount == recommendedPermissions.count
    }

    func slotState(for id: PerglassesPermissionID) -> PermissionSlotState {
        stateMachine.slotState(for: id)
    }

    func showsDelayedActionHint(for id: PerglassesPermissionID) -> Bool {
        guard activeSlot == id else { return false }
        guard activeSlotElapsedSeconds >= PerglassesTokens.permissionRelaunchHintDelaySeconds else {
            return false
        }
        return id.requiresAppRelaunch || (id == .accessibility && permissionCenter.isBrokerAttributionMismatch)
    }

    // MARK: - Lifecycle

    func start(
        demoActiveSlot: PerglassesPermissionID? = nil,
        reduceMotion: Bool = false
    ) async {
        self.reduceMotion = reduceMotion
        self.isDemoActiveSlotMode = (demoActiveSlot != nil)
        await refreshAll()

        if let demoActiveSlot {
            stateMachine.beginAwaiting(demoActiveSlot, force: true)
            activeSlotElapsedSeconds = PerglassesTokens.permissionRelaunchHintDelaySeconds
            summonDragHelperIfNeeded(for: demoActiveSlot)
        }
    }

    func updateReduceMotion(_ reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        dragHelperController.dismiss()
        activeSlotElapsedSeconds = 0
    }

    func refreshAll(includeBroker: Bool = true) async {
        await permissionCenter.refresh(includeBroker: includeBroker)
        reconcileStateMachine()
    }

    // MARK: - User Actions

    func allow(_ id: PerglassesPermissionID) async {
        statusErrorMessage = nil
        isDemoActiveSlotMode = false

        let currentStatus = permissionCenter.status(for: id)
        switch id {
        case .microphone, .speechRecognition:
            switch currentStatus {
            case .granted:
                stateMachine.markGranted(id)
            case .notDetermined:
                _ = await permissionCenter.requestNativeIfPossible(id)
                reconcileStateMachine()
            case .denied, .restricted, .needsRelaunch, .brokerMismatch, .systemManaged:
                permissionCenter.openSystemSettings(for: id)
                enterAwaitingSystemSettings(id)
            }

        case .accessibility:
            _ = await permissionCenter.requestNativeIfPossible(.accessibility)
            if permissionCenter.status(for: .accessibility) == .granted {
                reconcileStateMachine()
                return
            }
            permissionCenter.openSystemSettings(for: .accessibility)
            enterAwaitingSystemSettings(.accessibility)

        case .screenRecording, .inputMonitoring:
            _ = await permissionCenter.requestNativeIfPossible(id)
            if permissionCenter.status(for: id) == .granted {
                reconcileStateMachine()
                return
            }
            permissionCenter.openSystemSettings(for: id)
            enterAwaitingSystemSettings(id)

        case .fullDiskAccess, .automation:
            permissionCenter.openSystemSettings(for: id)
            enterAwaitingSystemSettings(id)
        }
    }

    func openSettingsAgain(_ id: PerglassesPermissionID) {
        permissionCenter.openSystemSettings(for: id)
        if id.usesDragHelper {
            summonDragHelperIfNeeded(for: id)
        }
    }

    func cancelActive() {
        isDemoActiveSlotMode = false
        stateMachine.cancelActive()
        stop()
    }

    func restartControlBroker() async {
        guard !isRestartingBroker else { return }
        isRestartingBroker = true
        statusErrorMessage = nil
        _ = await permissionCenter.restartControlBroker()
        reconcileStateMachine()
        if stateMachine.slotState(for: .accessibility) == .granted {
            dragHelperController.dismiss()
            if stateMachine.activeSlot == nil {
                pollTask?.cancel()
                pollTask = nil
            }
        }
        isRestartingBroker = false
    }

    func relaunchApp() {
        stop()
        permissionCenter.relaunchApp()
    }

    // MARK: - Internal Flow Helpers

    private func enterAwaitingSystemSettings(_ id: PerglassesPermissionID) {
        stateMachine.beginAwaiting(id)
        activeSlotElapsedSeconds = 0
        if id.usesDragHelper {
            summonDragHelperIfNeeded(for: id)
        } else {
            dragHelperController.dismiss()
        }
        startPollingLoop()
    }

    private func summonDragHelperIfNeeded(for id: PerglassesPermissionID) {
        guard let target = PermissionsDragTarget.resolve(
            for: id,
            appBundleURL: Bundle.main.bundleURL,
            brokerBinaryURL: permissionCenter.brokerBinaryURL,
            brokerAttributionMismatch: permissionCenter.isBrokerAttributionMismatch
        ) else {
            dragHelperController.dismiss()
            return
        }
        dragHelperController.show(target: target) { [weak self] in
            self?.cancelActive()
        }
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(PerglassesTokens.permissionPollIntervalSeconds))
                guard !Task.isCancelled, let self else { break }
                guard let currentActive = self.stateMachine.activeSlot else {
                    self.dragHelperController.dismiss()
                    break
                }

                tick += 1
                self.activeSlotElapsedSeconds += PerglassesTokens.permissionPollIntervalSeconds

                let shouldPollBroker = (tick % PerglassesTokens.permissionBrokerPollStride == 0)
                    && currentActive.isBrokerSharedPermission
                await self.permissionCenter.refresh(includeBroker: shouldPollBroker)

                if self.dragHelperController.isVisible {
                    let shouldAutoDismiss = self.dragHelperController.updatePosition(animated: !self.reduceMotion)
                    if shouldAutoDismiss && !self.isDemoActiveSlotMode {
                        self.cancelActive()
                        break
                    }
                }

                self.reconcileStateMachine()
                if self.stateMachine.activeSlot == nil {
                    self.dragHelperController.dismiss()
                    break
                }
            }
        }
    }

    private func reconcileStateMachine() {
        var granted: Set<PerglassesPermissionID> = []
        var restartRequired: [PerglassesPermissionID: PermissionRestartReason] = [:]

        for id in PerglassesPermissionID.allCases {
            switch permissionCenter.status(for: id) {
            case .granted:
                granted.insert(id)
            case .brokerMismatch:
                restartRequired[id] = .restartControlBrokerForAccessibility
            case .needsRelaunch:
                if id == .fullDiskAccess {
                    restartRequired[id] = .appRelaunchForFullDiskAccess
                } else if id == .screenRecording {
                    restartRequired[id] = .appRelaunchForScreenRecording
                } else if id == .inputMonitoring {
                    restartRequired[id] = .appRelaunchForInputMonitoring
                }
            case .notDetermined, .denied, .restricted, .systemManaged:
                break
            }
        }

        stateMachine.reconcile(grantedIDs: granted, restartRequiredIDs: restartRequired)
    }
}
