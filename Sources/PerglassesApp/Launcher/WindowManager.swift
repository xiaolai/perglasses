import AppKit
import ApplicationServices
import PerglassesLauncher
import SwiftUI

/// Native human-only macOS Window Manager (Rectangle replacement — NEVER exposed to MCP or XPC).
/// Executes `WindowLayoutEngine` geometry via `AXUIElement`, reusing Perglasses' single Accessibility permission.
final class WindowManager {
    static let dragSnapDefaultsKey = "windowDragSnapEnabled"
    private static let maxTrackedWindows = 64
    private static let maxRestoreDepthPerWindow = 10

    struct PerformOutcome {
        let succeeded: Bool
        let message: String
        let windowKey: String?
        let previousQuartzFrame: CGRect?
        let appliedQuartzFrame: CGRect?
    }

    private(set) var syncDirectory: URL
    private(set) var config: WindowShortcutsConfig
    private var restoreStacks: [String: [CGRect]] = [:]
    private var restoreKeyOrder: [String] = []

    // Opt-in drag-to-edge snap monitors & overlay
    nonisolated(unsafe) private var dragMonitor: Any?
    nonisolated(unsafe) private var mouseUpMonitor: Any?
    private var pendingDragAction: WindowAction?
    private var pendingDragScreen: WindowScreen?
    private var dragStartWindowFrame: CGRect?
    private var dragStartPID: pid_t?
    private var overlayPanel: NSPanel?
    private var overlayHost: NSHostingView<SnapZonePreviewOverlay>?

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    var dragSnapEnabled: Bool {
        get { AppSettings.defaults.bool(forKey: Self.dragSnapDefaultsKey) }
        set {
            AppSettings.defaults.set(newValue, forKey: Self.dragSnapDefaultsKey)
            updateDragMonitors()
        }
    }

    init(syncDirectory: URL) {
        self.syncDirectory = syncDirectory
        self.config = WindowShortcutsConfig.load(from: syncDirectory)
    }

    deinit {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
    }

    func start() {
        updateDragMonitors()
    }

    func stop() {
        removeDragMonitors()
        resetDragState()
        overlayPanel?.orderOut(nil)
        overlayPanel = nil
        overlayHost = nil
    }

    func updateSyncDirectory(_ dir: URL) {
        syncDirectory = dir
        config = WindowShortcutsConfig.load(from: dir)
    }

    func updateConfig(_ next: WindowShortcutsConfig) {
        config = next
        try? config.save(to: syncDirectory)
    }

    func setShortcut(_ spec: String?, for action: WindowAction) {
        var next = config
        next.setShortcut(spec, for: action)
        updateConfig(next)
    }

    func setWindowGap(_ gap: Double) {
        var next = config
        next.windowGap = gap.isFinite ? max(0, min(gap, 48)) : 0
        updateConfig(next)
    }

    func setCycleOnRepeat(_ enabled: Bool) {
        var next = config
        next.cycleOnRepeat = enabled
        updateConfig(next)
    }

    func addIgnoredBundleID(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !config.ignoredBundleIDs.contains(trimmed) else { return }
        var next = config
        next.ignoredBundleIDs.append(trimmed)
        next.ignoredBundleIDs.sort()
        updateConfig(next)
    }

    func removeIgnoredBundleID(_ bundleID: String) {
        var next = config
        next.ignoredBundleIDs.removeAll { $0 == bundleID }
        updateConfig(next)
    }

    /// 1-click import from Rectangle (`com.knollsoft.Rectangle`). Returns a human-readable status message.
    func importRectangleShortcuts() -> String {
        guard let imported = RectangleDefaultsImporter.importFromUserDefaults() else {
            return "No Rectangle preferences found on this Mac."
        }
        var next = config
        next.shortcuts = imported.shortcuts
        updateConfig(next)
        return "Imported \(imported.importedCount) shortcut(s) from Rectangle."
    }

    /// Resets window shortcuts back to Perglasses/Rectangle defaults.
    func resetToDefaults() {
        var next = config
        next.shortcuts = WindowShortcutsConfig.defaultShortcuts
        updateConfig(next)
    }

    // MARK: - Window Execution via AXUIElement

    /// Executes `action` on the currently frontmost external application's focused window.
    /// Returns a concise status message for HUD/toast feedback.
    @discardableResult
    func perform(
        _ action: WindowAction,
        targetApp: NSRunningApplication? = nil,
        preferredScreen: WindowScreen? = nil
    ) -> String {
        performWithRecord(action, targetApp: targetApp, preferredScreen: preferredScreen).message
    }

    func performWithRecord(
        _ action: WindowAction,
        targetApp: NSRunningApplication? = nil,
        preferredScreen: WindowScreen? = nil
    ) -> PerformOutcome {
        guard isAccessibilityTrusted else {
            return PerformOutcome(
                succeeded: false,
                message: "Enable Accessibility in System Settings to tile windows",
                windowKey: nil,
                previousQuartzFrame: nil,
                appliedQuartzFrame: nil
            )
        }
        guard let app = resolvedTargetApplication(preferred: targetApp) else {
            return PerformOutcome(succeeded: false, message: "No active window to resize", windowKey: nil, previousQuartzFrame: nil, appliedQuartzFrame: nil)
        }
        if let bundleID = app.bundleIdentifier,
           config.ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return PerformOutcome(
                succeeded: false,
                message: "\(app.localizedName ?? bundleID) is in the Window Manager ignore list",
                windowKey: nil,
                previousQuartzFrame: nil,
                appliedQuartzFrame: nil
            )
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let windowElement = focusedWindow(of: appElement) else {
            return PerformOutcome(
                succeeded: false,
                message: "No resizable window in \(app.localizedName ?? "frontmost app")",
                windowKey: nil,
                previousQuartzFrame: nil,
                appliedQuartzFrame: nil
            )
        }
        guard let currentQuartz = frame(of: windowElement) else {
            return PerformOutcome(succeeded: false, message: "Cannot read window frame", windowKey: nil, previousQuartzFrame: nil, appliedQuartzFrame: nil)
        }

        let screens = currentWindowScreens()
        guard let primaryHeight = primaryScreenHeight(from: screens) else {
            return PerformOutcome(succeeded: false, message: "No active display", windowKey: nil, previousQuartzFrame: nil, appliedQuartzFrame: nil)
        }
        let currentAppKit = WindowLayoutEngine.quartzToAppKit(currentQuartz, primaryScreenHeight: primaryHeight)
        let targetScreen: WindowScreen?
        if let preferredScreen, let matched = screens.first(where: { $0.id == preferredScreen.id }) {
            targetScreen = matched
        } else {
            targetScreen = WindowLayoutEngine.screen(containing: currentAppKit, in: screens)
        }
        guard let screen = targetScreen else {
            return PerformOutcome(succeeded: false, message: "No display found for window", windowKey: nil, previousQuartzFrame: nil, appliedQuartzFrame: nil)
        }

        let windowKey = restoreKey(pid: app.processIdentifier, window: windowElement, quartzFrame: currentQuartz)

        if action == .restore {
            guard let stack = restoreStacks[windowKey], let previousQuartz = stack.last else {
                return PerformOutcome(succeeded: false, message: "No previous frame to restore", windowKey: windowKey, previousQuartzFrame: nil, appliedQuartzFrame: nil)
            }
            guard applyFrame(previousQuartz, to: windowElement, appElement: appElement) else {
                // Preserve restore history when AX write fails!
                return PerformOutcome(succeeded: false, message: "Could not restore window frame", windowKey: windowKey, previousQuartzFrame: nil, appliedQuartzFrame: nil)
            }
            var updated = stack
            _ = updated.popLast()
            if updated.isEmpty {
                restoreStacks.removeValue(forKey: windowKey)
                restoreKeyOrder.removeAll { $0 == windowKey }
            } else {
                restoreStacks[windowKey] = updated
            }
            let actual = frame(of: windowElement) ?? previousQuartz
            return PerformOutcome(
                succeeded: true,
                message: "Restored window",
                windowKey: windowKey,
                previousQuartzFrame: currentQuartz,
                appliedQuartzFrame: actual
            )
        }

        guard let targetQuartz = WindowLayoutEngine.targetQuartzFrame(
            for: action,
            currentQuartzFrame: currentQuartz,
            on: screen,
            allScreens: screens,
            primaryScreenHeight: primaryHeight,
            gap: CGFloat(config.windowGap),
            cycleOnRepeat: config.cycleOnRepeat
        ) else {
            return PerformOutcome(
                succeeded: false,
                message: action == .nextDisplay || action == .previousDisplay
                    ? "Only one display connected"
                    : "Cannot compute target frame",
                windowKey: windowKey,
                previousQuartzFrame: nil,
                appliedQuartzFrame: nil
            )
        }

        guard applyFrame(targetQuartz, to: windowElement, appElement: appElement) else {
            return PerformOutcome(
                succeeded: false,
                message: "Window cannot be resized or moved",
                windowKey: windowKey,
                previousQuartzFrame: nil,
                appliedQuartzFrame: nil
            )
        }

        recordRestoreFrame(currentQuartz, for: windowKey)
        let actual = frame(of: windowElement) ?? targetQuartz
        return PerformOutcome(
            succeeded: true,
            message: action.title,
            windowKey: windowKey,
            previousQuartzFrame: currentQuartz,
            appliedQuartzFrame: actual
        )
    }

    /// Restores a specific window recorded by `RecipeExecutor` ONLY if the matching PID/window is still alive
    /// and its current frame still matches `expectedCurrentFrame` (preventing undoing an unrelated focused window).
    func restoreSpecificWindow(
        windowKey: String,
        previousQuartzFrame: CGRect,
        expectedCurrentFrame: CGRect?
    ) -> Bool {
        guard isAccessibilityTrusted else { return false }
        let parts = windowKey.split(separator: ":", maxSplits: 2)
        guard let pidRaw = parts.first, let pid = pid_t(pidRaw),
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let candidateWindows: [AXUIElement]
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let list = windowsRef as? [AXUIElement], !list.isEmpty {
            candidateWindows = list
        } else if let focused = focusedWindow(of: appElement) {
            candidateWindows = [focused]
        } else {
            return false
        }

        for win in candidateWindows {
            guard let liveFrame = frame(of: win) else { continue }
            let liveKey = restoreKey(pid: pid, window: win, quartzFrame: liveFrame)
            let keyMatches = (liveKey == windowKey)
            let frameMatches = expectedCurrentFrame.map { framesClose(liveFrame, $0, tol: 12.0) } ?? true
            if keyMatches && frameMatches {
                return applyFrame(previousQuartzFrame, to: win, appElement: appElement)
            }
        }
        return false
    }

    // MARK: - AX Helpers (with Chromium/Electron AXEnhancedUserInterface Workaround)

    private func resolvedTargetApplication(preferred: NSRunningApplication?) -> NSRunningApplication? {
        if let preferred, !preferred.isTerminated, preferred.bundleIdentifier != Bundle.main.bundleIdentifier {
            return preferred
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return front
    }

    private func focusedWindow(of appElement: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        if status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        var mainWin: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXMainWindowAttribute as CFString, &mainWin) == .success,
           let mainWin, CFGetTypeID(mainWin) == AXUIElementGetTypeID() {
            return (mainWin as! AXUIElement)
        }
        return nil
    }

    private func frame(of windowElement: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    private func applyFrame(_ rect: CGRect, to windowElement: AXUIElement, appElement: AXUIElement) -> Bool {
        // Chromium/Electron workaround: temporarily disable AXEnhancedUserInterface while setting frame
        // so Electron doesn't silently clamp or animate-reject AXPosition/AXSize updates.
        let enhancedAttr = "AXEnhancedUserInterface" as CFString
        var enhancedRef: CFTypeRef?
        let hadEnhancedUI = AXUIElementCopyAttributeValue(appElement, enhancedAttr, &enhancedRef) == .success
            && (enhancedRef as? Bool) == true
        if hadEnhancedUI {
            _ = AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
        }
        defer {
            if hadEnhancedUI {
                let restoreErr = AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
                if restoreErr != .success {
                    log("windowManager: failed to restore AXEnhancedUserInterface (err=\(restoreErr.rawValue))")
                }
            }
        }

        // Standard macOS AX resize sequence: size -> position -> size (handles cross-display constraints cleanly)
        var size = rect.size
        var origin = rect.origin
        var posStatus: AXError = .failure
        var sizeStatus: AXError = .failure
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            sizeStatus = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            posStatus = AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            let finalSize = AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeVal)
            if finalSize == .success { sizeStatus = .success }
        }

        guard posStatus == .success || sizeStatus == .success else {
            return false
        }
        // Require verified readback matching BOTH origin and size so partial/rejected AX writes never discard restore history.
        guard let actual = frame(of: windowElement) else {
            return false
        }
        let closeOrigin = abs(actual.origin.x - rect.origin.x) <= 24 && abs(actual.origin.y - rect.origin.y) <= 24
        let closeSize = abs(actual.width - rect.width) <= 48 && abs(actual.height - rect.height) <= 48
        return closeOrigin && closeSize
    }

    private func recordRestoreFrame(_ quartzFrame: CGRect, for windowKey: String) {
        pruneDeadWindowStacks()
        var stack = restoreStacks[windowKey] ?? []
        if stack.last != quartzFrame {
            stack.append(quartzFrame)
            if stack.count > Self.maxRestoreDepthPerWindow { stack.removeFirst() }
            restoreStacks[windowKey] = stack
        }
        restoreKeyOrder.removeAll { $0 == windowKey }
        restoreKeyOrder.append(windowKey)
        while restoreKeyOrder.count > Self.maxTrackedWindows {
            let evicted = restoreKeyOrder.removeFirst()
            restoreStacks.removeValue(forKey: evicted)
        }
    }

    private func pruneDeadWindowStacks() {
        var deadKeys: [String] = []
        for key in restoreKeyOrder {
            if let pidPart = key.split(separator: ":", maxSplits: 1).first,
               let pid = pid_t(pidPart),
               NSRunningApplication(processIdentifier: pid) == nil {
                deadKeys.append(key)
            }
        }
        for key in deadKeys {
            restoreStacks.removeValue(forKey: key)
            restoreKeyOrder.removeAll { $0 == key }
        }
    }

    /// Resolves a stable `pid:wid:<CGWindowID>` identity via public CoreGraphics `CGWindowListCopyWindowInfo`
    /// so windows with identical or changing titles never collide or orphan restore stacks.
    private func restoreKey(pid: pid_t, window: AXUIElement, quartzFrame: CGRect) -> String {
        if let windowID = resolveCGWindowID(pid: pid, matchingQuartzFrame: quartzFrame) {
            return "\(pid):wid:\(windowID)"
        }
        var titleRef: CFTypeRef?
        let title = (AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success
            ? (titleRef as? String) : nil) ?? "window"
        return "\(pid):title:\(title)"
    }

    private func resolveCGWindowID(pid: pid_t, matchingQuartzFrame target: CGRect) -> CGWindowID? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }
        var bestMatch: (id: CGWindowID, delta: CGFloat)?
        for entry in infoList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let num = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            let delta = abs(bounds.origin.x - target.origin.x)
                + abs(bounds.origin.y - target.origin.y)
                + abs(bounds.width - target.width)
                + abs(bounds.height - target.height)
            if delta <= 12, bestMatch == nil || delta < bestMatch!.delta {
                bestMatch = (num, delta)
            }
        }
        return bestMatch?.id
    }

    private func framesClose(_ a: CGRect, _ b: CGRect, tol: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tol
            && abs(a.origin.y - b.origin.y) <= tol
            && abs(a.width - b.width) <= tol
            && abs(a.height - b.height) <= tol
    }

    private func primaryScreenHeight(from screens: [WindowScreen]) -> CGFloat? {
        (screens.first(where: { $0.fullFrame.origin == .zero }) ?? screens.first)?.fullFrame.height
    }

    private func currentWindowScreens() -> [WindowScreen] {
        NSScreen.screens.enumerated().map { idx, screen in
            let num = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue
                ?? "screen-\(idx)"
            return WindowScreen(id: num, fullFrame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }

    // MARK: - Opt-In Drag-to-Edge Snap Zones (Liquid Glass Preview Overlay)

    private func updateDragMonitors() {
        removeDragMonitors()
        resetDragState()
        guard dragSnapEnabled, !AppController.offscreen else {
            return
        }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleGlobalDrag() }
        }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleGlobalMouseUp() }
        }
    }

    private func removeDragMonitors() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        dragMonitor = nil
        mouseUpMonitor = nil
    }

    private func resetDragState() {
        pendingDragAction = nil
        pendingDragScreen = nil
        dragStartWindowFrame = nil
        dragStartPID = nil
        hideOverlay()
    }

    private func handleGlobalDrag() {
        guard dragSnapEnabled, isAccessibilityTrusted else {
            resetDragState()
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else {
            resetDragState()
            return
        }
        if let bid = front.bundleIdentifier,
           config.ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(bid) == .orderedSame }) {
            resetDragState()
            return
        }

        let appElement = AXUIElementCreateApplication(front.processIdentifier)
        guard let win = focusedWindow(of: appElement), let currentQuartz = frame(of: win) else {
            resetDragState()
            return
        }

        // Confirm the window's origin is actually moving (dragging titlebar, not selecting text inside the window)
        if dragStartPID != front.processIdentifier || dragStartWindowFrame == nil {
            pendingDragAction = nil
            pendingDragScreen = nil
            hideOverlay()
            dragStartPID = front.processIdentifier
            dragStartWindowFrame = currentQuartz
            return
        }
        guard let startFrame = dragStartWindowFrame else { return }
        let movedOrigin = abs(currentQuartz.origin.x - startFrame.origin.x) > 4
            || abs(currentQuartz.origin.y - startFrame.origin.y) > 4
        let sameSize = abs(currentQuartz.width - startFrame.width) < 2
            && abs(currentQuartz.height - startFrame.height) < 2
        guard movedOrigin, sameSize else {
            pendingDragAction = nil
            pendingDragScreen = nil
            hideOverlay()
            return
        }

        let cursor = NSEvent.mouseLocation
        let screens = currentWindowScreens()
        guard let screen = screens.first(where: { $0.fullFrame.contains(cursor) }) else {
            pendingDragAction = nil
            pendingDragScreen = nil
            hideOverlay()
            return
        }

        if let action = WindowLayoutEngine.snapZoneAction(for: cursor, on: screen) {
            if pendingDragAction != action || pendingDragScreen != screen {
                pendingDragAction = action
                pendingDragScreen = screen
                if let previewRect = WindowLayoutEngine.targetFrame(
                    for: action,
                    currentFrame: screen.visibleFrame,
                    on: screen,
                    allScreens: screens,
                    gap: CGFloat(config.windowGap),
                    cycleOnRepeat: false
                ) {
                    showOverlay(at: previewRect, title: action.title)
                }
            }
        } else {
            pendingDragAction = nil
            pendingDragScreen = nil
            hideOverlay()
        }
    }

    private func handleGlobalMouseUp() {
        let actionToApply = pendingDragAction
        let screenToApply = pendingDragScreen
        let pidToApply = dragStartPID
        resetDragState()
        guard dragSnapEnabled, let actionToApply else { return }
        let targetApp = pidToApply.flatMap { NSRunningApplication(processIdentifier: $0) }
        // Commit against the EXACT display used to render the snap preview (fixes cross-display mismatch).
        perform(actionToApply, targetApp: targetApp, preferredScreen: screenToApply)
    }

    private func showOverlay(at appKitFrame: CGRect, title: String) {
        let panel = overlayPanel ?? makeOverlayPanel()
        if let overlayHost {
            overlayHost.rootView = SnapZonePreviewOverlay(title: title)
        } else {
            let host = NSHostingView(rootView: SnapZonePreviewOverlay(title: title))
            overlayHost = host
            panel.contentView = host
        }
        panel.setFrame(appKitFrame, display: true)
        panel.orderFrontRegardless()
    }

    private func hideOverlay() {
        overlayPanel?.orderOut(nil)
    }

    private func makeOverlayPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        overlayPanel = panel
        return panel
    }
}

private struct SnapZonePreviewOverlay: View {
    let title: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: PerglassesTokens.windowSnapOverlayCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(PerglassesTokens.windowSnapOverlayFillOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: PerglassesTokens.windowSnapOverlayCornerRadius, style: .continuous)
                        .strokeBorder(
                            Color.accentColor.opacity(PerglassesTokens.windowSnapOverlayStrokeOpacity),
                            lineWidth: PerglassesTokens.windowSnapOverlayBorderWidth
                        )
                )
            Text(title)
                .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, PerglassesTokens.windowSnapLabelHorizontalPadding)
                .padding(.vertical, PerglassesTokens.windowSnapLabelVerticalPadding)
                .modifier(AdaptiveGlassModifier(shape: Capsule()))
        }
        .padding(PerglassesTokens.windowSnapOverlayInset)
    }
}
