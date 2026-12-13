import CoreGraphics
import Foundation

/// Native human-only window layout actions (Rectangle replacement — NEVER exposed to MCP).
public enum WindowAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case firstThird
    case centerThird
    case lastThird
    case firstTwoThirds
    case lastTwoThirds
    case center
    case almostMaximize
    case maximize
    case restore
    case nextDisplay
    case previousDisplay

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .topHalf: "Top Half"
        case .bottomHalf: "Bottom Half"
        case .topLeft: "Top Left Quarter"
        case .topRight: "Top Right Quarter"
        case .bottomLeft: "Bottom Left Quarter"
        case .bottomRight: "Bottom Right Quarter"
        case .firstThird: "First Third"
        case .centerThird: "Center Third"
        case .lastThird: "Last Third"
        case .firstTwoThirds: "First Two Thirds"
        case .lastTwoThirds: "Last Two Thirds"
        case .center: "Center Window"
        case .almostMaximize: "Almost Maximize"
        case .maximize: "Maximize"
        case .restore: "Restore Window"
        case .nextDisplay: "Next Display"
        case .previousDisplay: "Previous Display"
        }
    }

    public var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .firstThird: "rectangle.leadingthird.inset.filled"
        case .centerThird: "rectangle.center.inset.filled"
        case .lastThird: "rectangle.trailingthird.inset.filled"
        case .firstTwoThirds: "rectangle.lefthalf.inset.filled"
        case .lastTwoThirds: "rectangle.righthalf.inset.filled"
        case .center: "rectangle.center.inset.filled"
        case .almostMaximize: "rectangle.inset.filled"
        case .maximize: "rectangle.fill"
        case .restore: "arrow.uturn.backward.square"
        case .nextDisplay: "display.2"
        case .previousDisplay: "display.2"
        }
    }

    public var keywords: [String] {
        switch self {
        case .leftHalf: ["left", "half", "snap left", "tile left", "window left"]
        case .rightHalf: ["right", "half", "snap right", "tile right", "window right"]
        case .topHalf: ["top", "half", "upper"]
        case .bottomHalf: ["bottom", "half", "lower"]
        case .topLeft: ["top left", "quarter", "corner"]
        case .topRight: ["top right", "quarter", "corner"]
        case .bottomLeft: ["bottom left", "quarter", "corner"]
        case .bottomRight: ["bottom right", "quarter", "corner"]
        case .firstThird: ["first third", "left third", "third"]
        case .centerThird: ["center third", "middle third", "third"]
        case .lastThird: ["last third", "right third", "third"]
        case .firstTwoThirds: ["first two thirds", "two thirds", "left two thirds"]
        case .lastTwoThirds: ["last two thirds", "two thirds", "right two thirds"]
        case .center: ["center", "middle", "window center"]
        case .almostMaximize: ["almost", "maximize", "large"]
        case .maximize: ["maximize", "full", "expand", "zoom", "window maximize"]
        case .restore: ["restore", "undo", "previous size", "window restore"]
        case .nextDisplay: ["next display", "next monitor", "next screen", "move display"]
        case .previousDisplay: ["previous display", "prev display", "previous monitor", "previous screen"]
        }
    }

    /// Rectangle-compatible standard default shortcuts (⌃⌥ + key).
    public var defaultShortcut: String? {
        switch self {
        case .leftHalf: "ctrl+opt+left"
        case .rightHalf: "ctrl+opt+right"
        case .topHalf: "ctrl+opt+up"
        case .bottomHalf: "ctrl+opt+down"
        case .topLeft: "ctrl+opt+u"
        case .topRight: "ctrl+opt+i"
        case .bottomLeft: "ctrl+opt+j"
        case .bottomRight: "ctrl+opt+k"
        case .firstThird: "ctrl+opt+d"
        case .centerThird: "ctrl+opt+f"
        case .lastThird: "ctrl+opt+g"
        case .firstTwoThirds: "ctrl+opt+e"
        case .lastTwoThirds: "ctrl+opt+t"
        case .center: "ctrl+opt+c"
        case .almostMaximize: nil
        case .maximize: "ctrl+opt+return"
        case .restore: "ctrl+opt+delete"
        case .nextDisplay: "ctrl+opt+cmd+right"
        case .previousDisplay: "ctrl+opt+cmd+left"
        }
    }

    /// Rectangle's "Recommended" (Spectacle / alternate) default shortcuts.
    public var alternateDefaultShortcut: String? {
        switch self {
        case .leftHalf: "opt+cmd+left"
        case .rightHalf: "opt+cmd+right"
        case .topHalf: "opt+cmd+up"
        case .bottomHalf: "opt+cmd+down"
        case .topLeft: "ctrl+cmd+left"
        case .topRight: "ctrl+cmd+right"
        case .bottomLeft: "ctrl+shift+cmd+left"
        case .bottomRight: "ctrl+shift+cmd+right"
        case .firstThird: "ctrl+opt+left"
        case .centerThird: "ctrl+opt+up"
        case .lastThird: "ctrl+opt+right"
        case .firstTwoThirds: "ctrl+opt+e"
        case .lastTwoThirds: "ctrl+opt+t"
        case .center: "opt+cmd+c"
        case .almostMaximize: nil
        case .maximize: "opt+cmd+f"
        case .restore: "opt+cmd+z"
        case .nextDisplay: "ctrl+opt+cmd+right"
        case .previousDisplay: "ctrl+opt+cmd+left"
        }
    }
}

/// Display geometry snapshot in AppKit coordinates (bottom-left origin of primary display).
public struct WindowScreen: Equatable, Sendable {
    public let id: String
    public let fullFrame: CGRect
    public let visibleFrame: CGRect

    public init(id: String, fullFrame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.fullFrame = fullFrame
        self.visibleFrame = visibleFrame
    }
}

/// Pure, headless window frame geometry engine (100% unit-testable without AppKit or Accessibility).
public nonisolated enum WindowLayoutEngine {
    private static let frameMatchTolerance: CGFloat = 4.0

    /// Converts an AppKit bottom-left `CGRect` to a Quartz/AX top-left `CGRect` given the primary display height.
    public static func appKitToQuartz(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    /// Converts a Quartz/AX top-left `CGRect` to an AppKit bottom-left `CGRect` given the primary display height.
    public static func quartzToAppKit(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    /// Computes the target AppKit frame for `action`, supporting gaps, multi-display movement, and repeat cycling.
    /// Returns `nil` for `.restore` (handled by `WindowManager`'s per-window undo stack) or when no target display exists.
    public static func targetFrame(
        for action: WindowAction,
        currentFrame: CGRect,
        on screen: WindowScreen,
        allScreens: [WindowScreen],
        gap: CGFloat = 0,
        cycleOnRepeat: Bool = false
    ) -> CGRect? {
        let g = max(0, gap)
        let vis = screen.visibleFrame
        let effectiveAction = cycleOnRepeat
            ? nextCycledAction(for: action, currentFrame: currentFrame, on: screen, gap: g)
            : action

        switch effectiveAction {
        case .restore:
            return nil
        case .nextDisplay, .previousDisplay:
            guard allScreens.count > 1,
                  let idx = allScreens.firstIndex(where: { $0.id == screen.id }) else { return nil }
            let delta = effectiveAction == .nextDisplay ? 1 : -1
            let nextIdx = (idx + delta + allScreens.count) % allScreens.count
            return moveFrame(currentFrame, from: screen.visibleFrame, to: allScreens[nextIdx].visibleFrame, gap: g)
        case .center:
            let w = min(currentFrame.width, max(100, vis.width - 2 * g))
            let h = min(currentFrame.height, max(100, vis.height - 2 * g))
            return CGRect(
                x: (vis.minX + (vis.width - w) / 2).rounded(),
                y: (vis.minY + (vis.height - h) / 2).rounded(),
                width: w.rounded(),
                height: h.rounded()
            )
        case .almostMaximize:
            let w = ((vis.width - 2 * g) * 0.90).rounded()
            let h = ((vis.height - 2 * g) * 0.90).rounded()
            return CGRect(
                x: (vis.minX + (vis.width - w) / 2).rounded(),
                y: (vis.minY + (vis.height - h) / 2).rounded(),
                width: w,
                height: h
            )
        default:
            return fixedFrame(for: effectiveAction, in: vis, gap: g)
        }
    }

    /// Convenience wrapper that accepts and returns Quartz/AX top-left coordinates.
    public static func targetQuartzFrame(
        for action: WindowAction,
        currentQuartzFrame: CGRect,
        on screen: WindowScreen,
        allScreens: [WindowScreen],
        primaryScreenHeight: CGFloat,
        gap: CGFloat = 0,
        cycleOnRepeat: Bool = false
    ) -> CGRect? {
        let appKitCurrent = quartzToAppKit(currentQuartzFrame, primaryScreenHeight: primaryScreenHeight)
        guard let appKitTarget = targetFrame(
            for: action,
            currentFrame: appKitCurrent,
            on: screen,
            allScreens: allScreens,
            gap: gap,
            cycleOnRepeat: cycleOnRepeat
        ) else { return nil }
        return appKitToQuartz(appKitTarget, primaryScreenHeight: primaryScreenHeight)
    }

    /// Detects drag-to-screen-edge snap zone in AppKit coordinates.
    public static func snapZoneAction(
        for cursorAppKit: CGPoint,
        on screen: WindowScreen,
        edgeThreshold: CGFloat = 12,
        cornerSize: CGFloat = 80
    ) -> WindowAction? {
        let frame = screen.visibleFrame
        let nearLeft = cursorAppKit.x <= frame.minX + edgeThreshold
        let nearRight = cursorAppKit.x >= frame.maxX - edgeThreshold
        let nearTop = cursorAppKit.y >= frame.maxY - edgeThreshold
        let nearBottom = cursorAppKit.y <= frame.minY + edgeThreshold

        let inTopBand = cursorAppKit.y >= frame.maxY - cornerSize
        let inBottomBand = cursorAppKit.y <= frame.minY + cornerSize
        let inLeftBand = cursorAppKit.x <= frame.minX + cornerSize
        let inRightBand = cursorAppKit.x >= frame.maxX - cornerSize

        if (nearLeft && inTopBand) || (nearTop && inLeftBand) { return .topLeft }
        if (nearRight && inTopBand) || (nearTop && inRightBand) { return .topRight }
        if (nearLeft && inBottomBand) || (nearBottom && inLeftBand) { return .bottomLeft }
        if (nearRight && inBottomBand) || (nearBottom && inRightBand) { return .bottomRight }
        if nearTop { return .maximize }
        if nearLeft { return .leftHalf }
        if nearRight { return .rightHalf }
        if nearBottom { return .bottomHalf }
        return nil
    }

    /// Finds which screen contains the largest overlap with `appKitFrame` (fallback: first screen).
    public static func screen(containing appKitFrame: CGRect, in screens: [WindowScreen]) -> WindowScreen? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: appKitFrame.midX, y: appKitFrame.midY)
        if let direct = screens.first(where: { $0.fullFrame.contains(center) }) {
            return direct
        }
        return screens.max { a, b in
            let ia = a.fullFrame.intersection(appKitFrame)
            let ib = b.fullFrame.intersection(appKitFrame)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        } ?? screens.first
    }

    // MARK: - Internal Geometry Helpers

    private static func fixedFrame(for action: WindowAction, in vis: CGRect, gap g: CGFloat) -> CGRect {
        let usableW = max(100, vis.width - 2 * g)
        let usableH = max(100, vis.height - 2 * g)
        let x0 = vis.minX + g
        let y0 = vis.minY + g

        let halfW = ((usableW - g) / 2).rounded(.down)
        let rightW = usableW - g - halfW
        let halfH = ((usableH - g) / 2).rounded(.down)
        let topH = usableH - g - halfH

        let thirdW = ((usableW - 2 * g) / 3).rounded(.down)
        let lastThirdW = usableW - 2 * g - 2 * thirdW
        let twoThirdsW = thirdW * 2 + g
        let lastTwoThirdsW = thirdW + lastThirdW + g

        switch action {
        case .maximize:
            return CGRect(x: x0, y: y0, width: usableW, height: usableH)
        case .leftHalf:
            return CGRect(x: x0, y: y0, width: halfW, height: usableH)
        case .rightHalf:
            return CGRect(x: x0 + halfW + g, y: y0, width: rightW, height: usableH)
        case .bottomHalf:
            return CGRect(x: x0, y: y0, width: usableW, height: halfH)
        case .topHalf:
            return CGRect(x: x0, y: y0 + halfH + g, width: usableW, height: topH)
        case .topLeft:
            return CGRect(x: x0, y: y0 + halfH + g, width: halfW, height: topH)
        case .topRight:
            return CGRect(x: x0 + halfW + g, y: y0 + halfH + g, width: rightW, height: topH)
        case .bottomLeft:
            return CGRect(x: x0, y: y0, width: halfW, height: halfH)
        case .bottomRight:
            return CGRect(x: x0 + halfW + g, y: y0, width: rightW, height: halfH)
        case .firstThird:
            return CGRect(x: x0, y: y0, width: thirdW, height: usableH)
        case .centerThird:
            return CGRect(x: x0 + thirdW + g, y: y0, width: thirdW, height: usableH)
        case .lastThird:
            return CGRect(x: x0 + 2 * thirdW + 2 * g, y: y0, width: lastThirdW, height: usableH)
        case .firstTwoThirds:
            return CGRect(x: x0, y: y0, width: twoThirdsW, height: usableH)
        case .lastTwoThirds:
            return CGRect(x: x0 + thirdW + g, y: y0, width: lastTwoThirdsW, height: usableH)
        case .center, .almostMaximize, .restore, .nextDisplay, .previousDisplay:
            return CGRect(x: x0, y: y0, width: usableW, height: usableH)
        }
    }

    private static func nextCycledAction(
        for action: WindowAction,
        currentFrame: CGRect,
        on screen: WindowScreen,
        gap g: CGFloat
    ) -> WindowAction {
        let cycle: [WindowAction]?
        switch action {
        case .leftHalf: cycle = [.leftHalf, .firstTwoThirds, .firstThird]
        case .rightHalf: cycle = [.rightHalf, .lastTwoThirds, .lastThird]
        default: cycle = nil
        }
        guard let cycle else { return action }
        for (idx, candidate) in cycle.enumerated() {
            let candidateRect = fixedFrame(for: candidate, in: screen.visibleFrame, gap: g)
            if framesApproximatelyEqual(currentFrame, candidateRect) {
                return cycle[(idx + 1) % cycle.count]
            }
        }
        return action
    }

    private static func framesApproximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.origin.x - b.origin.x) <= frameMatchTolerance
            && abs(a.origin.y - b.origin.y) <= frameMatchTolerance
            && abs(a.width - b.width) <= frameMatchTolerance
            && abs(a.height - b.height) <= frameMatchTolerance
    }

    private static func moveFrame(
        _ frame: CGRect,
        from src: CGRect,
        to dst: CGRect,
        gap g: CGFloat
    ) -> CGRect {
        let relX = src.width > 0 ? (frame.minX - src.minX) / src.width : 0
        let relY = src.height > 0 ? (frame.minY - src.minY) / src.height : 0
        let relW = src.width > 0 ? frame.width / src.width : 0.5
        let relH = src.height > 0 ? frame.height / src.height : 0.5

        let maxW = max(100, dst.width - 2 * g)
        let maxH = max(100, dst.height - 2 * g)
        let newW = min(maxW, (dst.width * relW).rounded())
        let newH = min(maxH, (dst.height * relH).rounded())
        let rawX = dst.minX + (dst.width * relX).rounded()
        let rawY = dst.minY + (dst.height * relY).rounded()
        let clampedX = min(max(dst.minX + g, rawX), dst.maxX - g - newW)
        let clampedY = min(max(dst.minY + g, rawY), dst.maxY - g - newH)
        return CGRect(x: clampedX, y: clampedY, width: newW, height: newH)
    }
}

// MARK: - Synced Window Shortcuts Configuration (`window_shortcuts.json`)

public struct WindowShortcutsConfig: Codable, Equatable, Sendable {
    public var shortcuts: [String: String]
    public var windowGap: Double
    public var cycleOnRepeat: Bool
    public var ignoredBundleIDs: [String]

    public init(
        shortcuts: [String: String] = Self.defaultShortcuts,
        windowGap: Double = 0,
        cycleOnRepeat: Bool = true,
        ignoredBundleIDs: [String] = []
    ) {
        self.shortcuts = shortcuts
        self.windowGap = windowGap.isFinite ? max(0, min(windowGap, 48)) : 0
        self.cycleOnRepeat = cycleOnRepeat
        self.ignoredBundleIDs = ignoredBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case shortcuts, windowGap, cycleOnRepeat, ignoredBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shortcuts = (try c.decodeIfPresent([String: String].self, forKey: .shortcuts)) ?? Self.defaultShortcuts
        let rawGap = (try c.decodeIfPresent(Double.self, forKey: .windowGap)) ?? 0
        windowGap = rawGap.isFinite ? max(0, min(rawGap, 48)) : 0
        cycleOnRepeat = (try c.decodeIfPresent(Bool.self, forKey: .cycleOnRepeat)) ?? true
        ignoredBundleIDs = (try c.decodeIfPresent([String].self, forKey: .ignoredBundleIDs)) ?? []
    }

    public static var defaultShortcuts: [String: String] {
        var map: [String: String] = [:]
        for action in WindowAction.allCases {
            if let spec = action.defaultShortcut {
                map[action.rawValue] = spec
            }
        }
        return map
    }

    public func shortcutSpec(for action: WindowAction) -> String? {
        guard let raw = shortcuts[action.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    public mutating func setShortcut(_ spec: String?, for action: WindowAction) {
        if let spec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty {
            shortcuts[action.rawValue] = spec
        } else {
            shortcuts.removeValue(forKey: action.rawValue)
        }
    }

    public static func load(from syncDirectory: URL) -> WindowShortcutsConfig {
        let url = syncDirectory.appendingPathComponent("window_shortcuts.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WindowShortcutsConfig.self, from: data) else {
            return WindowShortcutsConfig()
        }
        return decoded
    }

    public func save(to syncDirectory: URL) throws {
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true)
        let url = syncDirectory.appendingPathComponent("window_shortcuts.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - 1-Click Rectangle UserDefaults Importer (`com.knollsoft.Rectangle`)

public nonisolated enum RectangleDefaultsImporter {
    public static let rectangleSuiteName = "com.knollsoft.Rectangle"

    /// Reads `UserDefaults(suiteName: "com.knollsoft.Rectangle")` and maps active Rectangle shortcuts to `WindowAction`.
    /// Returns `nil` if Rectangle preferences are not present on this Mac.
    public static func importFromUserDefaults() -> (shortcuts: [String: String], importedCount: Int)? {
        guard let suite = UserDefaults(suiteName: rectangleSuiteName) else { return nil }
        let dict = suite.dictionaryRepresentation()
        // Verify Rectangle actually has at least one known preference key before claiming an import.
        let hasRectangleKey = WindowAction.allCases.contains { dict[$0.rawValue] != nil }
            || dict["alternateDefaultShortcuts"] != nil
            || dict["launchOnLogin"] != nil
            || dict["gapSize"] != nil
        guard hasRectangleKey else { return nil }
        let parsed = parse(dictionary: dict)
        return (parsed, parsed.count)
    }

    /// Pure parser for a Rectangle UserDefaults dictionary (100% unit-testable).
    /// Respects `alternateDefaultShortcuts`, custom `{"keyCode": ..., "modifierFlags": ...}` overrides,
    /// and explicitly cleared shortcuts (`{}` empty dictionary removes the default binding).
    public static func parse(dictionary: [String: Any]) -> [String: String] {
        let useAlternate = (dictionary["alternateDefaultShortcuts"] as? Bool) ?? false
        var result: [String: String] = [:]

        for action in WindowAction.allCases {
            if let def = useAlternate ? action.alternateDefaultShortcut : action.defaultShortcut {
                result[action.rawValue] = def
            }
        }

        for action in WindowAction.allCases {
            guard let rawObj = dictionary[action.rawValue] else { continue }
            if let entry = rawObj as? [String: Any] {
                if entry.isEmpty {
                    // Explicitly cleared in Rectangle
                    result.removeValue(forKey: action.rawValue)
                } else if let keyCode = entry["keyCode"] as? Int,
                          let modFlags = entry["modifierFlags"] as? Int,
                          let spec = Self.keySpec(keyCode: keyCode, cocoaModifiers: modFlags) {
                    result[action.rawValue] = spec
                } else {
                    // Unsupported custom binding in Rectangle: do NOT silently fall back to a different default chord.
                    result.removeValue(forKey: action.rawValue)
                }
            }
        }

        return result
    }

    /// Maps an Apple virtual keyCode + Cocoa modifier mask to a canonical KeyCombo spec.
    public static func keySpec(keyCode: Int, cocoaModifiers: Int) -> String? {
        guard let keyName = virtualKeyNames[keyCode] else { return nil }
        var parts: [String] = []
        if cocoaModifiers & (1 << 18) != 0 { parts.append("ctrl") }
        if cocoaModifiers & (1 << 19) != 0 { parts.append("opt") }
        if cocoaModifiers & (1 << 17) != 0 { parts.append("shift") }
        if cocoaModifiers & (1 << 20) != 0 { parts.append("cmd") }
        let isFunctionKey = keyName.hasPrefix("f") && keyName.count >= 2 && Int(keyName.dropFirst()) != nil
        guard !parts.isEmpty || isFunctionKey else { return nil }
        parts.append(keyName)
        return parts.joined(separator: "+")
    }

    private static let virtualKeyNames: [Int: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "equal", 25: "9", 26: "7", 27: "minus",
        28: "8", 29: "0", 30: "bracketright", 31: "o", 32: "u", 33: "bracketleft", 34: "i",
        35: "p", 36: "return", 37: "l", 38: "j", 39: "quote", 40: "k", 41: "semicolon",
        42: "backslash", 43: "comma", 44: "slash", 45: "n", 46: "m", 47: "period", 48: "tab",
        49: "space", 50: "grave", 51: "delete", 53: "escape", 76: "return",
        96: "f5", 97: "f6", 98: "f7", 99: "f3", 100: "f8", 101: "f9", 103: "f11",
        109: "f10", 111: "f12", 117: "forwarddelete", 118: "f4", 120: "f2", 122: "f1",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]
}
