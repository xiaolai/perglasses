import AppKit
import Foundation
import PerglassesCore
import PerglassesLauncher
import SwiftUI

/// Centralized localization lookup and RTL layout helpers for `PerglassesApp`.
///
/// Resolves compiled `Localizable.strings` from `Bundle.main` (when launched as `Perglasses.app` with
/// `Contents/Resources/<locale>.lproj/Localizable.strings`) and falls back to SwiftPM's `Bundle.module`
/// resource bundle when running from `swift run` / `swift test`.
nonisolated enum L10n {
    /// Canonical tier-1 UI locales shipped in `Resources/Localizable.xcstrings`.
    static let supportedLocales: [String] = RTLTextSupport.tier1Locales

    /// Resolved localization bundle supporting both packaged `.app` and SwiftPM builds.
    static var bundle: Bundle {
        if Bundle.main.path(forResource: "Localizable", ofType: "strings") != nil
            || Bundle.main.localizations.contains("zh-Hans") {
            return .main
        }
        if let resourceURL = Bundle.main.resourceURL?
            .appendingPathComponent("Perglasses_PerglassesApp.bundle"),
           let packaged = Bundle(url: resourceURL) {
            return packaged
        }
        return Bundle.module
    }

    /// Dynamically resolved active app locale honoring macOS per-app `AppleLanguages` overrides,
    /// bundle preferred localizations, and system preferred languages.
    static var activeLocale: Locale {
        if let appLangs = UserDefaults.standard.stringArray(forKey: "AppleLanguages"),
           let first = appLangs.first, !first.isEmpty {
            return Locale(identifier: first)
        }
        if let preferred = bundle.preferredLocalizations.first, !preferred.isEmpty {
            return Locale(identifier: preferred)
        }
        if let first = Locale.preferredLanguages.first, !first.isEmpty {
            return Locale(identifier: first)
        }
        return .current
    }

    /// Wires `PerglassesLauncher`'s `LauncherL10n` bridge to `L10n` so library-layer models render
    /// in the active app locale. Safe to call multiple times.
    static func configureBridges() {
        LauncherL10n.configure(
            translate: { L10n.tr($0) },
            locale: { L10n.activeLocale }
        )
    }

    /// Looks up a localized string for `key`, defaulting to `key` in English.
    /// Returns a plain `String` so callers can pass it to `Text(verbatim:)` without triggering
    /// SwiftUI Markdown/URL auto-linkification.
    static func tr(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// Formats a localized template string using the dynamically resolved `activeLocale`.
    static func fmt(_ key: String, _ args: any CVarArg...) -> String {
        let template = tr(key)
        return String(format: template, locale: activeLocale, arguments: args)
    }

    /// Wraps technical content (paths, shortcuts, URLs, equations) in LTR isolate marks when embedded
    /// inside an RTL localized string.
    static func ltr(_ text: String) -> String {
        RTLTextSupport.isolateLTR(text)
    }

    /// True when the active app localization uses Right-to-Left layout (e.g. Arabic `ar`),
    /// honoring both system language and macOS per-app `AppleLanguages` overrides.
    static var isRightToLeft: Bool {
        RTLTextSupport.isRightToLeft(activeLocale)
    }

    /// SwiftUI layout direction matching the active app localization.
    static var layoutDirection: LayoutDirection {
        isRightToLeft ? .rightToLeft : .leftToRight
    }

    /// AppKit layout direction matching the active app localization.
    static var appKitLayoutDirection: NSUserInterfaceLayoutDirection {
        isRightToLeft ? .rightToLeft : .leftToRight
    }
}

extension View {
    /// Applies the active app localization's layout direction (ensuring RTL mirroring works
    /// consistently under both system-wide RTL and macOS per-app language overrides).
    func appLayoutDirection() -> some View {
        environment(\.layoutDirection, L10n.layoutDirection)
    }

    /// Pins technical UI elements (keyboard shortcut pills, POSIX paths, URLs, code snippets, equations,
    /// bundle IDs, and version numbers) to Left-to-Right layout even in RTL locales (`ar`).
    func ltrPinned() -> some View {
        environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Localized Display Titles for Library Types

extension ResultGroupKind {
    nonisolated var localizedTitle: String {
        switch self {
        case .images: L10n.tr("Images")
        case .documents: L10n.tr("Documents")
        case .video: L10n.tr("Video")
        case .audio: L10n.tr("Audio")
        case .code: L10n.tr("Code")
        }
    }
}

extension FileKind {
    nonisolated var localizedTitle: String {
        switch self {
        case .screenshot: L10n.tr("Screenshot")
        case .image: L10n.tr("Image")
        case .pdf: L10n.tr("PDF")
        case .doc: L10n.tr("Document")
        case .audio: L10n.tr("Audio")
        case .video: L10n.tr("Video")
        case .code: L10n.tr("Code")
        }
    }
}

extension PluginPackID {
    nonisolated var localizedTitle: String {
        switch self {
        case .windowTiling: L10n.tr("Window Tiling")
        case .webSearch: L10n.tr("Web & AI Search")
        case .clipboard: L10n.tr("Clipboard & Snippets")
        }
    }

    nonisolated var localizedSubtitle: String {
        switch self {
        case .windowTiling: L10n.tr("Snap and tile windows with keyboard shortcuts, gaps, and edge drag.")
        case .webSearch: L10n.tr("Search Google (⌃↩), Google AI Mode (⌥↩), direct URLs, and custom keywords.")
        case .clipboard: L10n.tr("Clipboard history (⌘\\), automatic password filtering, and quick paste snippets.")
        }
    }
}

extension PersonalDataAuthorizationStatus {
    nonisolated var localizedLabel: String {
        switch self {
        case .notRequested: L10n.tr("Not Requested")
        case .authorized: L10n.tr("Granted")
        case .denied: L10n.tr("Denied")
        case .restricted: L10n.tr("Restricted")
        }
    }
}

extension WindowAction {
    nonisolated var localizedTitle: String {
        switch self {
        case .leftHalf: L10n.tr("Left Half")
        case .rightHalf: L10n.tr("Right Half")
        case .topHalf: L10n.tr("Top Half")
        case .bottomHalf: L10n.tr("Bottom Half")
        case .topLeft: L10n.tr("Top Left Quarter")
        case .topRight: L10n.tr("Top Right Quarter")
        case .bottomLeft: L10n.tr("Bottom Left Quarter")
        case .bottomRight: L10n.tr("Bottom Right Quarter")
        case .firstThird: L10n.tr("First Third")
        case .centerThird: L10n.tr("Center Third")
        case .lastThird: L10n.tr("Last Third")
        case .firstTwoThirds: L10n.tr("First Two Thirds")
        case .lastTwoThirds: L10n.tr("Last Two Thirds")
        case .center: L10n.tr("Center Window")
        case .almostMaximize: L10n.tr("Almost Maximize")
        case .maximize: L10n.tr("Maximize")
        case .restore: L10n.tr("Restore Window")
        case .nextDisplay: L10n.tr("Next Display")
        case .previousDisplay: L10n.tr("Previous Display")
        }
    }
}

extension ConversionCategory {
    nonisolated var localizedCategoryLabel: String {
        switch self {
        case .unit: L10n.tr("Unit Conversion")
        case .currency: L10n.tr("Currency")
        case .timezone: L10n.tr("World Clock")
        case .date: L10n.tr("Date Math")
        case .unixEpoch: L10n.tr("Unix Timestamp")
        }
    }
}

extension CapabilityTier {
    nonisolated var localizedBadgeTitle: String {
        switch self {
        case .t0ReadOnly: L10n.tr("T0 Safe")
        case .t1ReversibleLocal: L10n.tr("T1 Undoable")
        case .t2DestructiveOrExternal: L10n.tr("T2 Confirm")
        case .t3InteractiveOSUI: L10n.tr("T3 OS Grant")
        }
    }
}

extension ActionKind {
    nonisolated var localizedTitle: String {
        switch self {
        case .pasteSnippet: L10n.tr("Paste Snippet")
        case .openPathOrApp: L10n.tr("Open Path / App")
        case .openURL: L10n.tr("Open URL")
        case .runScript: L10n.tr("Run Script")
        case .dictionaryLookup: L10n.tr("Dictionary Lookup")
        case .openPicker: L10n.tr("Open Picker")
        }
    }
}

extension ActionInputKind {
    nonisolated var localizedTitle: String {
        switch self {
        case .none: L10n.tr("None")
        case .query: L10n.tr("Query")
        case .selection: L10n.tr("Selection")
        case .clipboard: L10n.tr("Clipboard")
        }
    }
}

extension SynthesisProvider {
    nonisolated var localizedTitle: String {
        switch self {
        case .offline: L10n.tr("Offline Compiler Only")
        case .legiod: L10n.tr("Gravitas / Legiod (Local :8787)")
        case .ollama: L10n.tr("Ollama (Local)")
        case .openai: L10n.tr("OpenAI-Compatible")
        case .gemini: L10n.tr("Google Gemini")
        }
    }
}

extension CurrencyRateSnapshot {
    nonisolated var localizedAttributionText: String {
        isLive ? L10n.fmt("Rates as of %@", L10n.ltr(dateString)) : L10n.tr("Offline reference rate")
    }
}

extension QuickBrowseMode {
    nonisolated var localizedTitle: String {
        switch self {
        case .apps: L10n.tr("Apps")
        case .files: L10n.tr("Files")
        case .actions: L10n.tr("Actions")
        case .clipboard: L10n.tr("Clipboard")
        }
    }

    nonisolated var localizedSearchPlaceholder: String {
        switch self {
        case .apps: L10n.tr("Filter apps & System Settings…")
        case .files: L10n.tr("Filter recent & indexed files…")
        case .actions: L10n.tr("Filter workflows, shortcuts & commands…")
        case .clipboard: L10n.tr("Filter clipboard & snippets…")
        }
    }
}
