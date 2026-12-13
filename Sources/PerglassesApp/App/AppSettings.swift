import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import Foundation

/// What to index, where the index and the model live, and the hotkey.
///
/// Saved in the app's defaults domain (com.perglasses.app.macOS). Launch arguments override any of it without being
/// saved, which is how tests point the app at the testbed and never at real folders:
///
///     Perglasses.app/Contents/MacOS/Perglasses -roots ~/PerglassesTestbed/real -indexDir <repo>/.dev/app-index \
///         -modelsDir <repo>/.dev/models -defaultsSuite com.perglasses.app.macOS.dev
///
/// `-roots` takes one folder, several joined with ":", or a plist array. `-defaultsSuite` keeps what the app saves
/// (onboarding's folders, a new hotkey) out of the real settings. With no roots the app indexes nothing and opens
/// onboarding: a fresh install never starts reading someone's home folder on its own.
nonisolated struct AppSettings: Sendable {
    var roots: [URL]
    /// Folders inside the roots that are never indexed.
    var excludedFolders: [URL]
    /// File extensions that are never indexed ("heic", "txt"), on top of what Perglasses never reads anyway.
    var excludedTypes: [String]
    var indexDirectory: URL
    /// Where the model files are downloaded to and loaded from (the helpers get it as PERGLASSES_MODELS).
    var modelsDirectory: URL
    var hotkey: String
    /// On (the default), the big first pass of a folder (the backfill) runs on battery too; off, it waits for a
    /// charger. New files always index right away, and Low Power Mode or a hot Mac make the backfill wait either way.
    var indexOnBattery: Bool
    /// "Index only at set hours": off by default. Outside the hours no helper runs (no crawl, no new files, no
    /// backfill); search works all day. The hours are kept while it's off.
    var indexHoursOn: Bool
    var indexHours: IndexHours
    /// The query encoder (~0.25 GB) exits after this long without a query; the next panel open starts it again.
    var encoderIdleSeconds: Double
    /// Onboarding was finished (or closed after choosing folders); it doesn't open by itself again.
    var onboarded: Bool
    /// Code search: the folders whose code goes into the code index (none: code search is off), and the folders
    /// skipped in them (`FolderSelection`'s rule, as for `roots`). Searched with "code:" only.
    var codeRoots: [URL]
    var codeExcluded: [URL]
    /// The bundle id of the editor code results open in ("" for each file's default app); nil until one is chosen
    /// (`CodeEditor.chosen`).
    var codeEditor: String?
    /// The code index catches up once the code folders have been quiet this long (`-codeQuietSeconds`, default 60).
    var codeQuietSeconds: Double
    /// Folder containing synced JSON launcher data (`snippets.json`, `symbols.json`, `websearches.json`, `manifest.json`).
    var launcherSyncDirectory: URL
    /// Global shortcut for Clipboard History (`⌥⌘V` by default).
    var clipboardHotkey: String
    /// When true, ClipboardMonitor pauses recording new copies.
    var clipboardPaused: Bool
    /// When true (the default), Quick Search and Search Window also query macOS Spotlight metadata (`MDQuery`)
    /// for whole-Mac coverage outside chosen indexed folders (Downloads, Applications, external drives, Finder tags).
    var spotlightFallbackEnabled: Bool
    /// Default target currency code for inline conversions (e.g. `"USD"`, `"CNY"`).
    var defaultCurrency: String
    /// When true, `CurrencyRateStore` lazily refreshes daily exchange rates in the background (at most once per 24h; zero keystroke network calls).
    var liveFXRatesEnabled: Bool
    /// Opt-in secondary trigger: bare double-tap `⌘` (<320 ms, zero intervening keys/clicks) opens Quick Search. Default OFF.
    var doubleTapCommandEnabled: Bool
    /// When true (the default), Quick Search snapshots the frontmost application's enabled menu bar commands via
    /// Accessibility (silently skipped if Accessibility isn't granted).
    var menuBarSearchEnabled: Bool
    /// Opt-in Contacts search in Quick Search (default OFF — zero TCC prompt until enabled).
    var contactsSearchEnabled: Bool
    /// Opt-in Calendar upcoming events & 1-click meeting join in Quick Search (default OFF — zero TCC prompt until enabled).
    var calendarSearchEnabled: Bool
    /// Opt-in Reminders search, completion & `remind <task>` creation (default OFF — zero TCC prompt until enabled).
    var remindersSearchEnabled: Bool
    /// Opt-in read-only browser bookmark search (Chrome/Arc/Brave/Edge/Vivaldi/Dia JSON + Safari plist; default OFF).
    var browserBookmarksEnabled: Bool
    /// Opt-in running-browser open-tab search & switch (default OFF — zero Automation prompt until enabled).
    var browserOpenTabsEnabled: Bool
    /// Enabled browser identifiers (raw values of `BrowserKind`) when bookmarks or open tabs are enabled.
    var enabledBrowsers: [String]

    static let defaultHotkey = "cmd+shift+space"
    static let defaultClipboardHotkey = "cmd+opt+v"

    /// The battery switch, in onboarding and Settings.
    static var batteryTitle: String { L10n.tr("Index on battery power") }
    static var batteryDetail: String { L10n.tr("When it's off, a folder's first pass waits for a charger. New files always go in right away.") }

    /// Where settings are saved. Reads see launch arguments first either way. (UserDefaults is thread-safe.)
    nonisolated(unsafe) static let defaults: UserDefaults = {
        guard let suite = UserDefaults.standard.string(forKey: "defaultsSuite"), !suite.isEmpty,
              let defaults = UserDefaults(suiteName: suite) else { return .standard }
        return defaults
    }()

    /// One-time migration of saved preferences (roots, exclusions, clipboardPaused, hotkeys, onboarding) from legacy suite.
    private static func migrateLegacyDefaultsIfNeeded(into defaults: UserDefaults) {
        let sentinel = "migratedLegacyPreferencesV1"
        guard !defaults.bool(forKey: sentinel) else { return }
        defer { defaults.set(true, forKey: sentinel) }
        guard defaults.object(forKey: "onboarded") == nil,
              defaults.object(forKey: "roots") == nil,
              let legacy = UserDefaults(suiteName: AppPaths.legacyDefaultsSuite) else { return }
        let keys = [
            "roots", "excludedFolders", "excludedTypes", "hotkey", "indexOnBattery",
            "indexHoursOn", "indexHoursFrom", "indexHoursTo", "onboarded",
            "codeRoots", "codeExcludedFolders", "codeEditor", "clipboardHotkey", "clipboardPaused",
        ]
        for key in keys {
            if let value = legacy.object(forKey: key) {
                defaults.set(value, forKey: key)
            }
        }
    }

    static func load() -> AppSettings {
        let defaults = Self.defaults
        if UserDefaults.standard.string(forKey: "defaultsSuite") == nil {
            AppPaths.migrateLegacySupportDirectoryIfNeeded()
            migrateLegacyDefaultsIfNeeded(into: defaults)
        }
        return AppSettings(
            roots: folders(defaults, "roots"),
            excludedFolders: folders(defaults, "excludedFolders"),
            excludedTypes: (defaults.stringArray(forKey: "excludedTypes")
                ?? defaults.string(forKey: "excludedTypes").map { [$0] } ?? [])
                .flatMap { IndexOptions.extensions($0) }.sorted(),
            indexDirectory: defaults.string(forKey: "indexDir").map(folderURL) ?? AppPaths.defaultIndex,
            modelsDirectory: defaults.string(forKey: "modelsDir").map(folderURL) ?? ModelFiles.installed,
            hotkey: defaults.string(forKey: "hotkey") ?? defaultHotkey,
            indexOnBattery: defaults.object(forKey: "indexOnBattery") == nil || defaults.bool(forKey: "indexOnBattery"),
            indexHoursOn: defaults.bool(forKey: "indexHoursOn"),
            indexHours: IndexHours(
                start: defaults.object(forKey: "indexHoursFrom") == nil ? IndexHours.night.start
                    : defaults.integer(forKey: "indexHoursFrom"),
                end: defaults.object(forKey: "indexHoursTo") == nil ? IndexHours.night.end
                    : defaults.integer(forKey: "indexHoursTo")),
            encoderIdleSeconds: defaults.object(forKey: "encoderIdleSeconds") == nil
                ? 600 : max(1, defaults.double(forKey: "encoderIdleSeconds")),
            onboarded: defaults.bool(forKey: "onboarded"),
            codeRoots: folders(defaults, "codeRoots"),
            codeExcluded: folders(defaults, "codeExcludedFolders"),
            codeEditor: defaults.string(forKey: "codeEditor"),
            codeQuietSeconds: defaults.object(forKey: "codeQuietSeconds") == nil
                ? 60 : max(1, defaults.double(forKey: "codeQuietSeconds")),
            launcherSyncDirectory: defaults.string(forKey: "launcherSyncDir").map(folderURL)
                ?? AppPaths.defaultIndex.deletingLastPathComponent().appendingPathComponent("launcher", isDirectory: true),
            clipboardHotkey: defaults.string(forKey: "clipboardHotkey") ?? defaultClipboardHotkey,
            clipboardPaused: defaults.bool(forKey: "clipboardPaused"),
            spotlightFallbackEnabled: defaults.object(forKey: "spotlightFallbackEnabled") == nil
                || defaults.bool(forKey: "spotlightFallbackEnabled"),
            defaultCurrency: Converter.resolvedDefaultCurrency(defaults.string(forKey: "defaultCurrency")),
            liveFXRatesEnabled: defaults.object(forKey: "liveFXRatesEnabled") == nil || defaults.bool(forKey: "liveFXRatesEnabled"),
            doubleTapCommandEnabled: defaults.bool(forKey: "doubleTapCommandEnabled"),
            menuBarSearchEnabled: defaults.object(forKey: "menuBarSearchEnabled") == nil || defaults.bool(forKey: "menuBarSearchEnabled"),
            contactsSearchEnabled: defaults.bool(forKey: "contactsSearchEnabled"),
            calendarSearchEnabled: defaults.bool(forKey: "calendarSearchEnabled"),
            remindersSearchEnabled: defaults.bool(forKey: "remindersSearchEnabled"),
            browserBookmarksEnabled: defaults.bool(forKey: "browserBookmarksEnabled"),
            browserOpenTabsEnabled: defaults.bool(forKey: "browserOpenTabsEnabled"),
            enabledBrowsers: defaults.stringArray(forKey: "enabledBrowsers")
                ?? BrowserKind.allCases.map(\.rawValue))
    }

    /// A list of folders: a plist array, or paths joined with ":" (the form launch arguments use).
    private static func folders(_ defaults: UserDefaults, _ key: String) -> [URL] {
        let paths: [String]
        if let list = defaults.stringArray(forKey: key) {
            paths = list
        } else if let joined = defaults.string(forKey: key) {
            paths = joined.split(separator: ":").map(String.init)
        } else {
            paths = []
        }
        var seen = Set<String>()
        return paths.filter { !$0.isEmpty }.map(folderURL).filter { seen.insert($0.path).inserted }
    }

    static func save(roots: [URL]) {
        defaults.set(roots.map(\.path), forKey: "roots")
    }

    static func save(excludedFolders: [URL]) {
        defaults.set(excludedFolders.map(\.path), forKey: "excludedFolders")
    }

    static func save(excludedTypes: [String]) {
        defaults.set(excludedTypes, forKey: "excludedTypes")
    }

    static func save(hotkey: String) {
        defaults.set(hotkey, forKey: "hotkey")
    }

    static func save(indexOnBattery: Bool) {
        defaults.set(indexOnBattery, forKey: "indexOnBattery")
    }

    static func save(indexHoursOn: Bool, hours: IndexHours) {
        defaults.set(indexHoursOn, forKey: "indexHoursOn")
        defaults.set(hours.start, forKey: "indexHoursFrom")
        defaults.set(hours.end, forKey: "indexHoursTo")
    }

    static func saveOnboarded() {
        defaults.set(true, forKey: "onboarded")
    }

    static func save(codeRoots: [URL], excluded: [URL]) {
        defaults.set(codeRoots.map(\.path), forKey: "codeRoots")
        defaults.set(excluded.map(\.path), forKey: "codeExcludedFolders")
    }

    static func save(codeEditor: String) {
        defaults.set(codeEditor, forKey: "codeEditor")
    }

    static func save(launcherSyncDirectory: URL) {
        defaults.set(launcherSyncDirectory.path, forKey: "launcherSyncDir")
    }

    static func save(clipboardPaused: Bool) {
        defaults.set(clipboardPaused, forKey: "clipboardPaused")
    }

    static func save(clipboardHotkey: String) {
        defaults.set(clipboardHotkey, forKey: "clipboardHotkey")
    }

    static func save(spotlightFallbackEnabled: Bool) {
        defaults.set(spotlightFallbackEnabled, forKey: "spotlightFallbackEnabled")
    }

    static func save(defaultCurrency: String) {
        defaults.set(Converter.resolvedDefaultCurrency(defaultCurrency), forKey: "defaultCurrency")
    }

    static func save(liveFXRatesEnabled: Bool) {
        defaults.set(liveFXRatesEnabled, forKey: "liveFXRatesEnabled")
    }

    static func save(doubleTapCommandEnabled: Bool) {
        defaults.set(doubleTapCommandEnabled, forKey: "doubleTapCommandEnabled")
    }

    static func save(menuBarSearchEnabled: Bool) {
        defaults.set(menuBarSearchEnabled, forKey: "menuBarSearchEnabled")
    }

    static func save(contactsSearchEnabled: Bool) {
        defaults.set(contactsSearchEnabled, forKey: "contactsSearchEnabled")
    }

    static func save(calendarSearchEnabled: Bool) {
        defaults.set(calendarSearchEnabled, forKey: "calendarSearchEnabled")
    }

    static func save(remindersSearchEnabled: Bool) {
        defaults.set(remindersSearchEnabled, forKey: "remindersSearchEnabled")
    }

    static func save(browserBookmarksEnabled: Bool) {
        defaults.set(browserBookmarksEnabled, forKey: "browserBookmarksEnabled")
    }

    static func save(browserOpenTabsEnabled: Bool) {
        defaults.set(browserOpenTabsEnabled, forKey: "browserOpenTabsEnabled")
    }

    static func save(enabledBrowsers: [String]) {
        defaults.set(enabledBrowsers, forKey: "enabledBrowsers")
    }

    /// Expands "~" and resolves symlinks, so crawled paths match the paths FSEvents reports.
    static func folderURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath)
            .resolvingSymlinksInPath().standardizedFileURL
    }

    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
}

/// "~/PerglassesTestbed/real" instead of "/Users/…/PerglassesTestbed/real".
nonisolated func tildePath(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
