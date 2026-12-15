import AppKit
import ApplicationServices
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import IOKit.hid
import Observation
import PerglassesCore
@preconcurrency import Speech

@MainActor
@Observable
final class PerglassesPermissionCenter {
    private(set) var statuses: [PerglassesPermissionID: PerglassesPermissionStatus] = [:]
    private(set) var appAccessibilityTrusted: Bool = false
    private(set) var brokerAccessibilityTrusted: Bool?
    private(set) var isRefreshing: Bool = false
    private(set) var refreshCount: Int = 0

    @ObservationIgnored private weak var controlClient: ControlClient?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    init(controlClient: ControlClient? = nil) {
        self.controlClient = controlClient
        var initial: [PerglassesPermissionID: PerglassesPermissionStatus] = [:]
        for id in PerglassesPermissionID.allCases {
            initial[id] = (id == .automation) ? .systemManaged : .notDetermined
        }
        self.statuses = initial

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refresh(includeBroker: false)
            }
        }
    }

    isolated deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    func attachControlClient(_ client: ControlClient) {
        self.controlClient = client
    }

    func status(for id: PerglassesPermissionID) -> PerglassesPermissionStatus {
        statuses[id] ?? (id == .automation ? .systemManaged : .notDetermined)
    }

    var isBrokerAttributionMismatch: Bool {
        status(for: .accessibility) == .brokerMismatch
    }

    var brokerBinaryURL: URL? {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/perglasses-control")
        if FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        let sibling = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("perglasses-control")
        if let sibling, FileManager.default.fileExists(atPath: sibling.path) {
            return sibling
        }
        return nil
    }

    func refresh(includeBroker: Bool = true) async {
        isRefreshing = true
        defer {
            isRefreshing = false
            refreshCount += 1
        }

        let appAX = AXIsProcessTrusted()
        appAccessibilityTrusted = appAX
        if includeBroker, let controlClient {
            brokerAccessibilityTrusted = await controlClient.queryBrokerTCCStatus()
        }

        let axStatus = DualProcessAccessibilityPolicy.status(
            appTrusted: appAX,
            brokerTrusted: brokerAccessibilityTrusted
        )
        let fdaStatus = FullDiskAccessProbe.probe()
        let micStatus = Self.mapAVAuthStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        let speechStatus = Self.mapSpeechAuthStatus(SFSpeechRecognizer.authorizationStatus())
        let screenStatus: PerglassesPermissionStatus = CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        let inputStatus = Self.mapIOHIDAccess(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))

        statuses = [
            .accessibility: axStatus,
            .fullDiskAccess: fdaStatus,
            .microphone: micStatus,
            .speechRecognition: speechStatus,
            .screenRecording: screenStatus,
            .automation: .systemManaged,
            .inputMonitoring: inputStatus,
        ]
    }

    func requestNativeIfPossible(_ id: PerglassesPermissionID) async -> PerglassesPermissionStatus {
        switch id {
        case .microphone:
            _ = await Self.requestAudioAccess()
            await refresh(includeBroker: false)
            return status(for: .microphone)
        case .speechRecognition:
            _ = await Self.requestSpeechAuthorization()
            await refresh(includeBroker: false)
            return status(for: .speechRecognition)
        case .accessibility:
            let promptKey = "AXTrustedCheckOptionPrompt" as CFString
            let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            await refresh(includeBroker: true)
            return status(for: .accessibility)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            await refresh(includeBroker: false)
            return status(for: .screenRecording)
        case .inputMonitoring:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            await refresh(includeBroker: false)
            return status(for: .inputMonitoring)
        case .fullDiskAccess, .automation:
            return status(for: id)
        }
    }

    func openSystemSettings(for id: PerglassesPermissionID) {
        openSystemSettingsDeepLink(id.macSystemSettingsURL)
    }

    func openSystemSettingsDeepLink(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @discardableResult
    func restartControlBroker() async -> Bool {
        guard let controlClient else { return false }
        let ok = await controlClient.restartControlBroker()
        await refresh(includeBroker: true)
        return ok
    }

    func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    // MARK: - Nonisolated Swift 6 Safe OS Callback Bridges

    private nonisolated static func requestAudioAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Status Mappers

    private static func mapAVAuthStatus(_ status: AVAuthorizationStatus) -> PerglassesPermissionStatus {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapSpeechAuthStatus(_ status: SFSpeechRecognizerAuthorizationStatus) -> PerglassesPermissionStatus {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapIOHIDAccess(_ access: IOHIDAccessType) -> PerglassesPermissionStatus {
        switch access {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeDenied:
            return .denied
        case kIOHIDAccessTypeUnknown:
            return .notDetermined
        default:
            return .notDetermined
        }
    }
}
