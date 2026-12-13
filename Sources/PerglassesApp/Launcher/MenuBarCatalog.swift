import AppKit
import ApplicationServices
import PerglassesControl
import PerglassesLauncher
import Foundation

/// Read-only off-main-thread active-app Menu Bar AX snapshotter & `AXPress` invoker (`G6`).
///
/// - Captures the frontmost non-Perglasses application before the panel steals focus.
/// - Respects macOS Accessibility trust silently (`AXIsProcessTrusted()` — NEVER triggers unsolicited TCC prompts).
/// - Walks `kAXMenuBarAttribute` off the main thread with strict bounds (`depth <= 4`, `items <= 400`,
///   `35 ms` per-AX-call timeout, `120 ms` total wall-clock budget) so sluggish Electron apps never stall typing.
/// - Caches snapshots by `(pid, topLevelMenuHash)` in a bounded LRU cache so repeat opens return in `< 1 ms`.
final class MenuBarCatalog {
    nonisolated struct TargetApp: Equatable, Sendable {
        let pid: Int32
        let bundleID: String?
        let name: String
    }

    private nonisolated struct CacheKey: Hashable, Sendable {
        let pid: Int32
        let menuHash: Int
    }

    private nonisolated struct CacheEntry: Sendable {
        let key: CacheKey
        let commands: [MenuBarCommand]
        let capturedAt: Date
    }

    nonisolated static let maxCacheEntries = 16
    nonisolated static let cacheTTLSeconds: TimeInterval = 20.0

    private let limits: MenuBarSnapshotLimits
    private let workerQueue = DispatchQueue(label: "Perglasses.menubar.ax", qos: .userInitiated)
    private var cache: [CacheKey: CacheEntry] = [:]
    private var cacheOrder: [CacheKey] = []
    private var snapshotGeneration: UInt64 = 0

    private(set) var activeTarget: TargetApp?
    private(set) var activeCommands: [MenuBarCommand] = []
    private var pinnedDebugCommands: [MenuBarCommand]?

    /// Fired on `@MainActor` when an async off-main-thread snapshot completes for the current panel presentation.
    var onSnapshotUpdated: (() -> Void)?

    init(limits: MenuBarSnapshotLimits = .default) {
        self.limits = limits
    }

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    #if DEBUG
    /// Seeds deterministic menu commands for isolated debug/visual test runs without mutating system AX state.
    func seedDebugCommands(_ commands: [MenuBarCommand], appName: String, bundleID: String?, pid: Int32 = 99999) {
        pinnedDebugCommands = commands
        activeTarget = TargetApp(pid: pid, bundleID: bundleID, name: appName)
        activeCommands = commands
    }
    #endif

    /// Captures the frontmost non-Perglasses app synchronously and kicks off an off-main-thread AX menu bar
    /// snapshot (or serves an immediate `<1 ms` cache hit). Safe to call on every Quick Search panel open.
    func prepareForFrontmostApp(enabled: Bool) {
        if let pinned = pinnedDebugCommands {
            activeCommands = enabled ? pinned : []
            return
        }
        guard enabled else {
            activeCommands = []
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier,
              !front.isTerminated else {
            return
        }
        let target = TargetApp(
            pid: front.processIdentifier,
            bundleID: front.bundleIdentifier,
            name: front.localizedName ?? front.bundleIdentifier ?? "App"
        )
        activeTarget = target

        // Silent no-op when Accessibility isn't granted (zero prompts, zero crashes).
        guard isAccessibilityTrusted else {
            activeCommands = []
            return
        }

        // Serve the freshest cached entry for this PID immediately while verifying/refreshing off-main-thread.
        if let fresh = freshestCachedCommands(forPID: target.pid) {
            activeCommands = fresh
        } else {
            activeCommands = []
        }

        snapshotGeneration &+= 1
        let myGen = snapshotGeneration
        let limits = self.limits
        let existingCache = self.cache

        workerQueue.async { [weak self] in
            let headerHash = Self.quickMenuBarHash(pid: target.pid, timeout: limits.perCallTimeoutSeconds)
            if let headerHash {
                let key = CacheKey(pid: target.pid, menuHash: headerHash)
                if let hit = existingCache[key],
                   Date().timeIntervalSince(hit.capturedAt) <= Self.cacheTTLSeconds {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.snapshotGeneration == myGen else { return }
                        self.touchCacheKey(key)
                        if self.activeCommands != hit.commands {
                            self.activeCommands = hit.commands
                            self.onSnapshotUpdated?()
                        }
                    }
                    return
                }
            }

            let commands = Self.snapshotMenuBar(target: target, limits: limits)
            let resolvedHash = headerHash ?? Self.computeFallbackHash(commands)
            let key = CacheKey(pid: target.pid, menuHash: resolvedHash)
            let entry = CacheEntry(key: key, commands: commands, capturedAt: Date())

            DispatchQueue.main.async { [weak self] in
                guard let self, self.snapshotGeneration == myGen else { return }
                self.storeCacheEntry(entry)
                self.activeCommands = commands
                self.onSnapshotUpdated?()
            }
        }
    }

    /// Synchronous `<1 ms` search over the current active app's snapshotted menu commands.
    func match(_ rawQuery: String, enabled: Bool, limit: Int = 6) -> [MenuBarCommand] {
        guard enabled, !activeCommands.isEmpty else { return [] }
        return MenuBarIndex.match(rawQuery, in: activeCommands, limit: limit)
    }

    /// Hides the panel, restores focus to the owning application, and invokes `kAXPressAction` on the exact menu item.
    func invoke(
        _ command: MenuBarCommand,
        hidePanel: (() -> Void)? = nil,
        completion: (@MainActor (Bool, String) -> Void)? = nil
    ) {
        hidePanel?()
        guard isAccessibilityTrusted else {
            completion?(false, "Enable Accessibility in System Settings to trigger menu commands")
            return
        }
        guard let targetApp = NSRunningApplication(processIdentifier: command.appPID),
              !targetApp.isTerminated else {
            completion?(false, "\(command.appName) is no longer running")
            return
        }

        targetApp.activate(options: [])
        let path = command.menuPath
        let axID = command.axIdentifier
        let pid = command.appPID
        let timeout = limits.perCallTimeoutSeconds
        let title = command.title

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            self.workerQueue.async {
                let ok = Self.pressMenuItem(pid: pid, path: path, axIdentifier: axID, timeout: timeout)
                DispatchQueue.main.async {
                    if ok {
                        completion?(true, "Ran “\(title)”")
                    } else {
                        completion?(false, "Menu item “\(title)” is no longer available")
                    }
                }
            }
        }
    }

    // MARK: - LRU Cache Helpers

    private func freshestCachedCommands(forPID pid: Int32) -> [MenuBarCommand]? {
        let now = Date()
        for key in cacheOrder.reversed() where key.pid == pid {
            if let entry = cache[key], now.timeIntervalSince(entry.capturedAt) <= Self.cacheTTLSeconds {
                return entry.commands
            }
        }
        return nil
    }

    private func touchCacheKey(_ key: CacheKey) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    private func storeCacheEntry(_ entry: CacheEntry) {
        cache[entry.key] = entry
        touchCacheKey(entry.key)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    // MARK: - Nonisolated Off-Main-Thread AX Snapshotter & Invoker

    private nonisolated static func quickMenuBarHash(pid: Int32, timeout: Float) -> Int? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, timeout)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return nil
        }
        let menuBar = menuBarRef as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, timeout)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        var hasher = Hasher()
        hasher.combine(pid)
        hasher.combine(children.count)
        for child in children.prefix(24) {
            AXUIElementSetMessagingTimeout(child, timeout)
            if let title = axString(child, kAXTitleAttribute as CFString) {
                hasher.combine(title)
            }
        }
        return hasher.finalize()
    }

    private nonisolated static func computeFallbackHash(_ commands: [MenuBarCommand]) -> Int {
        var hasher = Hasher()
        hasher.combine(commands.count)
        for cmd in commands.prefix(16) {
            hasher.combine(cmd.id)
        }
        return hasher.finalize()
    }

    private nonisolated static func snapshotMenuBar(
        target: TargetApp,
        limits: MenuBarSnapshotLimits
    ) -> [MenuBarCommand] {
        let deadline = Date().addingTimeInterval(limits.totalBudgetSeconds)
        let axApp = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(axApp, limits.perCallTimeoutSeconds)

        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return []
        }
        let menuBar = menuBarRef as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, limits.perCallTimeoutSeconds)

        var topRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &topRef) == .success,
              let topItems = topRef as? [AXUIElement] else {
            return []
        }

        var collected: [MenuBarCommand] = []
        collected.reserveCapacity(min(limits.maxItems, 128))
        var seenIDs = Set<String>()

        func walk(container: AXUIElement, breadcrumb: [String], depth: Int) {
            guard depth <= limits.maxDepth,
                  collected.count < limits.maxItems,
                  Date() < deadline else {
                return
            }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else {
                return
            }

            for child in children {
                guard collected.count < limits.maxItems, Date() < deadline else { return }
                AXUIElementSetMessagingTimeout(child, limits.perCallTimeoutSeconds)
                let role = axString(child, kAXRoleAttribute as CFString)

                // Transparently descend through AXMenu wrapper containers without increasing breadcrumb depth.
                if role == "AXMenu" {
                    walk(container: child, breadcrumb: breadcrumb, depth: depth)
                    continue
                }

                let title = axString(child, kAXTitleAttribute as CFString)
                let enabled = axBool(child, kAXEnabledAttribute as CFString) ?? true
                if MenuBarIndex.isSkippable(
                    title: title,
                    enabled: enabled,
                    role: role,
                    isTopLevelMenuBarItem: false
                ) {
                    continue
                }
                guard let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !cleanTitle.isEmpty else {
                    continue
                }

                // Check if this menu item opens a submenu (has an AXMenu child).
                var subChildrenRef: CFTypeRef?
                let hasSubChildren = AXUIElementCopyAttributeValue(
                    child,
                    kAXChildrenAttribute as CFString,
                    &subChildrenRef
                ) == .success
                let subChildren = (subChildrenRef as? [AXUIElement]) ?? []

                if hasSubChildren && !subChildren.isEmpty {
                    if depth < limits.maxDepth {
                        walk(container: child, breadcrumb: breadcrumb + [cleanTitle], depth: depth + 1)
                    }
                    continue
                }

                let cmdChar = axString(child, "AXMenuItemCmdChar" as CFString)
                let cmdMods = axInt(child, "AXMenuItemCmdModifiers" as CFString)
                let cmdVirtualKey = axInt(child, "AXMenuItemCmdVirtualKey" as CFString)
                let cmdGlyph = axInt(child, "AXMenuItemCmdGlyph" as CFString)
                let shortcut = MenuBarShortcutFormatter.format(
                    cmdChar: cmdChar,
                    modifiers: cmdMods,
                    virtualKey: cmdVirtualKey,
                    glyph: cmdGlyph
                )
                let axID = axString(child, "AXIdentifier" as CFString)

                let command = MenuBarCommand(
                    title: cleanTitle,
                    breadcrumb: breadcrumb,
                    appName: target.name,
                    appBundleID: target.bundleID,
                    appPID: target.pid,
                    shortcutDisplay: shortcut,
                    axIdentifier: axID
                )
                if seenIDs.insert(command.id).inserted {
                    collected.append(command)
                }
            }
        }

        for topItem in topItems {
            guard collected.count < limits.maxItems, Date() < deadline else { break }
            AXUIElementSetMessagingTimeout(topItem, limits.perCallTimeoutSeconds)
            let topTitle = axString(topItem, kAXTitleAttribute as CFString)
            let topEnabled = axBool(topItem, kAXEnabledAttribute as CFString) ?? true
            if MenuBarIndex.isSkippable(
                title: topTitle,
                enabled: topEnabled,
                role: axString(topItem, kAXRoleAttribute as CFString),
                isTopLevelMenuBarItem: true
            ) {
                continue
            }
            guard let cleanTop = topTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cleanTop.isEmpty else {
                continue
            }
            walk(container: topItem, breadcrumb: [cleanTop], depth: 1)
        }

        return collected
    }

    /// Resolves a menu item along `path` (reusing `ControlMenuMatcher`, identical to `AXBroker.swift`)
    /// and executes `kAXPressAction` if enabled.
    private nonisolated static func pressMenuItem(
        pid: Int32,
        path: [String],
        axIdentifier: String?,
        timeout: Float
    ) -> Bool {
        guard !path.isEmpty else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, timeout)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return false
        }
        var current = menuBarRef as! AXUIElement
        for (idx, segment) in path.enumerated() {
            let isLeaf = idx == path.count - 1
            let expectedID = isLeaf ? axIdentifier : nil
            guard let next = findMenuChild(in: current, query: segment, axIdentifier: expectedID, timeout: timeout) else {
                return false
            }
            current = next
        }
        if axBool(current, kAXEnabledAttribute as CFString) == false {
            return false
        }
        AXUIElementSetMessagingTimeout(current, max(timeout, 0.25))
        return AXUIElementPerformAction(current, kAXPressAction as CFString) == .success
    }

    private nonisolated static func findMenuChild(
        in container: AXUIElement,
        query: String,
        axIdentifier: String?,
        timeout: Float
    ) -> AXUIElement? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        let normQuery = ControlMenuMatcher.normalize(query)
        let normID = axIdentifier.map { ControlMenuMatcher.normalize($0) }
        var prefixCandidate: AXUIElement?

        for child in children {
            AXUIElementSetMessagingTimeout(child, timeout)
            let role = axString(child, kAXRoleAttribute as CFString)
            if role == "AXMenu" {
                if let nested = findMenuChild(in: child, query: query, axIdentifier: axIdentifier, timeout: timeout) {
                    return nested
                }
                continue
            }
            let title = axString(child, kAXTitleAttribute as CFString)
            let identifier = axString(child, "AXIdentifier" as CFString)
            if let normID, let id = identifier, ControlMenuMatcher.normalize(id) == normID {
                return child
            }
            if let title, ControlMenuMatcher.normalize(title) == normQuery {
                return child
            }
            if prefixCandidate == nil,
               ControlMenuMatcher.matches(candidateTitle: title, candidateIdentifier: identifier, query: query) {
                prefixCandidate = child
            }
        }
        return prefixCandidate
    }

    private nonisolated static func axString(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    private nonisolated static func axBool(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        if let b = ref as? Bool { return b }
        if let n = ref as? NSNumber { return n.boolValue }
        return nil
    }

    private nonisolated static func axInt(_ element: AXUIElement, _ attribute: CFString) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        if let i = ref as? Int { return i }
        if let n = ref as? NSNumber { return n.intValue }
        return nil
    }
}
