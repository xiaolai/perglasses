import AudioToolbox
import CoreAudio
import Foundation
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

    /// Synchronously refreshes CoreAudio outputs if stale (CoreAudio HAL enumeration takes `<2ms`),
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

    /// Synchronous read-back for immediate first-keystroke queries when cache is cold.
    func currentDevices() -> [AudioOutputDevice] {
        if let pinned = pinnedDebugDevices {
            return pinned
        }
        if outputDevices.isEmpty {
            let discovered = Self.enumerateOutputDevices()
            outputDevices = discovered
            lastRefresh = Date()
        }
        return outputDevices
    }

    func match(_ rawQuery: String, limit: Int = 6) -> [AudioOutputDevice] {
        AudioDeviceMatcher.match(rawQuery, in: currentDevices(), limit: limit)
    }

    /// Switches macOS default audio output device (`kAudioHardwarePropertyDefaultOutputDevice`).
    @discardableResult
    func selectOutputDevice(_ device: AudioOutputDevice) -> Bool {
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
            return true
        }
        let ok = Self.setDefaultOutputDevice(AudioDeviceID(device.id))
        if ok {
            outputDevices = Self.enumerateOutputDevices()
            lastRefresh = Date()
        }
        return ok
    }

    // MARK: - Volume & Mute Controls (CoreAudio HAL with safe AppleScript fallback for DACs)

    func toggleMute() -> String {
        if let muted = Self.toggleDefaultOutputMute() {
            return muted ? "Muted audio output" : "Unmuted audio output"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "set volume output muted (not (output muted of (get volume settings)))"]
        try? process.run()
        return "Toggled audio mute"
    }

    func adjustVolume(deltaPercent: Int) -> String {
        if let next = Self.adjustDefaultOutputVolume(delta: Float(deltaPercent) / 100.0) {
            return "Volume set to \(Int(round(next * 100)))%"
        }
        let sign = deltaPercent >= 0 ? "+" : "-"
        let mag = abs(deltaPercent)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e",
            "set v to output volume of (get volume settings)\nset volume output volume (v \(sign) \(mag))",
        ]
        try? process.run()
        return deltaPercent >= 0 ? "Volume increased" : "Volume decreased"
    }

    func setVolume(percent: Int) -> String {
        let clamped = max(0, min(100, percent))
        if Self.setDefaultOutputVolume(Float(clamped) / 100.0) {
            return "Volume set to \(clamped)%"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "set volume output volume \(clamped)"]
        try? process.run()
        return "Volume set to \(clamped)%"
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
        guard status == noErr, let cfStr = value?.takeUnretainedValue() else { return nil }
        return cfStr as String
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
