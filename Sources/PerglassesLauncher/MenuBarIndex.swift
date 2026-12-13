import Foundation
import PerglassesCore

/// Hard bounds for active-app AX menu bar snapshotting so sluggish apps (e.g., Electron)
/// never stall Quick Search or exhaust memory.
public struct MenuBarSnapshotLimits: Equatable, Sendable {
    public let maxDepth: Int
    public let maxItems: Int
    public let perCallTimeoutSeconds: Float
    public let totalBudgetSeconds: TimeInterval

    public static let `default` = MenuBarSnapshotLimits(
        maxDepth: 4,
        maxItems: 400,
        perCallTimeoutSeconds: 0.035,
        totalBudgetSeconds: 0.12
    )

    public init(
        maxDepth: Int = 4,
        maxItems: Int = 400,
        perCallTimeoutSeconds: Float = 0.035,
        totalBudgetSeconds: TimeInterval = 0.12
    ) {
        self.maxDepth = max(1, maxDepth)
        self.maxItems = max(1, maxItems)
        self.perCallTimeoutSeconds = max(0.005, perCallTimeoutSeconds)
        self.totalBudgetSeconds = max(0.01, totalBudgetSeconds)
    }
}

/// A single enabled leaf menu command discovered from the frontmost macOS application's menu bar.
public struct MenuBarCommand: Identifiable, Equatable, Sendable {
    public let id: String
    /// Leaf menu item title (e.g. `"Export as PDF…"`).
    public let title: String
    /// Top-level and intermediate submenu titles leading to `title` (e.g. `["File"]` or `["File", "Export"]`).
    public let breadcrumb: [String]
    /// Display name of the owning application (e.g. `"Preview"`).
    public let appName: String
    /// Bundle identifier of the owning application (e.g. `"com.apple.Preview"`).
    public let appBundleID: String?
    /// Process identifier of the owning application at snapshot time.
    public let appPID: Int32
    /// Formatted native macOS shortcut glyph string (e.g. `"⇧⌘E"`), if present.
    public let shortcutDisplay: String?
    /// Optional `AXIdentifier` for robust re-resolution on invoke.
    public let axIdentifier: String?
    /// Precomputed multilingual search keys for `title` (ellipsis-stripped).
    public let titleKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    /// Precomputed multilingual search keys for `breadcrumb + title` (e.g. `"File Export as PDF"`).
    public let fullPathKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    /// Precomputed normalized tokens across `breadcrumb + title`.
    public let pathTokens: [String]
    /// Precomputed normalized tokens of `title` alone.
    public let titleTokens: [String]

    public init(
        title: String,
        breadcrumb: [String],
        appName: String,
        appBundleID: String?,
        appPID: Int32,
        shortcutDisplay: String? = nil,
        axIdentifier: String? = nil
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBreadcrumb = breadcrumb
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.title = cleanTitle
        self.breadcrumb = cleanBreadcrumb
        self.appName = appName
        self.appBundleID = appBundleID
        self.appPID = appPID
        let cleanShortcut = shortcutDisplay?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortcutDisplay = (cleanShortcut?.isEmpty == false) ? cleanShortcut : nil
        let cleanAXID = axIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.axIdentifier = (cleanAXID?.isEmpty == false) ? cleanAXID : nil

        let ownerKey = appBundleID ?? "pid-\(appPID)"
        let pathKey = (cleanBreadcrumb + [cleanTitle]).joined(separator: "›")
        self.id = "menu:\(ownerKey):\(pathKey)"

        let normalizedTitle = MenuBarIndex.normalizeTitle(cleanTitle)
        let normalizedBreadcrumb = cleanBreadcrumb.map { MenuBarIndex.normalizeTitle($0) }
        let fullJoined = (normalizedBreadcrumb + [normalizedTitle]).filter { !$0.isEmpty }.joined(separator: " ")

        self.titleKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: normalizedTitle,
            aliases: cleanTitle == normalizedTitle ? [] : [cleanTitle]
        )
        self.fullPathKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: fullJoined,
            aliases: [normalizedTitle]
        )
        self.titleTokens = MenuBarIndex.tokens(of: normalizedTitle)
        self.pathTokens = MenuBarIndex.tokens(of: fullJoined)
    }

    /// Complete path segments from top-level menu bar item down to the leaf menu item.
    public var menuPath: [String] {
        breadcrumb + [title]
    }

    /// Breadcrumb string of parent menus joined with ` › ` (e.g. `"File › Export"`).
    public var parentBreadcrumbDisplay: String {
        breadcrumb.joined(separator: " › ")
    }

    /// Full breadcrumb string including leaf title (e.g. `"File › Export as PDF…"`).
    public var fullBreadcrumbDisplay: String {
        menuPath.joined(separator: " › ")
    }

    /// Compact row subtitle showing the frontmost app and parent menu path (e.g. `"Preview · File › Export"`).
    public var rowSubtitle: String {
        if breadcrumb.isEmpty {
            return appName
        }
        return "\(appName) · \(parentBreadcrumbDisplay)"
    }

    public static func == (lhs: MenuBarCommand, rhs: MenuBarCommand) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.breadcrumb == rhs.breadcrumb
            && lhs.appName == rhs.appName
            && lhs.appBundleID == rhs.appBundleID
            && lhs.appPID == rhs.appPID
            && lhs.shortcutDisplay == rhs.shortcutDisplay
            && lhs.axIdentifier == rhs.axIdentifier
    }
}

/// Formats macOS Accessibility menu item shortcut attributes (`AXMenuItemCmdChar`, `AXMenuItemCmdModifiers`,
/// `AXMenuItemCmdVirtualKey`, `AXMenuItemCmdGlyph`) into standard macOS keycap glyphs (`⌃⌥⇧⌘E`).
public nonisolated enum MenuBarShortcutFormatter {
    // AXMenuItemCmdModifiers bitmask constants (Carbon/AppKit AX specification):
    // bit 0 (1 << 0) = Shift
    // bit 1 (1 << 1) = Option
    // bit 2 (1 << 2) = Control
    // bit 3 (1 << 3) = No Command modifier (Command is IMPLIED unless bit 3 is set!)
    public static let shiftMask = 1 << 0
    public static let optionMask = 1 << 1
    public static let controlMask = 1 << 2
    public static let noCommandMask = 1 << 3

    /// Standard AXMenuItemCmdGlyph / Carbon Menu Glyph codes mapped to crisp macOS symbols.
    private static let glyphMap: [Int: String] = [
        2: "⇥",   // Tab right
        3: "⇤",   // Tab left
        4: "↩",   // Return
        9: "␣",   // Space
        10: "⌦",  // Delete right (Forward Delete)
        11: "↩",  // Return (classic)
        23: "⌫",  // Delete left (Backspace)
        27: "⎋",  // Escape
        28: "⌧",  // Clear
        98: "⇞",  // Page Up
        99: "↖",  // Home
        100: "←", // Left Arrow
        101: "→", // Right Arrow
        102: "↘", // End
        104: "↑", // Up Arrow
        106: "↓", // Down Arrow
        107: "⇟", // Page Down
        111: "F1", 112: "F2", 113: "F3", 114: "F4",
        115: "F5", 116: "F6", 117: "F7", 118: "F8",
        119: "F9", 120: "F10", 121: "F11", 122: "F12",
    ]

    /// Virtual key codes used by macOS menus when `AXMenuItemCmdChar` is empty.
    private static let virtualKeyMap: [Int: String] = [
        36: "↩", 48: "⇥", 49: "␣", 51: "⌫", 53: "⎋", 76: "⌤",
        115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    public static func format(
        cmdChar: String?,
        modifiers: Int?,
        virtualKey: Int? = nil,
        glyph: Int? = nil
    ) -> String? {
        let keyGlyph: String? = {
            if let cmdChar {
                let trimmed = cmdChar.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty {
                    switch trimmed {
                    case "\u{0008}", "\u{007F}": return "⌫"
                    case "\u{001B}": return "⎋"
                    case "\u{0009}": return "⇥"
                    case "\r", "\n": return "↩"
                    case " ": return "␣"
                    default: return trimmed.uppercased()
                    }
                }
            }
            if let glyph, let mapped = glyphMap[glyph] {
                return mapped
            }
            if let virtualKey, let mapped = virtualKeyMap[virtualKey] {
                return mapped
            }
            return nil
        }()

        guard let keyGlyph, !keyGlyph.isEmpty else { return nil }

        let mods = modifiers ?? 0
        var prefix = ""
        if (mods & controlMask) != 0 { prefix += "⌃" }
        if (mods & optionMask) != 0 { prefix += "⌥" }
        if (mods & shiftMask) != 0 { prefix += "⇧" }
        if (mods & noCommandMask) == 0 { prefix += "⌘" }
        return prefix + keyGlyph
    }
}

/// Pure, thread-safe menu bar parsing, filtering, and multilingual matching engine (`G6`).
public nonisolated enum MenuBarIndex {
    /// Strips trailing/embedded ellipses (`…` / `...`) and extra whitespace for consistent matching.
    public static func normalizeTitle(_ title: String) -> String {
        title
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns `true` when an AX menu node should be excluded from Quick Search (separators, disabled items,
    /// empty titles, or the system Apple menu ``).
    public static func isSkippable(
        title: String?,
        enabled: Bool,
        role: String? = nil,
        isTopLevelMenuBarItem: Bool = false
    ) -> Bool {
        guard enabled else { return true }
        if let role, role == "AXMenuItemSeparator" || role == "AXSeparator" {
            return true
        }
        guard let rawTitle = title else { return true }
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        // Separator lines sometimes appear as pure dashes/hyphens in non-native toolkits.
        if trimmed.allSatisfy({ $0 == "-" || $0 == "─" || $0 == "—" }) {
            return true
        }
        // Skip the macOS Apple menu ("Apple" / ) at top-level so system-wide boilerplate doesn't clutter app results.
        if isTopLevelMenuBarItem && (trimmed == "Apple" || trimmed == "\u{F8FF}") {
            return true
        }
        return false
    }

    /// Splits a normalized menu string into folded alphanumeric/script tokens.
    public static func tokens(of text: String) -> [String] {
        let folded = MultilingualSearchNormalizer.fold(text)
        guard !folded.isEmpty else { return [] }
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Matches active-app menu commands using `G1`'s `MultilingualSearchNormalizer` (diacritics, CJK S↔T,
    /// Pinyin/initials, Kana/Romaji, Hangul Choseong) plus multi-word title & breadcrumb token matching.
    public static func match(
        _ rawQuery: String,
        in commands: [MenuBarCommand],
        limit: Int = 6
    ) -> [MenuBarCommand] {
        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty, limit > 0, !commands.isEmpty else { return [] }

        // Require >= 2 characters for Latin queries (or >= 1 Han/Kana/Hangul character) so single-letter
        // app lookups like "s" or "f" are never flooded by dozens of menu items.
        let minLengthOK = prepared.folded.count >= 2
            || MultilingualSearchNormalizer.containsHanOrKana(prepared.folded)
            || MultilingualSearchNormalizer.containsHangul(prepared.folded)
        guard minLengthOK else { return [] }

        let queryTokens = prepared.folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }

        var scored: [(MenuBarCommand, Double)] = []
        scored.reserveCapacity(min(commands.count, 32))

        for command in commands {
            if let score = score(query: prepared, queryTokens: queryTokens, command: command) {
                scored.append((command, score))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            if lhs.0.title.count != rhs.0.title.count {
                return lhs.0.title.count < rhs.0.title.count
            }
            return lhs.0.fullBreadcrumbDisplay.localizedCaseInsensitiveCompare(rhs.0.fullBreadcrumbDisplay) == .orderedAscending
        }

        return Array(scored.prefix(limit).map(\.0))
    }

    /// Computes a deterministic relevance score for a single `MenuBarCommand`, or `nil` if it does not match.
    public static func score(
        query: MultilingualSearchNormalizer.PreparedQuery,
        queryTokens: [String],
        command: MenuBarCommand
    ) -> Double? {
        let q = query.folded
        let qc = query.compact
        var best: Double?

        func consider(_ candidate: Double) {
            if best == nil || candidate > best! { best = candidate }
        }

        // 1. Direct leaf title matches (highest priority)
        let titleKeys = command.titleKeys
        for folded in titleKeys.foldedNames {
            if folded == q {
                consider(130)
            } else if folded.hasPrefix(q) {
                consider(112 - Double(min(folded.count - q.count, 40)) * 0.15)
            } else if folded.contains(" " + q) {
                consider(98 - Double(min(folded.count - q.count, 40)) * 0.1)
            } else if q.count >= 2 && folded.contains(q) {
                consider(84 - Double(min(folded.count - q.count, 40)) * 0.1)
            }
        }

        if !qc.isEmpty {
            for compact in titleKeys.compactNames {
                if compact == qc {
                    consider(126)
                } else if compact.hasPrefix(qc) {
                    consider(106 - Double(min(compact.count - qc.count, 40)) * 0.1)
                } else if qc.count >= 2 && compact.contains(qc) {
                    consider(82)
                }
            }
        }

        // 2. Multilingual transliteration / Pinyin / Romaji / Hangul Choseong matching on title & full path
        if query.isChoseongOnly && !query.choseong.isEmpty {
            for cho in titleKeys.hangulChoseongs {
                if cho == query.choseong { consider(115) }
                else if cho.hasPrefix(query.choseong) { consider(96) }
                else if cho.contains(query.choseong) { consider(84) }
            }
        }

        if query.isASCIIAlphaNumeric && qc.count >= 2 {
            for latin in titleKeys.latinCompact {
                if latin == qc { consider(112) }
                else if latin.hasPrefix(qc) { consider(96) }
                else if qc.count >= 3 && latin.contains(qc) { consider(82) }
            }
            for spaced in titleKeys.latinSpaced {
                if spaced == q { consider(112) }
                else if spaced.hasPrefix(q) { consider(96) }
                else if spaced.contains(" " + q) { consider(86) }
            }
            for initStr in titleKeys.initials {
                if initStr == qc { consider(98) }
                else if qc.count >= 2 && initStr.hasPrefix(qc) { consider(86) }
            }
        }

        // 3. Multi-word token matching across leaf title ("export pdf" -> "Export as PDF…")
        if queryTokens.count >= 2 {
            if allTokensMatch(queryTokens, against: command.titleTokens) {
                consider(108 - Double(min(command.title.count, 50)) * 0.1)
            } else if allTokensMatch(queryTokens, against: command.pathTokens) {
                // Breadcrumb + title match ("file export", "window pin tab")
                consider(94 - Double(min(command.fullBreadcrumbDisplay.count, 60)) * 0.1)
            }
        } else if queryTokens.count == 1, let single = queryTokens.first {
            // Single token matching a breadcrumb or full-path transliteration ("file" or Pinyin of submenu)
            if command.fullPathKeys.primaryFolded == q {
                consider(110)
            } else if command.fullPathKeys.primaryFolded.hasPrefix(q) {
                consider(82)
            } else if query.isASCIIAlphaNumeric && qc.count >= 2 {
                if command.fullPathKeys.latinCompact.contains(where: { $0.hasPrefix(qc) })
                    || command.fullPathKeys.latinSpaced.contains(where: { $0.hasPrefix(q) || $0.contains(" " + q) }) {
                    consider(80)
                }
            }
            // Check exact word hit in titleTokens
            if command.titleTokens.contains(single) {
                consider(96)
            }
        }

        // Bonus for commands with a native shortcut when scores tie closely (slight preference for primary actions)
        if let current = best, command.shortcutDisplay != nil {
            best = current + 1.5
        }

        return best
    }

    private static func allTokensMatch(_ queryTokens: [String], against targetTokens: [String]) -> Bool {
        guard !queryTokens.isEmpty, !targetTokens.isEmpty else { return false }
        for qt in queryTokens {
            let matched = targetTokens.contains { tt in
                tt == qt || tt.hasPrefix(qt) || (qt.count >= 3 && tt.contains(qt))
            }
            if !matched { return false }
        }
        return true
    }
}
