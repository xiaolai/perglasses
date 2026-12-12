import AppKit
import ApplicationServices
import PerglassesLauncher
import SwiftUI

/// Native human-only macOS Window Manager (Rectangle replacement — NEVER exposed to MCP or XPC).
/// Executes `WindowLayoutEngine` geometry via `AXUIElement`, reusing Perglasses' single Accessibility permission.
final class WindowManager {
    static let dragSnapDefaultsKey = "windowDragSnapEnabled"

    private(set) var syncDirectory: URL
    private(set) var config: WindowShortcutsConfig
    private var restoreStacks: [String: [CGRect]] = [:]

    // Opt-in drag-to-edge snap monitors & overlay
    private var dragMonitor: Any?
    private var mouseUpMonitor: Any?
    private var pendingDragAction: WindowAction?
    private var pendingDragScreen: WindowScreen?
    private var dragStartWindowFrame: CGRect?
    private var dragStartPID: pid_t?
    private var overlayPanel: NSPanel?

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

    func start() {
        updateDragMonitors()
    }

    func stop() {
        removeDragMonitors()
        hideOverlay()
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
        next.windowGap = max(0, min(gap, 48))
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
    func perform(_ action: WindowAction, targetApp: NSRunningApplication? = nil) -> String {
        guard isAccessibilityTrusted else {
            return "Enable Accessibility in System Settings to tile windows"
        }
        guard let app = resolvedTargetApplication(preferred: targetApp) else {
            return "No active window to resize"
        }
        if let bundleID = app.bundleIdentifier,
           config.ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return "\(app.localizedName ?? bundleID) is in the Window Manager ignore list"
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let windowElement = focusedWindow(of: appElement) else {
            return "No resizable window in \(app.localizedName ?? "frontmost app")"
        }
        guard let currentQuartz = frame(of: windowElement) else {
            return "Cannot read window frame"
        }

        let screens = currentWindowScreens()
        guard let primaryHeight = screens.first?.fullFrame.height else {
            return "No active display"
        }
        let currentAppKit = WindowLayoutEngine.quartzToAppKit(currentQuartz, primaryScreenHeight: primaryHeight)
        guard let screen = WindowLayoutEngine.screen(containing: currentAppKit, in: screens) else {
            return "No display found for window"
        }

        let windowKey = restoreKey(pid: app.processIdentifier, window: windowElement)

        if action == .restore {
            guard var stack = restoreStacks[windowKey], let previousQuartz = stack.popLast() else {
                return "No previous frame to restore"
            }
            restoreStacks[windowKey] = stack.isEmpty ? nil : stack
            applyFrame(previousQuartz, to: windowElement, appElement: appElement)
            return "Restored window"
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
            return action == .nextDisplay || action == .previousDisplay
                ? "Only one display connected"
                : "Cannot compute target frame"
        }

        // Push current frame onto per-window restore stack (cap depth at 10)
        var stack = restoreStacks[windowKey] ?? []
        if stack.last != currentQuartz {
            stack.append(currentQuartz)
            if stack.count > 10 { stack.removeFirst() }
            restoreStacks[windowKey] = stack
        }

        applyFrame(targetQuartz, to: windowElement, appElement: appElement)
        return action.title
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

    private func applyFrame(_ rect: CGRect, to windowElement: AXUIElement, appElement: AXUIElement) {
        // Chromium/Electron workaround: temporarily disable AXEnhancedUserInterface while setting frame
        // so Electron doesn't silently clamp or animate-reject AXPosition/AXSize updates.
        let enhancedAttr = "AXEnhancedUserInterface" as CFString
        var enhancedRef: CFTypeRef?
        let hadEnhancedUI = AXUIElementCopyAttributeValue(appElement, enhancedAttr, &enhancedRef) == .success
            && (enhancedRef as? Bool) == true
        if hadEnhancedUI {
            AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
        }
        defer {
            if hadEnhancedUI {
                AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
            }
        }

        // Standard macOS AX resize sequence: size -> position -> size (handles cross-display constraints cleanly)
        var size = rect.size
        var origin = rect.origin
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeVal)
        }
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(windowElement, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(windowElement, kAXSizeAttribute as CFString, sizeVal)
        }
    }

    private func restoreKey(pid: pid_t, window: AXUIElement) -> String {
        var titleRef: CFTypeRef?
        let title = (AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success
            ? (titleRef as? String) : nil) ?? "window"
        return "\(pid):\(title)"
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
        guard dragSnapEnabled, !AppController.offscreen else {
            hideOverlay()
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

    private func handleGlobalDrag() {
        guard dragSnapEnabled, isAccessibilityTrusted else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else {
            hideOverlay()
            return
        }
        if let bid = front.bundleIdentifier,
           config.ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(bid) == .orderedSame }) {
            return
        }

        let appElement = AXUIElementCreateApplication(front.processIdentifier)
        guard let win = focusedWindow(of: appElement), let currentQuartz = frame(of: win) else { return }

        // Confirm the window's origin is actually moving (dragging titlebar, not selecting text inside the window)
        if dragStartPID != front.processIdentifier || dragStartWindowFrame == nil {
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
            hideOverlay()
            return
        }

        let cursor = NSEvent.mouseLocation
        let screens = currentWindowScreens()
        guard let screen = screens.first(where: { $0.fullFrame.contains(cursor) }) else {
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
        pendingDragAction = nil
        pendingDragScreen = nil
        dragStartWindowFrame = nil
        dragStartPID = nil
        hideOverlay()
        if let actionToApply {
            perform(actionToApply)
        }
    }

    private func showOverlay(at appKitFrame: CGRect, title: String) {
        let panel = overlayPanel ?? makeOverlayPanel()
        panel.contentView = NSHostingView(rootView: SnapZonePreviewOverlay(title: title))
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
