import Foundation
import PerglassesCore

// MARK: - Supported Browsers

/// Supported macOS browsers for read-only bookmark indexing and fast open-tab switching.
public enum BrowserKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case safari
    case chrome
    case arc
    case brave
    case edge
    case vivaldi
    case dia

    public var id: String { rawValue }

    /// Primary browsers surfaced in Settings UI toggles.
    public static let primarySettingsBrowsers: [BrowserKind] = [.safari, .chrome, .arc, .brave, .edge]

    public var displayName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .arc: "Arc"
        case .brave: "Brave"
        case .edge: "Microsoft Edge"
        case .vivaldi: "Vivaldi"
        case .dia: "Dia"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .arc: "Arc"
        case .brave: "Brave"
        case .edge: "Edge"
        case .vivaldi: "Vivaldi"
        case .dia: "Dia"
        }
    }

    public var bundleID: String {
        switch self {
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .arc: "company.thebrowser.Browser"
        case .brave: "com.brave.Browser"
        case .edge: "com.microsoft.edgemac"
        case .vivaldi: "com.vivaldi.Vivaldi"
        case .dia: "company.thebrowser.dia"
        }
    }

    public var appleScriptAppName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .arc: "Arc"
        case .brave: "Brave Browser"
        case .edge: "Microsoft Edge"
        case .vivaldi: "Vivaldi"
        case .dia: "Dia"
        }
    }

    public var symbolName: String {
        switch self {
        case .safari: "safari"
        case .chrome: "globe"
        case .arc: "circle.dashed"
        case .brave: "shield.fill"
        case .edge: "globe.americas.fill"
        case .vivaldi: "v.circle.fill"
        case .dia: "sparkles"
        }
    }

    public var isChromiumFamily: Bool { self != .safari }

    public var supportsOpenTabsAppleScript: Bool {
        switch self {
        case .safari, .chrome, .arc, .brave, .edge: return true
        case .vivaldi, .dia: return false
        }
    }

    /// Relative path under `~/` to the browser's user data directory (Chromium) or bookmark plist (Safari).
    public func bookmarksSearchBase(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        switch self {
        case .safari:
            return homeDirectory.appendingPathComponent("Library/Safari/Bookmarks.plist")
        case .chrome:
            return homeDirectory.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        case .arc:
            return homeDirectory.appendingPathComponent("Library/Application Support/Arc/User Data", isDirectory: true)
        case .brave:
            return homeDirectory.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser", isDirectory: true)
        case .edge:
            return homeDirectory.appendingPathComponent("Library/Application Support/Microsoft Edge", isDirectory: true)
        case .vivaldi:
            return homeDirectory.appendingPathComponent("Library/Application Support/Vivaldi", isDirectory: true)
        case .dia:
            return homeDirectory.appendingPathComponent("Library/Application Support/Dia/User Data", isDirectory: true)
        }
    }
}

// MARK: - Data Models

public struct BrowserBookmark: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let normalizedURLKey: String
    public let domain: String
    public let folderPath: String?
    public let browser: BrowserKind
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    public init(
        title: String,
        url: URL,
        folderPath: String? = nil,
        browser: BrowserKind
    ) {
        self.url = url
        self.normalizedURLKey = Self.normalizeURLKey(url)
        self.domain = Self.extractDomain(from: url)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = cleanTitle.isEmpty ? self.domain : cleanTitle
        self.folderPath = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? folderPath : nil
        self.browser = browser
        self.id = "\(browser.rawValue):\(self.normalizedURLKey)"

        var aliases: [String] = [self.domain, browser.displayName]
        if let folder = self.folderPath { aliases.append(folder) }
        let pathTokens = url.pathComponents.filter { $0 != "/" && $0.count >= 2 }.prefix(4)
        aliases.append(contentsOf: pathTokens)
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.title,
            aliases: aliases
        )
    }

    public var rowSubtitle: String {
        if let folderPath, !folderPath.isEmpty {
            return "\(browser.displayName) · \(domain) · \(folderPath)"
        }
        return "\(browser.displayName) · \(domain)"
    }

    public static func extractDomain(from url: URL) -> String {
        let host = (url.host ?? url.absoluteString).lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public static func normalizeURLKey(_ url: URL) -> String {
        var str = url.absoluteString.lowercased()
        while str.hasSuffix("/") { str.removeLast() }
        return str
    }
}

public struct BrowserTab: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let normalizedURLKey: String
    public let domain: String
    public let browser: BrowserKind
    public let windowIndex: Int
    public let tabIndex: Int
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    public init(
        title: String,
        url: URL,
        browser: BrowserKind,
        windowIndex: Int,
        tabIndex: Int
    ) {
        self.url = url
        self.normalizedURLKey = BrowserBookmark.normalizeURLKey(url)
        self.domain = BrowserBookmark.extractDomain(from: url)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = cleanTitle.isEmpty ? self.domain : cleanTitle
        self.browser = browser
        self.windowIndex = max(1, windowIndex)
        self.tabIndex = max(1, tabIndex)
        self.id = "tab:\(browser.rawValue):\(self.windowIndex):\(self.tabIndex):\(self.normalizedURLKey)"

        var aliases: [String] = [self.domain, browser.displayName, "tab"]
        let pathTokens = url.pathComponents.filter { $0 != "/" && $0.count >= 2 }.prefix(4)
        aliases.append(contentsOf: pathTokens)
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.title,
            aliases: aliases
        )
    }

    public var rowSubtitle: String {
        "\(browser.displayName) · \(domain)"
    }
}

// MARK: - Read-Only Zero-Lock Bookmark Parsers

/// Parses Chromium-family `Bookmarks` JSON files (Chrome, Arc, Brave, Edge, Vivaldi, Dia).
/// Plain JSON read — zero SQLite database locks, zero TCC prompts!
public enum ChromiumBookmarksParser {
    private static let allowedSchemes: Set<String> = ["http", "https"]

    public static func parse(data: Data, browser: BrowserKind) -> [BrowserBookmark] {
        guard let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = rootObj["roots"] as? [String: Any] else {
            return []
        }

        var out: [BrowserBookmark] = []
        var seen = Set<String>()
        let orderedRootKeys = ["bookmark_bar", "other", "synced"]
        let extraKeys = roots.keys.filter { !orderedRootKeys.contains($0) }.sorted()

        for key in orderedRootKeys + extraKeys {
            guard let node = roots[key] as? [String: Any] else { continue }
            walk(node: node, path: [], browser: browser, seen: &seen, into: &out)
        }
        return out
    }

    public static func parseFile(at url: URL, browser: BrowserKind) -> [BrowserBookmark] {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return [] }
        return parse(data: data, browser: browser)
    }

    /// Discovers `Default/Bookmarks` and `Profile */Bookmarks` inside a Chromium user-data directory.
    public static func bookmarkFiles(in userDataDir: URL) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: userDataDir.path) else { return [] }
        var found: [URL] = []
        let defaultFile = userDataDir.appendingPathComponent("Default/Bookmarks")
        if fm.fileExists(atPath: defaultFile.path) {
            found.append(defaultFile)
        }
        if let entries = try? fm.contentsOfDirectory(
            at: userDataDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = entry.lastPathComponent
                guard name.hasPrefix("Profile ") else { continue }
                let candidate = entry.appendingPathComponent("Bookmarks")
                if fm.fileExists(atPath: candidate.path) {
                    found.append(candidate)
                }
            }
        }
        return found
    }

    private static func walk(
        node: [String: Any],
        path: [String],
        browser: BrowserKind,
        seen: inout Set<String>,
        into out: inout [BrowserBookmark]
    ) {
        let type = (node["type"] as? String)?.lowercased() ?? ""
        let name = (node["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if type == "url" {
            guard let rawURL = node["url"] as? String,
                  let url = WebSearchTemplate.parseSafeHTTPURL(rawURL),
                  let scheme = url.scheme?.lowercased(),
                  allowedSchemes.contains(scheme),
                  let host = url.host, !host.isEmpty else { return }
            let key = BrowserBookmark.normalizeURLKey(url)
            guard seen.insert(key).inserted else { return }
            let folderBreadcrumb = path.isEmpty ? nil : path.joined(separator: " › ")
            out.append(BrowserBookmark(title: name, url: url, folderPath: folderBreadcrumb, browser: browser))
            return
        }

        if let children = node["children"] as? [[String: Any]] {
            let nextPath = name.isEmpty ? path : path + [name]
            for child in children {
                walk(node: child, path: nextPath, browser: browser, seen: &seen, into: &out)
            }
        }
    }
}

/// Parses Safari `Bookmarks.plist` (binary or XML plist) with graceful silent skip if Full Disk Access is absent.
public enum SafariBookmarksParser {
    private static let allowedSchemes: Set<String> = ["http", "https"]

    public static func parse(data: Data) -> [BrowserBookmark] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return []
        }
        var out: [BrowserBookmark] = []
        var seen = Set<String>()
        walk(node: root, path: [], seen: &seen, into: &out)
        return out
    }

    /// Gracefully skips without crash or TCC prompt when `~/Library/Safari/Bookmarks.plist` is unreadable (no FDA).
    public static func parseFile(at url: URL) -> [BrowserBookmark] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path), fm.isReadableFile(atPath: url.path) else {
            return []
        }
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        return parse(data: data)
    }

    private static func walk(
        node: [String: Any],
        path: [String],
        seen: inout Set<String>,
        into out: inout [BrowserBookmark]
    ) {
        let bookmarkType = node["WebBookmarkType"] as? String ?? ""
        if bookmarkType == "WebBookmarkTypeLeaf" {
            guard let rawURL = node["URLString"] as? String,
                  let url = WebSearchTemplate.parseSafeHTTPURL(rawURL),
                  let scheme = url.scheme?.lowercased(),
                  allowedSchemes.contains(scheme),
                  let host = url.host, !host.isEmpty else { return }
            let key = BrowserBookmark.normalizeURLKey(url)
            guard seen.insert(key).inserted else { return }
            let uriDict = node["URIDictionary"] as? [String: Any]
            let title = (uriDict?["title"] as? String) ?? ""
            let folderBreadcrumb = path.isEmpty ? nil : path.joined(separator: " › ")
            out.append(BrowserBookmark(title: title, url: url, folderPath: folderBreadcrumb, browser: .safari))
            return
        }

        let rawTitle = (node["Title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Skip Safari's internal container names like "BookmarksBar" -> "Favorites"
        let displayFolder: String?
        switch rawTitle {
        case "", "BookmarksMenu", "com.apple.ReadingList":
            displayFolder = rawTitle == "com.apple.ReadingList" ? "Reading List" : nil
        case "BookmarksBar":
            displayFolder = "Favorites"
        default:
            displayFolder = rawTitle
        }
        if let children = node["Children"] as? [[String: Any]] {
            let nextPath = displayFolder.map { path + [$0] } ?? path
            for child in children {
                walk(node: child, path: nextPath, seen: &seen, into: &out)
            }
        }
    }
}

// MARK: - Non-Blocking Open Tabs Snapshotter (<150 ms Hard Budget)

public enum BrowserTabScriptParser {
    /// ASCII Unit Separator (`0x1F`) emitted by AppleScript so tab characters in page titles never corrupt URLs.
    public static let fieldSeparator: Character = "\u{1F}"

    /// Parses tab records formatted as `windowIndex<US>tabIndex<US>title<US>url` per line
    /// (also tolerates legacy `\t`-delimited fixtures safely by anchoring the URL on the final field).
    public static func parseOutput(_ output: String, browser: BrowserKind) -> [BrowserTab] {
        var tabs: [BrowserTab] = []
        var seen = Set<String>()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let delimiter: Character = rawLine.contains(fieldSeparator) ? fieldSeparator : "\t"
            let rawParts = rawLine.split(separator: delimiter, omittingEmptySubsequences: false)
            guard rawParts.count >= 4,
                  let winIdx = Int(rawParts[0]),
                  let tabIdx = Int(rawParts[1]) else { continue }
            let urlStr = String(rawParts[rawParts.count - 1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let titleSlice = rawParts[2..<(rawParts.count - 1)].joined(separator: String(delimiter))
            let title = titleSlice.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = WebSearchTemplate.parseSafeHTTPURL(urlStr),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty else { continue }
            let tab = BrowserTab(title: title, url: url, browser: browser, windowIndex: winIdx, tabIndex: tabIdx)
            if seen.insert(tab.id).inserted {
                tabs.append(tab)
            }
        }
        return tabs
    }

    static func listTabsScript(for browser: BrowserKind) -> String? {
        switch browser {
        case .safari:
            return """
            tell application "Safari"
                if (count of windows) is 0 then return ""
                set sep to ASCII character 31
                set outLines to ""
                set wIdx to 0
                repeat with w in windows
                    set wIdx to wIdx + 1
                    try
                        set tIdx to 0
                        repeat with t in tabs of w
                            set tIdx to tIdx + 1
                            set u to ""
                            try
                                set u to URL of t
                            end try
                            if u is not missing value and u is not "" then
                                set nm to ""
                                try
                                    set nm to name of t
                                end try
                                set outLines to outLines & wIdx & sep & tIdx & sep & nm & sep & u & linefeed
                            end if
                        end repeat
                    end try
                end repeat
                return outLines
            end tell
            """
        case .chrome, .brave, .edge:
            let app = browser.appleScriptAppName
            return """
            tell application "\(app)"
                if (count of windows) is 0 then return ""
                set sep to ASCII character 31
                set outLines to ""
                set wIdx to 0
                repeat with w in windows
                    set wIdx to wIdx + 1
                    try
                        set tIdx to 0
                        repeat with t in tabs of w
                            set tIdx to tIdx + 1
                            set u to URL of t
                            if u is not missing value and u is not "" then
                                set nm to title of t
                                set outLines to outLines & wIdx & sep & tIdx & sep & nm & sep & u & linefeed
                            end if
                        end repeat
                    end try
                end repeat
                return outLines
            end tell
            """
        case .arc:
            return """
            tell application "Arc"
                if (count of windows) is 0 then return ""
                set sep to ASCII character 31
                set outLines to ""
                set wIdx to 0
                repeat with w in windows
                    set wIdx to wIdx + 1
                    try
                        set tIdx to 0
                        repeat with t in tabs of w
                            set tIdx to tIdx + 1
                            set u to URL of t
                            if u is not missing value and u is not "" then
                                set nm to title of t
                                set outLines to outLines & wIdx & sep & tIdx & sep & nm & sep & u & linefeed
                            end if
                        end repeat
                    end try
                end repeat
                return outLines
            end tell
            """
        case .vivaldi, .dia:
            return nil
        }
    }

    static func activateTabScript(for tab: BrowserTab) -> String? {
        let w = tab.windowIndex
        let t = tab.tabIndex
        switch tab.browser {
        case .safari:
            return """
            tell application "Safari"
                activate
                if (count of windows) >= \(w) then
                    set targetWin to window \(w)
                    if (count of tabs of targetWin) >= \(t) then
                        set current tab of targetWin to tab \(t) of targetWin
                    end if
                    set index of targetWin to 1
                end if
            end tell
            """
        case .chrome, .brave, .edge:
            let app = tab.browser.appleScriptAppName
            return """
            tell application "\(app)"
                activate
                if (count of windows) >= \(w) then
                    set targetWin to window \(w)
                    if (count of tabs of targetWin) >= \(t) then
                        set active tab index of targetWin to \(t)
                    end if
                    set index of targetWin to 1
                end if
            end tell
            """
        case .arc:
            return """
            tell application "Arc"
                activate
                if (count of windows) >= \(w) then
                    set targetWin to window \(w)
                    if (count of tabs of targetWin) >= \(t) then
                        select tab \(t) of targetWin
                    end if
                    set index of targetWin to 1
                end if
            end tell
            """
        case .vivaldi, .dia:
            return nil
        }
    }
}

// MARK: - Unified Browser Bookmarks & Open Tabs Index

/// Strictly opt-in Browser Bookmarks & Open Tabs search index.
/// - Bookmarks: read-only file-mtime cached JSON/plist snapshots (`<20 ms`, zero DB locks, graceful Safari FDA skip).
/// - Open Tabs: strictly non-blocking off-main-thread snapshot with `<150 ms` hard timeout ONLY for currently running browsers.
public final class BrowserIndex: @unchecked Sendable {
    public static let openTabsTimeoutMs = 150

    private let lock = NSLock()
    private var _bookmarksEnabled: Bool
    private var _openTabsEnabled: Bool
    private var _enabledBrowsers: Set<BrowserKind>
    private var _bookmarksByFile: [URL: (mtime: Date, items: [BrowserBookmark])] = [:]
    private var _allBookmarks: [BrowserBookmark] = []
    private var _openTabs: [BrowserTab] = []
    private var _isBookmarkFixtureMode = false
    private var _isTabFixtureMode = false
    private let homeDirectory: URL
    private let ioQueue = DispatchQueue(label: "Perglasses.browser.bookmarks", qos: .utility)
    private let tabsQueue = DispatchQueue(label: "Perglasses.browser.tabs", qos: .userInitiated)

    public init(
        bookmarksEnabled: Bool = false,
        openTabsEnabled: Bool = false,
        enabledBrowsers: Set<BrowserKind> = Set(BrowserKind.allCases),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self._bookmarksEnabled = bookmarksEnabled
        self._openTabsEnabled = openTabsEnabled
        self._enabledBrowsers = enabledBrowsers
        self.homeDirectory = homeDirectory
    }

    public var bookmarksEnabled: Bool {
        get { lock.withLock { _bookmarksEnabled } }
        set {
            lock.withLock {
                _bookmarksEnabled = newValue
                if !newValue && !_isBookmarkFixtureMode {
                    _allBookmarks = []
                    _bookmarksByFile = [:]
                }
            }
        }
    }

    public var openTabsEnabled: Bool {
        get { lock.withLock { _openTabsEnabled } }
        set {
            lock.withLock {
                _openTabsEnabled = newValue
                if !newValue && !_isTabFixtureMode {
                    _openTabs = []
                }
            }
        }
    }

    public var enabledBrowsers: Set<BrowserKind> {
        get { lock.withLock { _enabledBrowsers } }
        set {
            lock.withLock { _enabledBrowsers = newValue }
        }
    }

    public var allBookmarks: [BrowserBookmark] { lock.withLock { _allBookmarks } }
    public var allOpenTabs: [BrowserTab] { lock.withLock { _openTabs } }

    // MARK: Fixture Injection (Unit Tests & Visual Snapshots)

    public func loadBookmarkFixtures(_ bookmarks: [BrowserBookmark], enable: Bool = true) {
        lock.withLock {
            _isBookmarkFixtureMode = true
            _bookmarksEnabled = enable
            _allBookmarks = bookmarks
        }
    }

    public func loadTabFixtures(_ tabs: [BrowserTab], enable: Bool = true) {
        lock.withLock {
            _isTabFixtureMode = true
            _openTabsEnabled = enable
            _openTabs = tabs
        }
    }

    // MARK: Bookmarks Refresh (mtime-cached, zero DB locks)

    public func refreshBookmarksIfEnabled(completion: (@Sendable () -> Void)? = nil) {
        let (enabled, fixtureMode, browsers) = lock.withLock {
            (_bookmarksEnabled, _isBookmarkFixtureMode, _enabledBrowsers)
        }
        guard enabled, !fixtureMode else {
            completion?()
            return
        }
        let home = self.homeDirectory
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.reloadBookmarksSync(browsers: browsers, homeDirectory: home)
            completion?()
        }
    }

    /// Synchronous reload (also directly usable in deterministic unit tests against a temp home directory).
    public func reloadBookmarksSync(browsers: Set<BrowserKind>? = nil, homeDirectory: URL? = nil) {
        let targetBrowsers = browsers ?? lock.withLock { _enabledBrowsers }
        let baseHome = homeDirectory ?? self.homeDirectory
        let fm = FileManager.default

        var activeFiles: [(URL, BrowserKind)] = []
        for browser in BrowserKind.allCases where targetBrowsers.contains(browser) {
            let base = browser.bookmarksSearchBase(homeDirectory: baseHome)
            if browser == .safari {
                if fm.fileExists(atPath: base.path) {
                    activeFiles.append((base, .safari))
                }
            } else {
                for file in ChromiumBookmarksParser.bookmarkFiles(in: base) {
                    activeFiles.append((file, browser))
                }
            }
        }

        let existingCache = lock.withLock { _bookmarksByFile }
        var nextCache: [URL: (mtime: Date, items: [BrowserBookmark])] = [:]
        var combined: [BrowserBookmark] = []
        var seenURLs = Set<String>()

        for (fileURL, browser) in activeFiles {
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast

            let items: [BrowserBookmark]
            if let cached = existingCache[fileURL], cached.mtime == mtime {
                items = cached.items
            } else if browser == .safari {
                items = SafariBookmarksParser.parseFile(at: fileURL)
            } else {
                items = ChromiumBookmarksParser.parseFile(at: fileURL, browser: browser)
            }
            nextCache[fileURL] = (mtime, items)
            for item in items {
                // Keep first browser's bookmark per canonical URL to avoid noisy duplicates
                if seenURLs.insert(item.normalizedURLKey).inserted {
                    combined.append(item)
                }
            }
        }

        lock.withLock {
            guard !_isBookmarkFixtureMode else { return }
            _bookmarksByFile = nextCache
            _allBookmarks = _bookmarksEnabled ? combined : []
        }
    }

    // MARK: Open Tabs Refresh (Non-Blocking, Running Browsers Only, <150ms Budget)

    /// Refreshes open tabs asynchronously ONLY for enabled browsers that are already running.
    /// Never launches a closed browser and enforces a strict 150 ms timeout per browser.
    public func refreshOpenTabsIfEnabled(
        runningBundleIDs: Set<String>,
        timeoutMs: Int = openTabsTimeoutMs,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let (enabled, fixtureMode, browsers) = lock.withLock {
            (_openTabsEnabled, _isTabFixtureMode, _enabledBrowsers)
        }
        guard enabled, !fixtureMode else {
            completion?()
            return
        }
        let targetBrowsers = BrowserKind.allCases.filter {
            browsers.contains($0)
                && $0.supportsOpenTabsAppleScript
                && runningBundleIDs.contains($0.bundleID)
        }
        guard !targetBrowsers.isEmpty else {
            lock.withLock { _openTabs = [] }
            completion?()
            return
        }

        tabsQueue.async { [weak self] in
            guard let self else { return }
            let budget = max(30, min(timeoutMs, 500))
            let collector = TabCollector()
            let group = DispatchGroup()
            for browser in targetBrowsers {
                guard let script = BrowserTabScriptParser.listTabsScript(for: browser) else { continue }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    if let output = Self.runOsaScriptBounded(script, timeoutMs: budget) {
                        let parsed = BrowserTabScriptParser.parseOutput(output, browser: browser)
                        collector.append(parsed)
                    }
                    group.leave()
                }
            }
            _ = group.wait(timeout: .now() + .milliseconds(budget + 40))
            let snapshot = collector.snapshot()
            self.lock.withLock {
                guard self._openTabsEnabled, !self._isTabFixtureMode else { return }
                self._openTabs = snapshot
            }
            completion?()
        }
    }

    /// Switches directly to the specified open browser window & tab without spawning a duplicate tab.
    @discardableResult
    public func activateTab(_ tab: BrowserTab) -> Bool {
        guard let script = BrowserTabScriptParser.activateTabScript(for: tab) else { return false }
        return Self.runOsaScriptBounded(script, timeoutMs: 800) != nil
    }

    private static func runOsaScriptBounded(_ script: String, timeoutMs: Int) -> String? {
        let result = BoundedSubprocessRunner.run(
            executablePath: "/usr/bin/osascript",
            arguments: ["-e", script],
            timeoutSeconds: Double(timeoutMs) / 1000.0
        )
        guard result.succeeded else { return nil }
        return result.stdoutString
    }

    // MARK: Instant In-Memory Multilingual Matching

    public func matchTabs(_ rawQuery: String, frecency: FrecencyStore? = nil, limit: Int = 5) -> [BrowserTab] {
        guard limit > 0 else { return [] }
        let (enabled, browsers, snapshot) = lock.withLock { (_openTabsEnabled, _enabledBrowsers, _openTabs) }
        guard enabled, !snapshot.isEmpty else { return [] }

        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty else { return [] }

        var scored: [(BrowserTab, Double)] = []
        for tab in snapshot where browsers.contains(tab.browser) {
            guard let base = PersonalDataMatcher.score(query: prepared, keys: tab.searchKeys) else { continue }
            let boost = frecency?.rankingBoost(for: "tab:\(tab.normalizedURLKey)", query: rawQuery) ?? 0
            scored.append((tab, base + boost))
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    public func matchBookmarks(
        _ rawQuery: String,
        excludingNormalizedURLs: Set<String> = [],
        frecency: FrecencyStore? = nil,
        limit: Int = 6
    ) -> [BrowserBookmark] {
        guard limit > 0 else { return [] }
        let (enabled, browsers, snapshot) = lock.withLock { (_bookmarksEnabled, _enabledBrowsers, _allBookmarks) }
        guard enabled, !snapshot.isEmpty else { return [] }

        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty else { return [] }

        var scored: [(BrowserBookmark, Double)] = []
        for bm in snapshot where browsers.contains(bm.browser) {
            if excludingNormalizedURLs.contains(bm.normalizedURLKey) { continue }
            guard let base = PersonalDataMatcher.score(query: prepared, keys: bm.searchKeys) else { continue }
            let boost = frecency?.rankingBoost(for: "bm:\(bm.normalizedURLKey)", query: rawQuery) ?? 0
            scored.append((bm, base + boost))
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.0))
    }
}

private final class TabCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var tabs: [BrowserTab] = []

    func append(_ newTabs: [BrowserTab]) {
        lock.withLock { tabs.append(contentsOf: newTabs) }
    }

    func snapshot() -> [BrowserTab] {
        lock.withLock { tabs }
    }
}
