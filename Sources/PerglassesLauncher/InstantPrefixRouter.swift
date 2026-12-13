import CoreFoundation
import Foundation

/// Shared exclusive-prefix router for Quick Search (`LauncherServices` + `SearchPanelController`).
///
/// Only explicitly delimited prefixes (`clip:`, `cb `, `ipa:`, `ipa `, `sym:`, `sym `, `snip:`, `snip `,
/// `win `, `win:`, `window `, `window:`, `windows `, `windows:`, `窗口 `, `窗口:`, `視窗 `, `d `, `~/`, `/`)
/// enter dedicated exclusive mode and suppress FTS5/Spotlight/Quick Keys.
/// Bare words (`win`, `window`, `windows`, `snip`, `ipa`, `sym`, `窗口`, `視窗`) remain non-exclusive so
/// Quick Keys, `.screenshotSelection` (`"snip"`), and indexed files/apps are never shadowed.
public nonisolated enum InstantPrefixRouter {
    public enum DedicatedRoute: Equatable, Sendable {
        case openWindows(filter: String)
        case clipboard(filter: String)
        case path(query: String)
        case symbols(filter: String, isIPA: Bool)
        case snippets(filter: String)
        case dictionary(word: String)
    }

    private static let windowExclusivePrefixes: [String] = [
        "window ", "window:", "windows ", "windows:", "win ", "win:",
        "窗口 ", "窗口:", "視窗 ", "視窗:",
    ]

    /// Resolves an explicitly delimited dedicated instant route, or `nil` for general unified queries
    /// (including bare words like `"win"`, `"window"`, `"snip"`, `"ipa"`, `"sym"`).
    public static func dedicatedRoute(for rawQuery: String) -> DedicatedRoute? {
        // Trim leading whitespace and newlines, but preserve a single trailing space so `"win "` / `"snip "`
        // (including Tab-expanded prefixes) still activate dedicated mode while bare `"win"` / `"snip"` do not.
        let withoutLeading = rawQuery.drop(while: { $0.isWhitespace || $0.isNewline })
        let cleaned = String(withoutLeading.reversed().drop(while: \.isNewline).reversed())
        guard !cleaned.isEmpty else { return nil }

        let lower = cleaned.lowercased()

        // 1. Explicit window switcher (`win `, `win:`, `window `, `window:`, `windows `, `窗口 `, etc.)
        for prefix in windowExclusivePrefixes where lower.hasPrefix(prefix) {
            let rest = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .openWindows(filter: rest)
        }

        // 2. Explicit clipboard (`clip:`, `cb `)
        if lower == "clip:" || lower.hasPrefix("clip:") {
            let rest = String(cleaned.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .clipboard(filter: rest)
        }
        if lower.hasPrefix("cb ") {
            let rest = String(cleaned.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .clipboard(filter: rest)
        }

        // 3. Explicit POSIX path navigation (`~`, `~/...`, `/...`)
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if PathNavigator.isPathQuery(trimmed) {
            return .path(query: trimmed)
        }

        // 4. Explicit symbols / IPA (`ipa `, `ipa:`, `sym `, `sym:`)
        if lower.hasPrefix("ipa:") || lower.hasPrefix("ipa ") {
            let rest = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .symbols(filter: rest, isIPA: true)
        }
        if lower.hasPrefix("sym:") || lower.hasPrefix("sym ") {
            let rest = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .symbols(filter: rest, isIPA: false)
        }

        // 5. Explicit snippets (`snip `, `snip:`)
        if lower.hasPrefix("snip:") || lower.hasPrefix("snip ") {
            let rest = String(cleaned.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .snippets(filter: rest)
        }

        // 6. Explicit dictionary (`d <word>`)
        if lower.hasPrefix("d ") {
            let word = String(cleaned.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty {
                return .dictionary(word: word)
            }
        }

        return nil
    }

    /// True ONLY for explicitly delimited instant prefixes that should suppress FTS5/Spotlight/semantic search.
    public static func isDedicatedExclusivePrefix(_ rawQuery: String) -> Bool {
        dedicatedRoute(for: rawQuery) != nil
    }
}

/// CoreAudio CFString ownership helper enforcing `takeRetainedValue()` for CoreAudio HAL properties
/// that follow the Create Rule (`kAudioDevicePropertyDeviceNameCFString`, `kAudioDevicePropertyDeviceUID`).
public nonisolated enum CoreAudioCFStringBridge {
    /// Consumes a +1 retained `Unmanaged<CFString>` returned by `AudioObjectGetPropertyData`,
    /// transferring ownership into ARC so the `CFStringRef` is properly released.
    public static func consumeRetained(_ unmanaged: Unmanaged<CFString>?) -> String? {
        guard let cfStr = unmanaged?.takeRetainedValue() else { return nil }
        return cfStr as String
    }
}
