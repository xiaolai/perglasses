import AppKit
import CoreGraphics
import Foundation

/// Listen-only physical mouse (>25 pt) / keyboard takeover detector.
///
/// Security & performance invariants:
/// - Strictly `.listenOnly` (`CGEventTapOptions.listenOnly`) — never intercepts, modifies, or logs keystrokes/characters.
/// - Active ONLY while an unpaused OS-Control grant is live (zero idle overhead when no grant is active).
/// - Fires `onTakeover` on the main queue whenever the human moves the pointer >25 pt or presses a physical key.
nonisolated final class PhysicalTakeoverMonitor: @unchecked Sendable {
    static let mouseDistanceThreshold: CGFloat = 25

    var onTakeover: (@Sendable () -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var anchorPoint: CGPoint?
    private(set) var isRunning = false

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<PhysicalTakeoverMonitor>.fromOpaque(refcon).takeUnretainedValue()
            monitor.handleEvent(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        anchorPoint = nil
        isRunning = true
        return true
    }

    func stop() {
        guard isRunning else { return }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        anchorPoint = nil
        isRunning = false
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown:
            triggerTakeover()
        case .mouseMoved:
            let pt = event.location
            if let anchor = anchorPoint {
                let dist = hypot(pt.x - anchor.x, pt.y - anchor.y)
                if dist >= Self.mouseDistanceThreshold {
                    triggerTakeover()
                }
            } else {
                anchorPoint = pt
            }
        default:
            break
        }
    }

    private func triggerTakeover() {
        stop()
        DispatchQueue.main.async { [weak self] in
            self?.onTakeover?()
        }
    }

    deinit {
        stop()
    }
}
