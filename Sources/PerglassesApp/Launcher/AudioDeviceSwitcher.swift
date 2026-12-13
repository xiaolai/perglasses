import AudioToolbox
import CoreAudio
import Foundation
import PerglassesCore
import PerglassesLauncher

/// Native macOS CoreAudio HAL output device enumeration, default output switcher, and system volume/mute control (`G10`).
final class AudioDeviceService {
    private let workerQueue = DispatchQueue(label: "Perglasses.audio.hal", qos: .userInitiated)
    private(set) var outputDevices: [AudioOutputDevice] = []
    private var pinnedDebugDevices: [AudioOutputDevice]?
    private var lastRefresh = Date.distantPast

    /// Fired on `@MainActor` when background device enumeration completes with an updated device list.
    var onDevicesUpdated: (() -> Void)?

    #if DEBUG
    func seedDebugDevices(_ devices: [AudioOutputDevice]) {
        pinnedDebugDevices = devices
        outputDevices = devices
    }
    #endif

    /// Asynchronously refreshes CoreAudio outputs off `@MainActor` if stale,
    /// or returns the seeded debug list in snapshot runs.
    func refreshIfNeeded(force: Bool = false) {
        if let pinned = pinnedDebugDevices {
            outputDevices = pinned
            return
        }
        guard force || outputDevices.isEmpty || Date().timeIntervalSince(lastRefresh) > 2.0 else {
            return
        }
        lastRefresh = Date()
        workerQueue.async { [weak self] in
            let discovered = Self.enumerateOutputDevices()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pinnedDebugDevices == nil else { return }
                if self.outputDevices != discovered {
                    self.outputDevices = discovered
                    self.onDevicesUpdated?()
                }
            }
        }
    }

    /// Non-blocking snapshot of cached audio outputs; triggers an off-MainActor refresh if cold.
    func currentDevices() -> [AudioOutputDevice] {
        if let pinned = pinnedDebugDevices {
            return pinned
        }
        if outputDevices.isEmpty {
            refreshIfNeeded(force: true)
        }
        return outputDevices
    }

    func match(_ rawQuery: String, limit: Int = 6) -> [AudioOutputDevice] {
        AudioDeviceMatcher.match(rawQuery, in: currentDevices(), limit: limit)
    }

    /// Switches macOS default audio output device off `@MainActor` (`kAudioHardwarePropertyDefaultOutputDevice`).
    func selectOutputDevice(_ device: AudioOutputDevice, completion: (@MainActor (Bool) -> Void)? = nil) {
        if var pinned = pinnedDebugDevices {
            pinned = pinned.map {
                AudioOutputDevice(
                    id: $0.id,
                    uid: $0.uid,
                    name: $0.name,
                    transportType: $0.transportType,
                    isDefault: $0.id == device.id
                )
            }
            pinnedDebugDevices = pinned
            outputDevices = pinned
            completion?(true)
            return
        }
        let targetID = AudioDeviceID(device.id)
        workerQueue.async { [weak self] in
            let ok = Self.setDefaultOutputDevice(targetID)
            let refreshed = ok ? Self.enumerateOutputDevices() : nil
            DispatchQueue.main.async { [weak self] in
                if let self, let refreshed, self.pinnedDebugDevices == nil {
                    self.outputDevices = refreshed
                    self.lastRefresh = Date()
                    self.onDevicesUpdated?()
                }
                completion?(ok)
            }
        }
    }

    // MARK: - Volume & Mute Controls (Off-MainActor CoreAudio HAL with bounded AppleScript fallback for DACs)

    func toggleMute(completion: @escaping @MainActor (String) -> Void) {
        workerQueue.async {
            let message: String
            if let muted = Self.toggleDefaultOutputMute() {
                message = muted ? L10n.tr("Muted audio output") : L10n.tr("Unmuted audio output")
            } else {
                let res = BoundedSubprocessRunner.run(
                    executablePath: "/usr/bin/osascript",
                    arguments: ["-e", "set volume output muted (not (output muted of (get volume settings)))"],
                    timeoutSeconds: 2.0
                )
                message = res.succeeded ? L10n.tr("Toggled audio mute") : L10n.tr("Could not toggle audio mute")
            }
            DispatchQueue.main.async { completion(message) }
        }
    }

    func adjustVolume(deltaPercent: Int, completion: @escaping @MainActor (String) -> Void) {
        workerQueue.async {
            let message: String
            if let next = Self.adjustDefaultOutputVolume(delta: Float(deltaPercent) / 100.0) {
                message = L10n.fmt("Volume set to %d%%", Int(round(next * 100)))
            } else {
                let sign = deltaPercent >= 0 ? "+" : "-"
                let mag = abs(deltaPercent)
                let res = BoundedSubprocessRunner.run(
                    executablePath: "/usr/bin/osascript",
                    arguments: [
                        "-e",
                        "set v to output volume of (get volume settings)\nset volume output volume (v \(sign) \(mag))",
                    ],
                    timeoutSeconds: 2.0
                )
                if res.succeeded {
                    message = deltaPercent >= 0 ? L10n.tr("Volume increased") : L10n.tr("Volume decreased")
                } else {
                    message = L10n.tr("Could not adjust audio volume")
                }
            }
            DispatchQueue.main.async { completion(message) }
        }
    }

    func setVolume(percent: Int, completion: @escaping @MainActor (String) -> Void) {
        let clamped = max(0, min(100, percent))
        workerQueue.async {
            let message: String
            if Self.setDefaultOutputVolume(Float(clamped) / 100.0) {
                message = L10n.fmt("Volume set to %d%%", clamped)
            } else {
                let res = BoundedSubprocessRunner.run(
                    executablePath: "/usr/bin/osascript",
                    arguments: ["-e", "set volume output volume \(clamped)"],
                    timeoutSeconds: 2.0
                )
                message = res.succeeded
                    ? L10n.fmt("Volume set to %d%%", clamped)
                    : L10n.tr("Could not set audio volume")
            }
            DispatchQueue.main.async { completion(message) }
        }
    }

    // MARK: - Nonisolated CoreAudio HAL Primitives

    nonisolated static func enumerateOutputDevices() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        let defaultID = defaultOutputDeviceID()
        var results: [AudioOutputDevice] = []
        results.reserveCapacity(count)

        for devID in deviceIDs {
            guard hasOutputStreams(devID),
                  let name = deviceStringProperty(devID, selector: kAudioDevicePropertyDeviceNameCFString),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let uid = deviceStringProperty(devID, selector: kAudioDevicePropertyDeviceUID) ?? "audio-\(devID)"
            let transport = transportLabel(for: devID)
            results.append(AudioOutputDevice(
                id: UInt32(devID),
                uid: uid,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                transportType: transport,
                isDefault: devID == defaultID
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated static func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    nonisolated static func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        var mutableID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &outAddr,
            0,
            nil,
            size,
            &mutableID
        )
        if status == noErr {
            // Also update system sound effects output when settable.
            var sysAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var sysID = deviceID
            _ = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &sysAddr,
                0,
                nil,
                size,
                &sysID
            )
            return true
        }
        return false
    }

    private nonisolated static func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    private nonisolated static func deviceStringProperty(
        _ deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return CoreAudioCFStringBridge.consumeRetained(value)
    }

    private nonisolated static func transportLabel(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return nil
        }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        default: return nil
        }
    }

    private nonisolated static func toggleDefaultOutputMute() -> Bool? {
        let devID = defaultOutputDeviceID()
        guard devID != 0 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(devID, &address) else { return nil }
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(devID, &address, &isSettable) == noErr, isSettable.boolValue else {
            return nil
        }
        var current: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(devID, &address, 0, nil, &size, &current) == noErr else { return nil }
        var next: UInt32 = current == 0 ? 1 : 0
        guard AudioObjectSetPropertyData(devID, &address, 0, nil, size, &next) == noErr else { return nil }
        return next != 0
    }

    private nonisolated static func setDefaultOutputVolume(_ scalar: Float) -> Bool {
        let devID = defaultOutputDeviceID()
        guard devID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(devID, &address) else { return false }
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(devID, &address, &isSettable) == noErr, isSettable.boolValue else {
            return false
        }
        var value = max(0.0, min(1.0, scalar))
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(devID, &address, 0, nil, size, &value) == noErr
    }

    private nonisolated static func adjustDefaultOutputVolume(delta: Float) -> Float? {
        let devID = defaultOutputDeviceID()
        guard devID != 0 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(devID, &address) else { return nil }
        var current: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(devID, &address, 0, nil, &size, &current) == noErr else { return nil }
        let next = max(0.0, min(1.0, current + delta))
        guard setDefaultOutputVolume(next) else { return nil }
        return next
    }
}

typealias AudioDeviceSwitcher = AudioDeviceService
