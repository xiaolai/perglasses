import Foundation
import PerglassesCore

// MARK: - macOS 26/27 Tahoe Empty-Bar Quick Browse Modes (`G11`)

/// Focused browse modes triggered via `⌘1`–`⌘4` inside Quick Search (Apps, Files, Actions, Clipboard).
public enum QuickBrowseMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case apps       // ⌘1
    case files      // ⌘2
    case actions    // ⌘3
    case clipboard  // ⌘4

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .apps: "Apps"
        case .files: "Files"
        case .actions: "Actions"
        case .clipboard: "Clipboard"
        }
    }

    public var symbol: String {
        switch self {
        case .apps: "square.grid.2x2.fill"
        case .files: "doc.text.fill"
        case .actions: "bolt.fill"
        case .clipboard: "doc.on.clipboard.fill"
        }
    }

    public var shortcutLabel: String {
        switch self {
        case .apps: "⌘1"
        case .files: "⌘2"
        case .actions: "⌘3"
        case .clipboard: "⌘4"
        }
    }

    public var searchPlaceholder: String {
        switch self {
        case .apps: "Filter apps & System Settings…"
        case .files: "Filter recent & indexed files…"
        case .actions: "Filter workflows, shortcuts & commands…"
        case .clipboard: "Filter clipboard & snippets…"
        }
    }

    public static func fromCommandDigit(_ digit: Int) -> QuickBrowseMode? {
        switch digit {
        case 1: .apps
        case 2: .files
        case 3: .actions
        case 4: .clipboard
        default: nil
        }
    }
}

/// Pure, testable state machine for `⌘1`–`⌘4` Quick Browse Mode transitions vs. existing media scopes.
public nonisolated enum QuickBrowseModeStateMachine {
    public enum CommandDigitAction: Equatable, Sendable {
        case setBrowseMode(QuickBrowseMode?)
        case delegateToMediaScope
        case delegateToClipboardQuickPaste(Int)
    }

    /// Resolves a `⌘1`–`⌘9` keypress cleanly without breaking dedicated Clipboard quick-paste or active media scopes.
    public static func resolveCommandDigit(
        _ digit: Int,
        isDedicatedClipboardMode: Bool,
        activeMediaScope: Bool,
        currentBrowseMode: QuickBrowseMode?,
        queryIsEmpty: Bool
    ) -> CommandDigitAction {
        if isDedicatedClipboardMode {
            return .delegateToClipboardQuickPaste(digit - 1)
        }
        if activeMediaScope {
            return .delegateToMediaScope
        }
        // In Quick Search unified mode: `⌘1`–`⌘4` switch Quick Browse Modes whenever query is empty
        // OR a Quick Browse Mode is already active. Pressing the active mode's shortcut toggles back to All.
        if (queryIsEmpty || currentBrowseMode != nil), let target = QuickBrowseMode.fromCommandDigit(digit) {
            return .setBrowseMode(currentBrowseMode == target ? nil : target)
        }
        return .delegateToMediaScope
    }

    /// `Esc` or `Backspace` on an empty query exits the active Quick Browse Mode back to All mode.
    public static func exitOnEmptyBackspace(currentBrowseMode: QuickBrowseMode?, query: String) -> QuickBrowseMode? {
        guard currentBrowseMode != nil, query.isEmpty else { return currentBrowseMode }
        return nil
    }
}

// MARK: - Contextual `Tab` Planner (`G11`)

/// Deterministic outcome of pressing `Tab` inside Quick Search.
public enum ContextualTabOutcome: Equatable, Sendable {
    case closeActionPalette
    case openActionPalette
    case autocompleteQuery(String)
    case noOp
}

/// Pure, testable contextual `Tab` planner:
/// 1. Closes Action Palette if already open.
/// 2. In Path Navigator (`~/` or `/`), completes the selected directory/file path segment.
/// 3. On a bare keyword prefix (when not navigated into results), expands with trailing space or `:`.
/// 4. On any highlighted result row with actions, opens the `⌘K` Action Palette!
public nonisolated enum ContextualTabPlanner {
    private static let colonKeywords: Set<String> = ["clip", "code", "sem"]
    private static let spaceKeywords: Set<String> = [
        "g", "ai", "gai", "gh", "wiki", "yt", "mdn", "ddg",
        "d", "cb", "ipa", "sym", "snip", "b64", "b64d", "url", "urld", "json",
        "win", "window", "vol",
    ]

    public static func plan(
        rawQuery: String,
        isActionPaletteOpen: Bool,
        hasSelectedEntryWithActions: Bool,
        navigatedIntoResults: Bool,
        selectedPathTildeString: String?,
        selectedPathIsDirectory: Bool,
        extraKeywords: Set<String> = []
    ) -> ContextualTabOutcome {
        if isActionPaletteOpen {
            return .closeActionPalette
        }

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Path Navigator completion (`~/Doc` -> `~/Documents/`)
        if PathNavigator.isPathQuery(trimmed), let selectedPath = selectedPathTildeString {
            let target = selectedPathIsDirectory
                ? (selectedPath.hasSuffix("/") ? selectedPath : selectedPath + "/")
                : selectedPath
            if target != trimmed {
                return .autocompleteQuery(target)
            }
            return hasSelectedEntryWithActions ? .openActionPalette : .noOp
        }

        // 2. Bare keyword prefix expansion (only before trailing whitespace and before arrow navigation)
        if !navigatedIntoResults,
           !rawQuery.hasSuffix(" "),
           !rawQuery.hasSuffix(":"),
           !trimmed.isEmpty,
           !trimmed.contains(" ") {
            let lower = trimmed.lowercased()
            if colonKeywords.contains(lower) {
                return .autocompleteQuery("\(lower):")
            }
            if spaceKeywords.contains(lower) || extraKeywords.contains(lower) {
                return .autocompleteQuery("\(trimmed) ")
            }
        }

        // 3. Open Action Palette on any highlighted result row
        if hasSelectedEntryWithActions {
            return .openActionPalette
        }

        return .noOp
    }
}

// MARK: - `⌘`-Held Path Footer Formatter (`G11`)

/// Formats a crisp single-line footer string while holding `⌘` on a selected file, folder, or app.
public nonisolated enum CommandPathFooterFormatter {
    public static func format(
        path: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        fileSizeBytes: Int64? = nil,
        modifiedTimestamp: TimeInterval? = nil,
        isDirectory: Bool = false,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        let displayPath = abbreviatedTildePath(path, homeDirectory: homeDirectory)
        var parts: [String] = [displayPath]

        if !isDirectory, let bytes = fileSizeBytes, bytes >= 0 {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
            parts.append(formatter.string(fromByteCount: bytes))
        }

        if let ts = modifiedTimestamp, ts > 0 {
            let date = Date(timeIntervalSince1970: ts)
            let df = DateFormatter()
            df.locale = locale
            df.dateStyle = .medium
            df.timeStyle = .none
            parts.append(df.string(from: date))
        }

        return parts.joined(separator: " · ")
    }

    public static func abbreviatedTildePath(_ path: String, homeDirectory: String) -> String {
        guard !homeDirectory.isEmpty else { return path }
        let normalizedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if path == normalizedHome {
            return "~"
        }
        if path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }
}
