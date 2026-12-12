import Foundation

/// An installed application or System Settings pane discoverable by the instant App Launcher.
public struct AppItem: Identifiable, Equatable, Sendable {
    public let id: String             // canonical path or x-apple.systempreferences URL
    public let name: String           // display name ("Safari", "System Settings", "Display")
    public let bundleID: String?
    public let url: URL
    public let acronyms: String       // e.g. "vs" for "Visual Studio Code"
    public let isSystemSetting: Bool

    public init(id: String, name: String, bundleID: String?, url: URL,
                acronyms: String, isSystemSetting: Bool = false) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.url = url
        self.acronyms = acronyms
        self.isSystemSetting = isSystemSetting
    }
}

/// Direct directory-walk App Launcher catalog with fuzzy and acronym matching (<1 ms in memory).
public final class AppCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AppItem] = []
    public let roots: [URL]

    public static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
        ]
    }

    public init(roots: [URL] = AppCatalog.defaultRoots, includeSystemSettings: Bool = true) {
        self.roots = roots
        reload(includeSystemSettings: includeSystemSettings)
    }

    public func reload(includeSystemSettings: Bool = true) {
        var found: [String: AppItem] = [:]
        let fm = FileManager.default
        for root in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            let isCoreServices = root.path == "/System/Library/CoreServices"
            let entries = (try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .localizedNameKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for entry in entries {
                if entry.pathExtension.lowercased() == "app" {
                    if isCoreServices {
                        let base = entry.deletingPathExtension().lastPathComponent
                        // Only surface user-facing CoreServices apps (Finder, Screen Sharing, etc.)
                        let allowedCore = ["Finder", "Screen Sharing", "Archive Utility", "Directory Utility"]
                        guard allowedCore.contains(base) else { continue }
                    }
                    let item = Self.makeAppItem(at: entry)
                    if found[item.id] == nil { found[item.id] = item }
                } else if !isCoreServices {
                    // Check one subfolder deep (e.g. /Applications/Utilities or /Applications/Setapp)
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    let subEntries = (try? fm.contentsOfDirectory(
                        at: entry,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    for sub in subEntries where sub.pathExtension.lowercased() == "app" {
                        let item = Self.makeAppItem(at: sub)
                        if found[item.id] == nil { found[item.id] = item }
                    }
                }
            }
        }
        if includeSystemSettings {
            for pane in Self.systemSettingsPanes {
                found[pane.id] = pane
            }
        }
        let sorted = found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        lock.withLock { items = sorted }
    }

    public var count: Int { lock.withLock { items.count } }
    public var allApps: [AppItem] { lock.withLock { items } }

    /// Instant in-memory fuzzy + acronym search ranked with optional exponential-decay frecency.
    public func match(_ rawQuery: String, frecency: FrecencyStore? = nil, limit: Int = 8) -> [AppItem] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty, limit > 0 else { return [] }
        let snapshot = lock.withLock { items }
        var scored: [(AppItem, Double)] = []
        scored.reserveCapacity(16)
        for item in snapshot {
            guard let base = Self.matchScore(query: query, item: item) else { continue }
            let freqBoost = frecency.map { min($0.score(for: item.id) * 8.0, 40.0) } ?? 0
            // Slightly prefer real apps over System Settings panes on exact ties.
            let tieAdjust = item.isSystemSetting ? -1.0 : 0.0
            scored.append((item, base + freqBoost + tieAdjust))
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.name.localizedCaseInsensitiveCompare($1.0.name) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    static func makeAppItem(at url: URL) -> AppItem {
        let rawName = url.deletingPathExtension().lastPathComponent
        let bundle = Bundle(url: url)
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? rawName
        let bundleID = bundle?.bundleIdentifier
        return AppItem(
            id: url.standardizedFileURL.path,
            name: displayName,
            bundleID: bundleID,
            url: url,
            acronyms: Self.acronym(of: displayName),
            isSystemSetting: false
        )
    }

    static func acronym(of name: String) -> String {
        var letters = ""
        let words = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        for word in words {
            if let first = word.first { letters.append(first.lowercased()) }
            // Also include internal CamelCase capitals (e.g. "AppStore" -> "as")
            for ch in word.dropFirst() where ch.isUppercase {
                letters.append(ch.lowercased())
            }
        }
        return letters
    }

    private static func matchScore(query: String, item: AppItem) -> Double? {
        let lower = item.name.lowercased()
        if lower == query { return 120 }
        if lower.hasPrefix(query) { return 100 - Double(lower.count - query.count) * 0.1 }
        if !item.acronyms.isEmpty && item.acronyms.hasPrefix(query) { return 88 }
        if lower.contains(" " + query) { return 84 }
        if lower.contains(query) { return 72 }
        if let bundleID = item.bundleID?.lowercased(), bundleID.hasSuffix("." + query) {
            return 68
        }
        // Subsequence fuzzy match (e.g. "sfr" -> "Safari", "vsc" -> "Visual Studio Code")
        if let fuzzy = fuzzySubsequence(query: query, target: lower) {
            return fuzzy
        }
        return nil
    }

    private static func fuzzySubsequence(query: String, target: String) -> Double? {
        guard query.count >= 2, query.count <= target.count else { return nil }
        var tIdx = target.startIndex
        var consecutive = 0
        var maxConsecutive = 0
        var matchedFirst = false
        for (offset, qChar) in query.enumerated() {
            var found = false
            while tIdx < target.endIndex {
                if target[tIdx] == qChar {
                    if offset == 0 && tIdx == target.startIndex { matchedFirst = true }
                    consecutive += 1
                    maxConsecutive = max(maxConsecutive, consecutive)
                    tIdx = target.index(after: tIdx)
                    found = true
                    break
                } else {
                    consecutive = 0
                    tIdx = target.index(after: tIdx)
                }
            }
            if !found { return nil }
        }
        let bonus = (matchedFirst ? 10.0 : 0.0) + Double(maxConsecutive) * 3.0
        let lengthPenalty = Double(target.count - query.count) * 0.25
        return max(30.0, 50.0 + bonus - lengthPenalty)
    }

    static let systemSettingsPanes: [AppItem] = [
        ("Wi-Fi Settings", "x-apple.systempreferences:com.apple.wifi-settings-extension"),
        ("Bluetooth Settings", "x-apple.systempreferences:com.apple.BluetoothSettings"),
        ("Network Settings", "x-apple.systempreferences:com.apple.Network-Settings.extension"),
        ("Sound Settings", "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
        ("Displays Settings", "x-apple.systempreferences:com.apple.Displays-Settings.extension"),
        ("Keyboard Settings", "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"),
        ("Privacy & Security Settings", "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"),
        ("Appearance Settings", "x-apple.systempreferences:com.apple.Appearance-Settings.extension"),
        ("Battery Settings", "x-apple.systempreferences:com.apple.Battery-Settings.extension"),
        ("General Settings", "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"),
    ].compactMap { title, urlString in
        guard let url = URL(string: urlString) else { return nil }
        return AppItem(
            id: urlString,
            name: title,
            bundleID: "com.apple.systempreferences",
            url: url,
            acronyms: AppCatalog.acronym(of: title),
            isSystemSetting: true
        )
    }
}
