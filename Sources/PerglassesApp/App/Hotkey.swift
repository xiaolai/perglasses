import AppKit
import Carbon.HIToolbox
import PerglassesLauncher

/// A key combination like "cmd+shift+space", as written in defaults (`hotkey`) or on the command line.
nonisolated struct KeyCombo: Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String   // "⇧⌘Space"
    /// "cmd+shift+space": how it's saved.
    let spec: String
    /// The keycaps, in order: ["⇧", "⌘", "Space"].
    let caps: [String]

    /// Canonical spec → (Carbon keyCode, display symbol).
    private static let keys: [String: (code: Int, name: String)] = {
        var keys: [String: (Int, String)] = [
            "space": (kVK_Space, "Space"),
            "return": (kVK_Return, "↩"),
            "tab": (kVK_Tab, "⇥"),
            "delete": (kVK_Delete, "⌫"),
            "forwarddelete": (kVK_ForwardDelete, "⌦"),
            "escape": (kVK_Escape, "⎋"),
            "left": (kVK_LeftArrow, "←"),
            "right": (kVK_RightArrow, "→"),
            "down": (kVK_DownArrow, "↓"),
            "up": (kVK_UpArrow, "↑"),
            "slash": (kVK_ANSI_Slash, "/"),
            "period": (kVK_ANSI_Period, "."),
            "comma": (kVK_ANSI_Comma, ","),
            "semicolon": (kVK_ANSI_Semicolon, ";"),
            "quote": (kVK_ANSI_Quote, "'"),
            "backslash": (kVK_ANSI_Backslash, "\\"),
            "grave": (kVK_ANSI_Grave, "`"),
            "minus": (kVK_ANSI_Minus, "-"),
            "equal": (kVK_ANSI_Equal, "="),
            "bracketleft": (kVK_ANSI_LeftBracket, "["),
            "bracketright": (kVK_ANSI_RightBracket, "]"),
        ]
        let letters: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8),
            ("9", kVK_ANSI_9),
        ]
        for (letter, code) in letters { keys[letter] = (code, letter.uppercased()) }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12]
        for (index, code) in functionKeys.enumerated() { keys["f\(index + 1)"] = (code, "F\(index + 1)") }
        return keys
    }()

    /// Accepted input aliases that normalize to a canonical `keys` entry.
    private static let aliases: [String: String] = [
        "esc": "escape",
        "enter": "return",
        "kp_enter": "return",
        "backspace": "delete",
        "bksp": "delete",
        "del": "delete",
        "leftarrow": "left",
        "rightarrow": "right",
        "uparrow": "up",
        "downarrow": "down",
        "←": "left",
        "→": "right",
        "↑": "up",
        "↓": "down",
        "⌫": "delete",
        "↩": "return",
        "\\": "backslash",
        "/": "slash",
        ".": "period",
        ",": "comma",
        ";": "semicolon",
        "'": "quote",
        "`": "grave",
        "-": "minus",
        "=": "equal",
        "[": "bracketleft",
        "]": "bracketright",
    ]

    /// Parses "cmd+shift+space", "opt+cmd+left", "cmd+backslash"… Modifier names: cmd, shift, opt (alt), ctrl.
    init?(_ text: String) {
        var modifiers: UInt32 = 0
        var key: (code: Int, name: String)?
        for rawPart in text.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }) {
            let part = String(rawPart)
            switch part {
            case "cmd", "command", "⌘": modifiers |= UInt32(cmdKey)
            case "shift", "⇧": modifiers |= UInt32(shiftKey)
            case "opt", "option", "alt", "⌥": modifiers |= UInt32(optionKey)
            case "ctrl", "control", "⌃": modifiers |= UInt32(controlKey)
            default:
                let canonical = Self.aliases[part] ?? part
                guard key == nil, let found = Self.keys[canonical] else { return nil }
                key = found
            }
        }
        guard let key else { return nil }
        self.init(code: key.code, modifiers: modifiers)
    }

    /// From a key press (the shortcut recorder or Cocoa modifier flags such as Rectangle UserDefaults).
    /// Nil for keys it can't name, or without ⌘, ⌥ or ⌃ (only F-keys may go without; ⇧ alone would hijack typing).
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        let normalizedCode = Int(keyCode) == kVK_ANSI_KeypadEnter ? kVK_Return : Int(keyCode)
        self.init(code: normalizedCode, modifiers: modifiers)
    }

    /// From raw Carbon keyCode + Carbon modifier mask (e.g. Alfred workflow plist `hotmod`).
    init?(carbonKeyCode: UInt32, carbonModifiers: UInt32) {
        let masked = carbonModifiers & UInt32(cmdKey | shiftKey | optionKey | controlKey)
        let normalizedCode = Int(carbonKeyCode) == kVK_ANSI_KeypadEnter ? kVK_Return : Int(carbonKeyCode)
        self.init(code: normalizedCode, modifiers: masked)
    }

    private init?(code: Int, modifiers: UInt32) {
        guard let name = Self.names[code] else { return nil }
        let isFunctionKey = name.display.count > 1 && name.display.hasPrefix("F")
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 || isFunctionKey else { return nil }
        keyCode = UInt32(code)
        carbonModifiers = modifiers
        var caps: [String] = [], parts: [String] = []
        for (mask, symbol, word) in [(controlKey, "⌃", "ctrl"), (optionKey, "⌥", "opt"), (shiftKey, "⇧", "shift"),
                                     (cmdKey, "⌘", "cmd")] where modifiers & UInt32(mask) != 0 {
            caps.append(symbol)
            parts.append(word)
        }
        self.caps = caps + [name.display]
        display = caps.joined() + name.display
        spec = (parts + [name.spec]).joined(separator: "+")
    }

    /// Key code → its canonical spec ("left", "backslash") and keycap display ("←", "\\").
    private static let names: [Int: (spec: String, display: String)] = {
        var names: [Int: (String, String)] = [:]
        for (spec, key) in keys {
            names[key.code] = (spec, key.name)
        }
        return names
    }()

    /// The macOS shortcut this combination would collide with, if it's one that's switched on (System Settings →
    /// Keyboard → Keyboard Shortcuts): macOS gets those keys first, so a hotkey there would never fire.
    var systemConflict: String? {
        if spec == "cmd+space" {
            return SpotlightHotkeyInspector.liveCommandSpaceConflict()
        }
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let taken = entries.contains { entry in
            (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && (entry[kHISymbolicHotKeyCode as String] as? Int) == Int(keyCode)
                && (entry[kHISymbolicHotKeyModifiers as String] as? Int).map { UInt32($0) & 0xFF00 } == carbonModifiers
        }
        guard taken else { return nil }
        switch (Int(keyCode), Int(carbonModifiers)) {
        case (kVK_Space, cmdKey): return "Spotlight uses \(display)"
        case (kVK_Space, cmdKey | optionKey): return "Finder's search window uses \(display)"
        case (kVK_Space, controlKey), (kVK_Space, controlKey | optionKey): return "Switching input sources uses \(display)"
        case (kVK_Space, controlKey | cmdKey): return "The emoji picker uses \(display)"
        case (kVK_ANSI_3, cmdKey | shiftKey), (kVK_ANSI_4, cmdKey | shiftKey), (kVK_ANSI_5, cmdKey | shiftKey):
            return "Screenshots use \(display)"
        default: return "macOS uses \(display) for one of its shortcuts"
        }
    }
}

extension KeyCombo {
    /// The combo as an NSMenuItem key equivalent, so the menu shows it next to Search….
    var menuEquivalent: (String, NSEvent.ModifierFlags)? {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        let name = display.trimmingCharacters(in: CharacterSet(charactersIn: "⌃⌥⇧⌘"))
        switch name {
        case "Space": return (" ", flags)
        case _ where name.count == 1: return (name.lowercased(), flags)
        default: return nil
        }
    }
}

/// Keyed multi-hotkey registry backed by Carbon `RegisterEventHotKey`.
/// Supports registering, replacing, unregistering by ID or prefix, and suspending all registrations while a
/// `ShortcutRecorder` listens so pressing any existing shortcut reaches the recorder cleanly.
final class HotkeyCenter {
    private struct Registration {
        let combo: KeyCombo
        let action: () -> Void
        var handle: GlobalHotkey?
    }

    private var registrations: [String: Registration] = [:]
    private var isSuspended = false

    /// Registers `combo` under `id`. Re-binding the same combo updates the callback in-place without
    /// churning Carbon handles; changing combos explicitly invalidates the old handle before registering the new one.
    @discardableResult
    func register(id: String, combo: KeyCombo, action: @escaping () -> Void) -> Bool {
        if let existing = registrations[id], existing.combo == combo {
            if isSuspended {
                registrations[id] = Registration(combo: combo, action: action, handle: nil)
                return true
            }
            if let existingHandle = existing.handle {
                existingHandle.updateAction(action)
                registrations[id] = Registration(combo: combo, action: action, handle: existingHandle)
                return true
            }
        }

        if isSuspended {
            if ownerID(of: combo, excluding: id) != nil {
                return false
            }
            registrations[id] = Registration(combo: combo, action: action, handle: nil)
            return true
        }

        // Reject internal combo collisions before touching Carbon state.
        if ownerID(of: combo, excluding: id) != nil {
            return false
        }

        // Explicitly invalidate and release old Carbon handle BEFORE calling RegisterEventHotKey.
        let prevCombo = registrations[id]?.combo
        let prevAction = registrations[id]?.action
        registrations[id]?.handle?.invalidate()
        registrations[id] = nil

        guard let handle = GlobalHotkey(combo, action: action) else {
            if let prevCombo, let prevAction, let restored = GlobalHotkey(prevCombo, action: prevAction) {
                registrations[id] = Registration(combo: prevCombo, action: prevAction, handle: restored)
            }
            return false
        }
        registrations[id] = Registration(combo: combo, action: action, handle: handle)
        return true
    }

    func unregister(id: String) {
        registrations[id]?.handle?.invalidate()
        registrations.removeValue(forKey: id)
    }

    func unregisterAll(withPrefix prefix: String) {
        for key in Array(registrations.keys) where key.hasPrefix(prefix) {
            registrations[key]?.handle?.invalidate()
            registrations.removeValue(forKey: key)
        }
    }

    /// Atomically replaces all hotkeys sharing `prefix`. Returns IDs that failed to register.
    @discardableResult
    func replaceAll(
        prefix: String,
        bindings: [(id: String, combo: KeyCombo, action: () -> Void)]
    ) -> [String] {
        unregisterAll(withPrefix: prefix)
        var failed: [String] = []
        for binding in bindings {
            let fullID = binding.id.hasPrefix(prefix) ? binding.id : "\(prefix)\(binding.id)"
            if !register(id: fullID, combo: binding.combo, action: binding.action) {
                failed.append(fullID)
            }
        }
        return failed
    }

    func combo(for id: String) -> KeyCombo? {
        registrations[id]?.combo
    }

    func ownerID(of combo: KeyCombo, excluding excludedID: String? = nil) -> String? {
        for (id, reg) in registrations where id != excludedID && reg.combo == combo {
            return id
        }
        return nil
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for id in Array(registrations.keys) {
            registrations[id]?.handle?.invalidate()
            registrations[id]?.handle = nil
        }
    }

    @discardableResult
    func resume() -> [String] {
        guard isSuspended else { return [] }
        isSuspended = false
        // Deterministic priority order: core app hotkeys first, then control, then sorted dynamic IDs.
        let orderedIDs = registrations.keys.sorted { a, b in
            let pa = a.hasPrefix("app.") ? 0 : (a.hasPrefix("control.") ? 1 : 2)
            let pb = b.hasPrefix("app.") ? 0 : (b.hasPrefix("control.") ? 1 : 2)
            if pa != pb { return pa < pb }
            return a < b
        }
        var failed: [String] = []
        for id in orderedIDs {
            guard let reg = registrations[id] else { continue }
            if let handle = GlobalHotkey(reg.combo, action: reg.action) {
                registrations[id] = Registration(combo: reg.combo, action: reg.action, handle: handle)
            } else {
                registrations[id] = Registration(combo: reg.combo, action: reg.action, handle: nil)
                failed.append(id)
            }
        }
        return failed
    }
}

/// A system-wide hotkey through Carbon's `RegisterEventHotKey`, which needs no Accessibility permission.
final class GlobalHotkey {
    private static var nextID: UInt32 = 1
    let combo: KeyCombo
    fileprivate let hotkeyID: UInt32
    private var action: () -> Void
    nonisolated(unsafe) private var hotKey: EventHotKeyRef?   // touched only on the main thread and in deinit
    nonisolated(unsafe) private var handler: EventHandlerRef?

    /// Nil when the combination can't be registered (another app may own it).
    init?(_ combo: KeyCombo, action: @escaping () -> Void) {
        self.combo = combo
        self.action = action
        let assignedID = Self.nextID
        Self.nextID &+= 1
        if Self.nextID == 0 { Self.nextID = 1 }
        self.hotkeyID = assignedID
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), hotkeyPressed, 1, &spec, me, &handler) == noErr else {
            return nil
        }
        let id = EventHotKeyID(signature: OSType(0x4447_5550), id: assignedID)   // "DGUP"
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetApplicationEventTarget(), 0,
                                         &hotKey)
        guard status == noErr else {
            if let handler { RemoveEventHandler(handler) }
            handler = nil   // deinit runs too, and must not remove it a second time
            return nil
        }
    }

    func updateAction(_ next: @escaping () -> Void) {
        action = next
    }

    func invalidate() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    fileprivate func fire() { action() }
}

/// Optional bare-Command (`⌘`) double-tap trigger backed by `DoubleCommandTapDetector`.
///
/// Observes both global and local `.flagsChanged`, `.keyDown`, and mouse-down events AND consults
/// `CGEventSource.secondsSinceLastEventType` so `⌘C`/`⌘V` chords and `⌘`-clicks never misfire even
/// without Input Monitoring permission. Strictly opt-in (starts only when enabled in Settings).
final class DoubleCommandTapMonitor {
    private var detector = DoubleCommandTapDetector()
    nonisolated(unsafe) private var globalMonitor: Any?   // touched only on the main thread and in deinit
    nonisolated(unsafe) private var localMonitor: Any?
    private var isPaused = false
    var onTrigger: (() -> Void)?

    var isRunning: Bool { globalMonitor != nil || localMonitor != nil }

    func start() {
        guard !isRunning else { return }
        detector.reset()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        detector.reset()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        detector.reset()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    private func handle(_ event: NSEvent) {
        guard !isPaused else { return }
        switch event.type {
        case .keyDown:
            detector.handleInterveningKeyDown()
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            detector.handleInterveningMouseDown()
        case .flagsChanged:
            let now = ProcessInfo.processInfo.systemUptime
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let commandDown = flags.contains(.command)
            let otherModifiersDown = !flags.intersection([.shift, .option, .control]).isEmpty

            let keyDownAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            let lastKeyDownAt: TimeInterval? = keyDownAge.isFinite && keyDownAge >= 0 ? (now - keyDownAge) : nil

            let leftMouseAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
            let rightMouseAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown)
            let minMouseAge = min(
                leftMouseAge.isFinite && leftMouseAge >= 0 ? leftMouseAge : .greatestFiniteMagnitude,
                rightMouseAge.isFinite && rightMouseAge >= 0 ? rightMouseAge : .greatestFiniteMagnitude
            )
            let lastMouseDownAt: TimeInterval? = minMouseAge < .greatestFiniteMagnitude ? (now - minMouseAge) : nil

            if detector.handleFlagsChanged(
                commandDown: commandDown,
                otherModifiersDown: otherModifiersDown,
                at: now,
                lastSystemKeyDownAt: lastKeyDownAt,
                lastSystemMouseDownAt: lastMouseDownAt
            ) {
                onTrigger?()
            }
        default:
            break
        }
    }
}

/// Carbon delivers hotkey events on the main thread.
private nonisolated func hotkeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?,
                                       _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let userData, let event else { return OSStatus(eventNotHandledErr) }
    var pressed = EventHotKeyID()
    let paramStatus = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &pressed
    )
    guard paramStatus == noErr else { return OSStatus(eventNotHandledErr) }
    let address = UInt(bitPattern: userData)
    let matched: Bool = MainActor.assumeIsolated {
        let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
        guard hotkey.hotkeyID == pressed.id else { return false }
        hotkey.fire()
        return true
    }
    return matched ? noErr : OSStatus(eventNotHandledErr)
}
