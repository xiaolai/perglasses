import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import PerglassesLauncher

/// Live visible macOS open-window snapshotter (`CGWindowListCopyWindowInfo` + optional AX title enrichment)
/// and exact window raiser (`AXRaise` + `NSRunningApplication.activate`) (`G10`).
final class WindowSwitcherService {
    private let workerQueue = DispatchQueue(label: "Perglasses.window.switcher", qos: .userInitiated)
    private(set) var openWindows: [OpenWindowItem] = []
    private var pinnedDebugWindows: [OpenWindowItem]?
    private var refreshGeneration: UInt64 = 0

    /// Fired on `@MainActor` if optional AX title enrichment improves the initial `<5ms` CGWindowList snapshot.
    var onWindowsUpdated: (() -> Void)?

    #if DEBUG
    func seedDebugWindows(_ windows: [OpenWindowItem]) {
        pinnedDebugWindows = windows
        openWindows = windows
    }
    #endif

    /// Snapshots visible open windows synchronously in `<5ms` via `CGWindowListCopyWindowInfo`,
    /// then optionally enriches titles via AX off-main-thread when Accessibility is already granted.
    func refreshForPanelOpen() {
        if let pinned = pinnedDebugWindows {
            openWindows = pinned
            return
        }
        let selfBundleID = Bundle.main.bundleIdentifier
        let screenFrames = NSScreen.screens.enumerated().map { idx, screen -> (label: String, frame: CGRect) in
            let label = NSScreen.screens.count > 1 ? (idx == 0 ? "Main Display" : "Display \(idx + 1)") : ""
            return (label, screen.frame)
        }
        let appMap = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { app in
                (app.processIdentifier, (name: app.localizedName ?? "", bundleID: app.bundleIdentifier))
            }
        )

        let fastList = Self.snapshotCGWindows(
            selfBundleID: selfBundleID,
            appMap: appMap,
            screenFrames: screenFrames
        )
        openWindows = fastList

        // Enrich with AX titles (helpful on macOS 15+ where Screen Recording is not granted so kCGWindowName may be omitted)
        guard AXIsProcessTrusted() else { return }
        refreshGeneration &+= 1
        let myGen = refreshGeneration
        let activePIDs = Array(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != selfBundleID }
            .prefix(24)
            .map { (pid: $0.processIdentifier, name: $0.localizedName ?? "App", bundleID: $0.bundleIdentifier) })

        workerQueue.async { [weak self] in
            let axWindows = Self.snapshotAXWindows(apps: activePIDs, screenFrames: screenFrames)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshGeneration == myGen, self.pinnedDebugWindows == nil else { return }
                let merged = Self.merge(cgWindows: fastList, axWindows: axWindows)
                if merged != self.openWindows {
                    self.openWindows = merged
                    self.onWindowsUpdated?()
                }
            }
        }
    }

    func match(_ rawQuery: String, limit: Int = 8) -> [OpenWindowItem] {
        WindowSwitcherIndex.match(rawQuery, in: openWindows, limit: limit)
    }

    /// Raises and focuses the exact target window using `NSRunningApplication.activate` + `AXRaise`.
    func raiseWindow(_ item: OpenWindowItem, hidePanel: (() -> Void)? = nil) {
        hidePanel?()
        guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated else { return }
        app.activate(options: [])
        guard AXIsProcessTrusted() else { return }
        let targetTitle = item.title
        let targetBounds = item.bounds
        let pid = item.pid
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.workerQueue.async {
                Self.raiseAXWindow(pid: pid, title: targetTitle, bounds: targetBounds)
            }
        }
    }

    // MARK: - Nonisolated CGWindowList & AX Helpers

    private nonisolated static func snapshotCGWindows(
        selfBundleID: String?,
        appMap: [pid_t: (name: String, bundleID: String?)],
        screenFrames: [(label: String, frame: CGRect)]
    ) -> [OpenWindowItem] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [OpenWindowItem] = []
        result.reserveCapacity(min(rawList.count, 32))
        var seenIDs = Set<String>()

        for info in rawList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            let pid = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let windowNumber = (info[kCGWindowNumber as String] as? Int) ?? 0
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? appMap[pid]?.name
            let bundleID = appMap[pid]?.bundleID
            let title = info[kCGWindowName as String] as? String

            var bounds = CGRect.zero
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
                CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds)
            }

            guard WindowSwitcherIndex.isValidWindow(
                layer: layer,
                alpha: alpha,
                bounds: bounds,
                ownerName: ownerName,
                title: title,
                bundleID: bundleID,
                selfBundleID: selfBundleID
            ), let cleanOwner = ownerName, let cleanTitle = title else {
                continue
            }

            let displayLabel = screenLabel(for: bounds, screens: screenFrames)
            let item = OpenWindowItem(
                windowNumber: windowNumber,
                pid: pid,
                appName: cleanOwner,
                appBundleID: bundleID,
                title: cleanTitle,
                displayLabel: displayLabel,
                bounds: bounds
            )
            if seenIDs.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    private nonisolated static func snapshotAXWindows(
        apps: [(pid: pid_t, name: String, bundleID: String?)],
        screenFrames: [(label: String, frame: CGRect)]
    ) -> [OpenWindowItem] {
        let deadline = Date().addingTimeInterval(0.08)
        var out: [OpenWindowItem] = []
        for app in apps {
            guard Date() < deadline else { break }
            let axApp = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.02)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
                  let windows = ref as? [AXUIElement] else {
                continue
            }
            for (idx, win) in windows.prefix(12).enumerated() {
                guard Date() < deadline else { break }
                AXUIElementSetMessagingTimeout(win, 0.015)
                var titleRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                      let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    continue
                }
                let frame = axFrame(of: win) ?? CGRect(x: 0, y: 0, width: 640, height: 400)
                guard frame.width >= 80, frame.height >= 50 else { continue }
                let label = screenLabel(for: frame, screens: screenFrames)
                out.append(OpenWindowItem(
                    windowNumber: 1_000_000 + Int(app.pid) * 16 + idx,
                    pid: app.pid,
                    appName: app.name,
                    appBundleID: app.bundleID,
                    title: title,
                    displayLabel: label,
                    bounds: frame
                ))
            }
        }
        return out
    }

    private nonisolated static func merge(
        cgWindows: [OpenWindowItem],
        axWindows: [OpenWindowItem]
    ) -> [OpenWindowItem] {
        var result = cgWindows
        var seen = Set(cgWindows.map { "\($0.pid):\($0.title.lowercased())" })
        for item in axWindows {
            let key = "\(item.pid):\(item.title.lowercased())"
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private nonisolated static func raiseAXWindow(pid: pid_t, title: String, bounds: CGRect) {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.08)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
              let windows = ref as? [AXUIElement], !windows.isEmpty else {
            return
        }
        var bestMatch: AXUIElement?
        for win in windows {
            AXUIElementSetMessagingTimeout(win, 0.04)
            var titleRef: CFTypeRef?
            let winTitle = (AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success)
                ? (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            if winTitle == title {
                bestMatch = win
                break
            }
            if bestMatch == nil, let frame = axFrame(of: win), bounds != .zero {
                if abs(frame.origin.x - bounds.origin.x) < 20 && abs(frame.origin.y - bounds.origin.y) < 20 {
                    bestMatch = win
                }
            }
        }
        guard let target = bestMatch ?? windows.first else { return }
        _ = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        _ = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
    }

    private nonisolated static func axFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private nonisolated static func screenLabel(
        for bounds: CGRect,
        screens: [(label: String, frame: CGRect)]
    ) -> String? {
        guard screens.count > 1 else { return nil }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        for screen in screens where !screen.label.isEmpty {
            if screen.frame.contains(center) {
                return screen.label
            }
        }
        return screens.first?.label.isEmpty == false ? screens.first?.label : nil
    }
}

typealias WindowSwitcher = WindowSwitcherService
