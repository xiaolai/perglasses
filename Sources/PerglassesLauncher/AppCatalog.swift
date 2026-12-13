import Foundation
import PerglassesCore

/// An installed application or System Settings pane discoverable by the instant App Launcher.
public struct AppItem: Identifiable, Equatable, Sendable {
    public let id: String             // canonical path or x-apple.systempreferences URL
    public let name: String           // display name ("Safari", "System Settings", "Display")
    public let bundleID: String?
    public let url: URL
    public let acronyms: String       // e.g. "vsc" for "Visual Studio Code"
    public let isSystemSetting: Bool
    /// All discovered localized & canonical names (`InfoPlist.loctable`, `*.lproj/InfoPlist.strings`,
    /// `FileManager.displayName`, `CFBundleDisplayName`, `CFBundleName`, bundle filename).
    public let localizedNames: [String]
    /// Folded Latin-script localized names from non-preferred system locales (exact full-name match only so
    /// unrelated foreign words like Czech "Lístečky" or Slovak "Prehliadač lístkov" never hijack partial English queries).
    public let exactOnlyLatinFoldedNames: Set<String>
    /// Precomputed multilingual search keys (folded, Pinyin/Romaji, initials, Hangul Choseong) for `<0.5 ms` matching.
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    /// Optional SF Symbol icon name (populated for System Settings panes).
    public let symbolName: String?
    /// Sub-setting / intent keywords (e.g. `"Dark Mode"`, `"深色模式"`, `"Night Shift"`) for System Settings panes.
    public let keywords: [String]
    /// Precomputed multilingual search keys for `keywords` (nil when `keywords` is empty).
    public let keywordSearchKeys: MultilingualSearchNormalizer.CombinedSearchKeys?

    public init(
        id: String,
        name: String,
        bundleID: String?,
        url: URL,
        acronyms: String,
        isSystemSetting: Bool = false,
        localizedNames: [String] = [],
        exactOnlyLatinNames: [String] = [],
        symbolName: String? = nil,
        keywords: [String] = []
    ) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.url = url
        self.acronyms = acronyms
        self.isSystemSetting = isSystemSetting
        self.symbolName = symbolName
        var dedupedKeywords: [String] = []
        var seenKeywords = Set<String>()
        for kw in keywords {
            let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seenKeywords.insert(trimmed).inserted {
                dedupedKeywords.append(trimmed)
            }
        }
        self.keywords = dedupedKeywords
        if let firstKW = dedupedKeywords.first {
            self.keywordSearchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
                primaryName: firstKW,
                aliases: Array(dedupedKeywords.dropFirst())
            )
        } else {
            self.keywordSearchKeys = nil
        }
        var deduped: [String] = []
        var seen = Set<String>()
        for candidate in [name] + localizedNames {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                deduped.append(trimmed)
            }
        }
        self.localizedNames = deduped
        var exactFolded = Set<String>()
        for candidate in exactOnlyLatinNames {
            let folded = MultilingualSearchNormalizer.fold(candidate.trimmingCharacters(in: .whitespacesAndNewlines))
            if !folded.isEmpty {
                exactFolded.insert(folded)
                let compact = MultilingualSearchNormalizer.compactAlphaNumeric(folded)
                if !compact.isEmpty { exactFolded.insert(compact) }
            }
        }
        self.exactOnlyLatinFoldedNames = exactFolded
        let baseKeys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: name, aliases: deduped)
        if !acronyms.isEmpty && !baseKeys.initials.contains(acronyms.lowercased()) {
            self.searchKeys = MultilingualSearchNormalizer.CombinedSearchKeys(
                primaryFolded: baseKeys.primaryFolded,
                primaryCompact: baseKeys.primaryCompact,
                foldedNames: baseKeys.foldedNames,
                compactNames: baseKeys.compactNames,
                latinSpaced: baseKeys.latinSpaced,
                latinCompact: baseKeys.latinCompact,
                initials: [MultilingualSearchNormalizer.fold(acronyms)] + baseKeys.initials,
                hangulChoseongs: baseKeys.hangulChoseongs
            )
        } else {
            self.searchKeys = baseKeys
        }
    }
}

/// Direct directory-walk App Launcher catalog with global multilingual fuzzy, localized-name,
/// Pinyin/Romaji/Hangul-Choseong, and acronym matching (`<0.5 ms` per query in memory).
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
        let fm = FileManager.default
        var appURLs: [URL] = []
        var seenIDs = Set<String>()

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
                    let id = entry.standardizedFileURL.path
                    if seenIDs.insert(id).inserted { appURLs.append(entry) }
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
                        let id = sub.standardizedFileURL.path
                        if seenIDs.insert(id).inserted { appURLs.append(sub) }
                    }
                }
            }
        }

        // Build AppItems (including localized bundle names + precomputed multilingual search keys) in parallel.
        let discoveredURLs = appURLs
        let builtItems: [AppItem]
        if discoveredURLs.count >= 4 {
            final class BuildBuffer: @unchecked Sendable {
                private let lock = NSLock()
                private var slots: [AppItem?]
                init(count: Int) { slots = Array(repeating: nil, count: count) }
                func set(_ item: AppItem, at index: Int) { lock.withLock { slots[index] = item } }
                func snapshot() -> [AppItem] { lock.withLock { slots.compactMap { $0 } } }
            }
            let buffer = BuildBuffer(count: discoveredURLs.count)
            DispatchQueue.concurrentPerform(iterations: discoveredURLs.count) { index in
                buffer.set(Self.makeAppItem(at: discoveredURLs[index]), at: index)
            }
            builtItems = buffer.snapshot()
        } else {
            builtItems = discoveredURLs.map { Self.makeAppItem(at: $0) }
        }

        var found: [String: AppItem] = [:]
        found.reserveCapacity(builtItems.count + (includeSystemSettings ? Self.systemSettingsPanes.count : 0))
        for item in builtItems where found[item.id] == nil {
            found[item.id] = item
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

    /// Instant in-memory multilingual fuzzy + localized + transliteration + acronym search ranked with frecency.
    public func match(_ rawQuery: String, frecency: FrecencyStore? = nil, limit: Int = 8) -> [AppItem] {
        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty, limit > 0 else { return [] }
        let snapshot = lock.withLock { items }
        var scored: [(AppItem, Double)] = []
        scored.reserveCapacity(16)
        for item in snapshot {
            guard let base = Self.matchScore(query: prepared, item: item) else { continue }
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
        let bundleDisplayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        let bundleName = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        let systemDisplayName = Self.stripAppExtension(FileManager.default.displayName(atPath: url.path))
        let displayName = bundleDisplayName ?? (!systemDisplayName.isEmpty ? systemDisplayName : rawName)
        let bundleID = bundle?.bundleIdentifier

        var aliases: [String] = []
        aliases.reserveCapacity(16)
        for candidate in [displayName, systemDisplayName, bundleDisplayName, bundleName, rawName].compactMap({ $0 }) {
            if !candidate.isEmpty { aliases.append(candidate) }
        }
        let localized = Self.readLocalizedBundleNames(at: url)
        aliases.append(contentsOf: localized.preferred)

        return AppItem(
            id: url.standardizedFileURL.path,
            name: displayName,
            bundleID: bundleID,
            url: url,
            acronyms: Self.acronym(of: displayName),
            isSystemSetting: false,
            localizedNames: aliases,
            exactOnlyLatinNames: localized.exactOnlyLatin
        )
    }

    struct LocalizedBundleNames: Sendable {
        let preferred: [String]
        let exactOnlyLatin: [String]
    }

    /// Base language codes (e.g. `"en"`, `"zh"`) active in the user's macOS `Locale.preferredLanguages`,
    /// always including `"en"` as the canonical macOS app language.
    private static func preferredLanguageBases() -> Set<String> {
        var bases: Set<String> = ["en", "base"]
        for identifier in Locale.preferredLanguages {
            let base = baseLanguageCode(of: identifier)
            if !base.isEmpty { bases.insert(base) }
        }
        return bases
    }

    private static func baseLanguageCode(of localeIdentifier: String) -> String {
        let lowered = localeIdentifier.lowercased()
        if let idx = lowered.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lowered[..<idx])
        }
        return lowered
    }

    /// True when the string contains any non-Latin script scalar (Han, Kana, Hangul, Arabic, Hebrew,
    /// Cyrillic, Greek, Thai, Devanagari, etc.) so global multilingual & transliteration queries always work.
    private static func containsNonLatinScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x0250 { continue }                         // ASCII + Latin-1 + Latin Extended-A/B
            if (0x1E00...0x1EFF).contains(v) { continue }      // Latin Extended Additional (Vietnamese, etc.)
            if (0x2000...0x206F).contains(v) { continue }      // General punctuation / quotes / dashes
            if (0x0300...0x036F).contains(v) { continue }      // Combining diacritical marks
            return true
        }
        return false
    }

    /// Reads localized app display names across installed locales of an `.app` bundle:
    /// 1. `Contents/Resources/InfoPlist.loctable` (modern macOS system apps: Notes, System Settings, Safari, etc.)
    /// 2. `Contents/Resources/*.lproj/InfoPlist.strings` (third-party apps: WeChat, KakaoTalk, etc.)
    ///
    /// Preferred-locale names and non-Latin-script names (Chinese, Japanese, Korean, Arabic, Hebrew, etc.)
    /// receive full prefix/word-boundary/transliteration matching. Non-preferred foreign Latin-script names
    /// (e.g., Czech "Lístečky" or Slovenian "Listki" on Stickies, Czech "Prohlížeč lístků" on Ticket Viewer)
    /// are routed to `exactOnlyLatin` so typing a full foreign name like "notizen" still finds Notes without
    /// partial English queries like "list" producing unrelated foreign-locale garbage hits.
    static func readLocalizedBundleNames(at appURL: URL) -> LocalizedBundleNames {
        let fm = FileManager.default
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let activeBases = preferredLanguageBases()
        var preferred: [String] = []
        var exactOnlyLatin: [String] = []
        var seenPreferred = Set<String>()
        var seenExactOnly = Set<String>()

        func appendName(_ value: Any?, localeKey: String) {
            guard let str = value as? String else { return }
            let trimmed = stripAppExtension(str.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !trimmed.isEmpty else { return }
            let base = baseLanguageCode(of: localeKey)
            if activeBases.contains(base) || containsNonLatinScript(trimmed) {
                if seenPreferred.insert(trimmed).inserted {
                    preferred.append(trimmed)
                }
            } else {
                if seenExactOnly.insert(trimmed).inserted {
                    exactOnlyLatin.append(trimmed)
                }
            }
        }

        // 1. Modern macOS InfoPlist.loctable (single fast binary plist containing all locales)
        let loctableURL = resourcesURL.appendingPathComponent("InfoPlist.loctable")
        if fm.fileExists(atPath: loctableURL.path),
           let loctable = NSDictionary(contentsOf: loctableURL) as? [String: [String: Any]] {
            for (localeKey, localeEntries) in loctable {
                appendName(localeEntries["CFBundleDisplayName"], localeKey: localeKey)
                appendName(localeEntries["CFBundleName"], localeKey: localeKey)
            }
        }

        // 2. Classic *.lproj/InfoPlist.strings (third-party bundles and custom localizations)
        if let entries = try? fm.contentsOfDirectory(atPath: resourcesURL.path) {
            for entry in entries where entry.hasSuffix(".lproj") {
                let localeKey = String(entry.dropLast(6))
                let stringsURL = resourcesURL
                    .appendingPathComponent(entry, isDirectory: true)
                    .appendingPathComponent("InfoPlist.strings")
                if fm.fileExists(atPath: stringsURL.path),
                   let dict = NSDictionary(contentsOf: stringsURL) as? [String: Any] {
                    appendName(dict["CFBundleDisplayName"], localeKey: localeKey)
                    appendName(dict["CFBundleName"], localeKey: localeKey)
                }
            }
        }

        return LocalizedBundleNames(preferred: preferred, exactOnlyLatin: exactOnlyLatin)
    }

    private static func stripAppExtension(_ name: String) -> String {
        if name.lowercased().hasSuffix(".app") {
            return String(name.dropLast(4))
        }
        return name
    }

    static func acronym(of name: String) -> String {
        MultilingualSearchNormalizer.acronym(of: name)
    }

    private static func matchScore(query: MultilingualSearchNormalizer.PreparedQuery, item: AppItem) -> Double? {
        let q = query.folded
        let qc = query.compact
        let keys = item.searchKeys

        var best: Double?
        func consider(_ score: Double) {
            if best == nil || score > best! { best = score }
        }

        // 1. Korean Hangul Choseong initial-consonant queries (e.g. "ㅋㅌ" -> "카카오톡" / "카톡")
        if query.isChoseongOnly, !query.choseong.isEmpty {
            let qCho = query.choseong
            for cho in keys.hangulChoseongs {
                if cho == qCho {
                    consider(115)
                } else if cho.hasPrefix(qCho) {
                    consider(100 - Double(cho.count - qCho.count) * 0.2)
                } else if cho.first == qCho.first, fuzzySubsequence(query: qCho, target: cho) != nil {
                    consider(88 - Double(cho.count - qCho.count) * 0.2)
                } else if cho.contains(qCho) {
                    let base = qCho.count >= 3 ? 90.0 : 82.0
                    consider(base - Double(cho.count - qCho.count) * 0.2)
                } else if fuzzySubsequence(query: qCho, target: cho) != nil {
                    consider(80 - Double(cho.count - qCho.count) * 0.2)
                }
            }
            if let kwKeys = item.keywordSearchKeys {
                for cho in kwKeys.hangulChoseongs {
                    if cho == qCho {
                        consider(104)
                    } else if qCho.count >= 2, cho.hasPrefix(qCho) {
                        consider(92 - Double(cho.count - qCho.count) * 0.2)
                    }
                }
            }
            if let best { return best }
        }

        // 2. Primary display name (folded & compact)
        if keys.primaryFolded == q || (!qc.isEmpty && keys.primaryCompact == qc) {
            consider(120)
        } else if keys.primaryFolded.hasPrefix(q) {
            consider(100 - Double(keys.primaryFolded.count - q.count) * 0.1)
        } else if !qc.isEmpty && keys.primaryCompact.hasPrefix(qc) {
            consider(99 - Double(keys.primaryCompact.count - qc.count) * 0.1)
        }

        // 3. All localized names (exact / prefix / word-boundary / contains)
        for folded in keys.foldedNames {
            if folded == q {
                consider(118)
            } else if folded.hasPrefix(q) {
                consider(98 - Double(folded.count - q.count) * 0.1)
            } else if folded.contains(" " + q) {
                consider(84)
            } else if folded.contains(q) {
                consider(72)
            }
        }
        if !qc.isEmpty {
            for compact in keys.compactNames {
                if compact == qc {
                    consider(117)
                } else if compact.hasPrefix(qc) {
                    consider(97 - Double(compact.count - qc.count) * 0.1)
                }
            }
        }

        // 3b. Non-preferred foreign Latin-script localized names: exact full-name match ONLY
        // (e.g. "notizen" -> Notes, while "list" never partially matches Czech "Lístečky" or Slovak "Prehliadač lístkov").
        if !item.exactOnlyLatinFoldedNames.isEmpty {
            if item.exactOnlyLatinFoldedNames.contains(q)
                || (!qc.isEmpty && item.exactOnlyLatinFoldedNames.contains(qc)) {
                consider(95)
            }
        }

        // 4. Transliterated Latin forms (Pinyin, Japanese Romaji, Korean Revised Romanization)
        if query.isASCIIAlphaNumeric {
            for latin in keys.latinCompact {
                if latin == qc {
                    consider(96)
                } else if latin.hasPrefix(qc) {
                    consider(90 - Double(latin.count - qc.count) * 0.1)
                }
            }
            for spaced in keys.latinSpaced {
                if spaced == q {
                    consider(96)
                } else if spaced.hasPrefix(q) {
                    consider(89 - Double(spaced.count - q.count) * 0.1)
                } else if spaced.contains(" " + q) {
                    consider(82)
                }
            }

            // 5. Acronyms & transliterated initials (e.g. "wx" -> 微信, "bwl" -> 备忘录, "vsc" -> Visual Studio Code)
            for initStr in keys.initials {
                if initStr == qc {
                    consider(92)
                } else if initStr.hasPrefix(qc) {
                    consider(88 - Double(initStr.count - qc.count) * 0.1)
                }
            }
        } else if !item.acronyms.isEmpty && item.acronyms.hasPrefix(q) {
            consider(88)
        }

        // 5b. Sub-setting / intent keywords (e.g. "dark mode", "深色模式", "night shift", "firewall", "dns")
        if let kwKeys = item.keywordSearchKeys {
            for folded in kwKeys.foldedNames {
                if folded == q {
                    consider(106)
                } else if q.count >= 2, folded.hasPrefix(q) {
                    consider(90 - Double(folded.count - q.count) * 0.1)
                } else if q.count >= 3, folded.contains(" " + q) {
                    consider(80)
                }
            }
            if !qc.isEmpty {
                for compact in kwKeys.compactNames {
                    if compact == qc {
                        consider(105)
                    } else if qc.count >= 3, compact.hasPrefix(qc) {
                        consider(89 - Double(compact.count - qc.count) * 0.1)
                    }
                }
            }
            if query.isASCIIAlphaNumeric && qc.count >= 2 {
                for latin in kwKeys.latinCompact {
                    if latin == qc {
                        consider(94)
                    } else if qc.count >= 3, latin.hasPrefix(qc) {
                        consider(86 - Double(latin.count - qc.count) * 0.1)
                    }
                }
                for spaced in kwKeys.latinSpaced {
                    if spaced == q {
                        consider(94)
                    } else if q.count >= 3, spaced.hasPrefix(q) {
                        consider(85 - Double(spaced.count - q.count) * 0.1)
                    } else if q.count >= 3, spaced.contains(" " + q) {
                        consider(78)
                    }
                }
            }
        }

        // 6. Bundle ID suffix match
        if let bundleID = item.bundleID?.lowercased(), bundleID.hasSuffix("." + q) {
            consider(68)
        }

        // 7. Tight word-anchored subsequence match on primary app display name only (e.g. "sfr" -> "Safari", "fndr" -> "Finder").
        // Excluded for System Settings panes (whose shared "Settings" suffix would otherwise create false positives
        // such as "list" -> "[L]ogin [I]tems & ... [S]e[t]tings").
        if best == nil, !item.isSystemSetting {
            if let fuzzy = tightWordSubsequence(query: q, target: keys.primaryFolded) {
                consider(fuzzy)
            }
        }

        return best
    }

    /// Strict word-anchored subsequence matcher for primary app display names:
    /// - Requires `query.count >= 3` and single-token query (no spaces).
    /// - First query character MUST land on a word start (`index 0` or after a separator).
    /// - Each subsequent character MUST either occur within 2 skipped characters inside the SAME word
    ///   OR jump directly to the start of a later word (never jumping mid-word across spaces).
    /// - Single-word matches must span at most `2 * query.count` characters (`"sfr"` -> `"safari"`, `"fndr"` -> `"finder"`).
    private static func tightWordSubsequence(query: String, target: String) -> Double? {
        guard query.count >= 3, !query.contains(" "), query.count <= target.count else { return nil }
        let qChars = Array(query)
        let tChars = Array(target)

        func isAlphaNum(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber
        }

        var isWordStart = Array(repeating: false, count: tChars.count)
        for i in 0..<tChars.count {
            isWordStart[i] = isAlphaNum(tChars[i]) && (i == 0 || !isAlphaNum(tChars[i - 1]))
        }

        var bestScore: Double?

        for start in 0..<tChars.count where isWordStart[start] && tChars[start] == qChars[0] {
            var pos = start
            var lastMatched = start
            var crossedWords = false
            var consecutive = 1
            var maxConsecutive = 1
            var matchedAll = true

            for qi in 1..<qChars.count {
                let needed = qChars[qi]
                var nextMatch: Int?

                // 1. Prefer a compact intra-word match (at most 2 skipped characters before any word separator).
                var skipped = 0
                var cursor = pos + 1
                while cursor < tChars.count && isAlphaNum(tChars[cursor]) && skipped <= 2 {
                    if tChars[cursor] == needed {
                        nextMatch = cursor
                        break
                    }
                    skipped += 1
                    cursor += 1
                }

                // 2. Otherwise allow jumping cleanly to the start of a subsequent word.
                if nextMatch == nil {
                    var scan = pos + 1
                    while scan < tChars.count {
                        if isWordStart[scan] && tChars[scan] == needed {
                            nextMatch = scan
                            crossedWords = true
                            break
                        }
                        scan += 1
                    }
                }

                guard let found = nextMatch else {
                    matchedAll = false
                    break
                }
                if found == pos + 1 {
                    consecutive += 1
                    maxConsecutive = max(maxConsecutive, consecutive)
                } else {
                    consecutive = 1
                }
                pos = found
                lastMatched = found
            }

            guard matchedAll else { continue }
            let span = lastMatched - start + 1
            if !crossedWords && span > qChars.count * 2 {
                continue
            }
            let bonus = (start == 0 ? 10.0 : 4.0) + Double(maxConsecutive) * 3.0
            let lengthPenalty = Double(tChars.count - qChars.count) * 0.25
            let score = max(35.0, 52.0 + bonus - lengthPenalty)
            if bestScore == nil || score > bestScore! {
                bestScore = score
            }
        }

        return bestScore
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

    /// Complete catalog of verified macOS 26/27 System Settings panes (`x-apple.systempreferences:com.apple.*`)
    /// with pane-specific SF Symbols, localized names, and multilingual sub-setting keywords.
    public static let systemSettingsPanes: [AppItem] = [
        // 1. Apple Account
        (
            "Apple Account Settings",
            "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
            "person.crop.circle.fill",
            ["Apple Account", "Apple ID", "iCloud", "Apple 账户", "Apple 帳戶", "Apple Account", "Apple 계정", "Compte Apple", "Cuenta de Apple", "حساب Apple"],
            ["iCloud Drive", "iCloud Backup", "Find My", "Sign In", "Subscriptions", "Media & Purchases", "Family Sharing", "云同步", "查找我的", "订阅", "サインイン", "아이클라우드", "Abmelden"]
        ),
        // 2. Wi-Fi
        (
            "Wi-Fi Settings",
            "x-apple.systempreferences:com.apple.wifi-settings-extension",
            "wifi",
            ["Wi-Fi", "无线局域网", "無線網路", "ワイファイ", "와이파이", "WLAN", "الواي فاي"],
            ["Wireless", "Hotspot", "SSID", "Personal Hotspot", "Known Networks", "热点", "无线网络", "WiFi", "無線LAN", "무선 네트워크", "Point d'accès", "Punto de acceso"]
        ),
        // 3. Bluetooth
        (
            "Bluetooth Settings",
            "x-apple.systempreferences:com.apple.BluetoothSettings",
            "dot.radiowaves.left.and.right",
            ["Bluetooth", "蓝牙", "藍牙", "ブルートゥース", "블루투스", "البلوتوث"],
            ["AirPods", "Headphones", "Pair Device", "Wireless Keyboard", "Wireless Mouse", "耳机", "配对", "无线设备", "ペアリング", "에어팟", "Kopfhörer", "Écouteurs"]
        ),
        // 4. Network
        (
            "Network Settings",
            "x-apple.systempreferences:com.apple.Network-Settings.extension",
            "network",
            ["Network", "网络", "網路", "ネットワーク", "네트워크", "Netzwerk", "Réseau", "Red", "الشبكة", "Сеть"],
            ["DNS", "Proxy", "Firewall", "IP Address", "Ethernet", "DHCP", "TCP/IP", "SOCKS", "HTTP Proxy", "代理", "防火墙", "以太网", "ファイアウォール", "プロキシ", "방화벽", "프록시", "Pare-feu", "Cortafuegos"]
        ),
        // 5. VPN
        (
            "VPN Settings",
            "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
            "lock.shield.fill",
            ["VPN", "虚拟专用网", "虛擬私人網路", "가상 사설망", "الشبكة الافتراضية"],
            ["WireGuard", "IKEv2", "L2TP", "Tunnel", "Tailscale", "Network Extension", "翻墙", "代理隧道", "VPN接続", "터널"]
        ),
        // 6. Battery
        (
            "Battery Settings",
            "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            "battery.100percent",
            ["Battery", "Energy", "电池", "電池", "バッテリー", "배터리", "Batterie", "Batería", "البطارية", "Аккумулятор"],
            ["Low Power Mode", "Battery Health", "Optimized Battery Charging", "Power Adapter", "Energy Mode", "省电模式", "低电量模式", "电池健康", "省電力モード", "저전력 모드", "Stromsparmodus", "Mode économie"]
        ),
        // 7. General
        (
            "General Settings",
            "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
            "gearshape.fill",
            ["General", "通用", "一般", "일반", "Allgemein", "Général", "عام", "Основные"],
            ["System Settings", "System Preferences", "Settings", "Preferences", "系统设置", "偏好设置", "システム設定", "시스템 설정", "Einstellungen", "Réglages", "Ajustes"]
        ),
        // 8. About
        (
            "About This Mac Settings",
            "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension",
            "macbook",
            ["About", "About This Mac", "关于本机", "關於這台 Mac", "このMacについて", "이 Mac에 관하여", "Über diesen Mac", "À propos", "Acerca de"],
            ["Serial Number", "macOS Version", "Chip", "Memory", "AppleCare", "System Report", "序列号", "系统版本", "内存", "シリアル番号", "일련번호"]
        ),
        // 9. Software Update
        (
            "Software Update Settings",
            "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
            "arrow.triangle.2.circlepath",
            ["Software Update", "软件更新", "軟體更新", "ソフトウェアアップデート", "소프트웨어 업데이트", "Softwareupdate", "Mise à jour logicielle", "Actualización de software", "تحديث البرامج"],
            ["Update", "Upgrade macOS", "Beta Updates", "Automatic Updates", "Security Responses", "更新", "升级系统", "自动更新", "アップデート", "업데이트", "Aktualisierung"]
        ),
        // 10. Storage
        (
            "Storage Settings",
            "x-apple.systempreferences:com.apple.settings.Storage",
            "internaldrive.fill",
            ["Storage", "储存空间", "儲存空間", "ストレージ", "저장 공간", "Speicher", "Stockage", "Almacenamiento", "التخزين"],
            ["Disk Space", "Free Space", "Optimize Storage", "Empty Trash Automatically", "System Data", "磁盘空间", "清理空间", "容量", "空き容量", "디스크 공간", "Speicherplatz"]
        ),
        // 11. AirDrop & Handoff
        (
            "AirDrop & Handoff Settings",
            "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
            "dot.radiowaves.up.forward",
            ["AirDrop & Handoff", "AirDrop", "Handoff", "隔空投送与接力", "隔空投送", "AirDrop と Handoff", "AirDrop 및 Handoff", "AirDrop et Handoff"],
            ["AirPlay Receiver", "Continuity", "Universal Clipboard", "Sidecar", "接力", "隔空播放", "通用剪贴板", "エアドロップ", "에어드롭"]
        ),
        // 12. Login Items & Extensions
        (
            "Login Items & Extensions Settings",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "arrow.right.to.line.circle.fill",
            ["Login Items & Extensions", "Login Items", "登录项与扩展", "登录项", "登入項目", "ログイン項目", "로그인 항목", "Anmeldeobjekte", "Ouverture"],
            ["Open at Login", "Startup Apps", "Launch Agents", "Background Items", "Extensions", "开机启动", "自启动", "后台运行", "自動起動", "시작 프로그램"]
        ),
        // 13. Language & Region
        (
            "Language & Region Settings",
            "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            "globe",
            ["Language & Region", "语言与地区", "語言與地區", "言語と地域", "언어 및 지역", "Sprache & Region", "Langue et région", "Idioma y región", "اللغة والمنطقة"],
            ["System Language", "Locale", "Temperature Unit", "Measurement System", "Calendar Format", "First Day of Week", "Live Text", "语言", "地区", "华氏摄氏", "言語", "언어"]
        ),
        // 14. Date & Time
        (
            "Date & Time Settings",
            "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
            "clock.fill",
            ["Date & Time", "日期与时间", "日期與時間", "日付と時刻", "날짜 및 시간", "Datum & Uhrzeit", "Date et heure", "Fecha y hora", "التاريخ والوقت"],
            ["Time Zone", "24-Hour Time", "Clock", "NTP", "Time Server", "时区", "24小时制", "时钟", "タイムゾーン", "시간대", "Zeitzone"]
        ),
        // 15. Sharing
        (
            "Sharing Settings",
            "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            "person.2.wave.2.fill",
            ["Sharing", "共享", "共享設定", "共有", "공유", "Teilen", "Partage", "Compartir", "المشاركة"],
            ["File Sharing", "Screen Sharing", "Remote Login", "SSH", "SMB", "Hostname", "Local Hostname", "Content Caching", "文件共享", "屏幕共享", "远程登录", "画面共有", "원격 로그인"]
        ),
        // 16. Time Machine
        (
            "Time Machine Settings",
            "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension",
            "clock.arrow.circlepath",
            ["Time Machine", "时间机器", "時光機", "タイムマシン", "타임머신"],
            ["Backup", "Backup Disk", "Restore", "Snapshots", "备份", "自动备份", "バックアップ", "백업", "Datensicherung", "Sauvegarde"]
        ),
        // 17. Startup Disk
        (
            "Startup Disk Settings",
            "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension",
            "externaldrive.fill",
            ["Startup Disk", "启动磁盘", "啟動磁碟", "起動ディスク", "시동 디스크", "Startvolume", "Disque de démarrage", "Disco de arranque"],
            ["Boot Disk", "Boot Volume", "Target Disk Mode", "启动卷", "引导盘", "ブートディスク"]
        ),
        // 18. Transfer or Reset
        (
            "Transfer or Reset Settings",
            "x-apple.systempreferences:com.apple.Transfer-Reset-Settings.extension",
            "arrow.counterclockwise.circle.fill",
            ["Transfer or Reset", "传输或还原", "移轉或重置", "転送またはリセット", "전송 또는 재설정", "Übertragen oder zurücksetzen", "Transférer ou réinitialiser"],
            ["Erase All Content and Settings", "Factory Reset", "Migration Assistant", "抹掉所有内容", "恢复出厂设置", "初期化", "초기화"]
        ),
        // 19. Accessibility
        (
            "Accessibility Settings",
            "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
            "accessibility",
            ["Accessibility", "辅助功能", "輔助使用", "アクセシビリティ", "손쉬운 사용", "Bedienungshilfen", "Accessibilité", "Accesibilidad", "تسهيلات الاستخدام"],
            ["VoiceOver", "Zoom", "Reduce Motion", "Reduce Transparency", "Increase Contrast", "Pointer Size", "Captions", "Dictation", "Live Speech", "减少动态效果", "旁白", "缩放", "高对比度", "視差効果を減らす", "동작 줄이기"]
        ),
        // 20. Appearance
        (
            "Appearance Settings",
            "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            "circle.lefthalf.filled",
            ["Appearance", "外观", "外觀", "外観", "화면 모드", "Erscheinungsbild", "Apparence", "Aspecto", "المظهر"],
            ["Dark Mode", "Light Mode", "Accent Color", "Highlight Color", "Sidebar Icon Size", "Scroll Bars", "Theme", "Tint", "深色模式", "暗黑模式", "浅色模式", "强调色", "主题", "ダークモード", "ライトモード", "다크 모드", "Dunkelmodus", "Mode sombre", "Modo oscuro"]
        ),
        // 21. Apple Intelligence & Siri
        (
            "Apple Intelligence & Siri Settings",
            "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            "sparkles",
            ["Apple Intelligence & Siri", "Siri", "Apple Intelligence", "Apple 智能与 Siri", "Apple Intelligence と Siri", "Apple Intelligence 및 Siri"],
            ["Hey Siri", "Voice Assistant", "Siri Voice", "Type to Siri", "ChatGPT", "语音助手", "智能助手", "音声アシスタント"]
        ),
        // 22. Control Center
        (
            "Control Center Settings",
            "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            "switch.2",
            ["Control Center", "控制中心", "コントロールセンター", "제어 센터", "Kontrollzentrum", "Centre de contrôle", "Centro de control", "مركز التحكم"],
            ["Menu Bar", "Clock Options", "Battery Percentage", "Now Playing", "Sound in Menu Bar", "Wi-Fi in Menu Bar", "Automatically Hide Menu Bar", "菜单栏", "电池百分比", "メニューバー", "메뉴 막대"]
        ),
        // 23. Desktop & Dock
        (
            "Desktop & Dock Settings",
            "x-apple.systempreferences:com.apple.Desktop-Settings.extension",
            "dock.rectangle",
            ["Desktop & Dock", "桌面与程序坞", "桌面與 Dock", "デスクトップとDock", "데스크탑 및 Dock", "Schreibtisch & Dock", "Bureau et Dock", "Escritorio y Dock"],
            ["Dock", "Dock Size", "Auto-Hide Dock", "Magnification", "Stage Manager", "Hot Corners", "Mission Control", "Spaces", "Widgets", "Window Tiling", "Default Web Browser", "程序坞", "触发角", "台前调度", "调度中心", "默认浏览器", "ホットコーナー", "ステージマネージャ", "핫 코너", "Aktive Ecken"]
        ),
        // 24. Displays
        (
            "Displays Settings",
            "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            "sun.max.fill",
            ["Displays", "显示器", "顯示器", "ディスプレイ", "디스플레이", "Bildschirme", "Moniteurs", "Pantallas", "شاشات العرض", "Дисплеи"],
            ["Night Shift", "True Tone", "Resolution", "Refresh Rate", "ProMotion", "Brightness", "Color Profile", "Arrangement", "Mirroring", "HDR", "Sidecar", "External Monitor", "夜览", "原彩显示", "分辨率", "刷新率", "亮度", "外接显示器", "ナイトシフト", "解像度", "나이트 시프트", "해상도", "Auflösung", "Résolution"]
        ),
        // 25. Spotlight
        (
            "Spotlight Settings",
            "x-apple.systempreferences:com.apple.Spotlight-Settings.extension",
            "magnifyingglass",
            ["Spotlight", "聚焦", "スポットライト", "스포트라이트"],
            ["Search Privacy", "Search Results", "Siri Suggestions", "Indexing", "搜索隐私", "聚焦搜索", "検索プライバシー"]
        ),
        // 26. Wallpaper & Screen Saver
        (
            "Wallpaper & Screen Saver Settings",
            "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
            "photo.on.rectangle.angled",
            ["Wallpaper", "Screen Saver", "墙纸", "壁纸", "屏幕保护程序", "背景圖片", "壁紙", "スクリーンセーバ", "배경화면", "화면 보호기", "Hintergrundbild", "Fond d'écran", "Fondo de pantalla", "خلفية الشاشة"],
            ["Desktop Picture", "Dynamic Wallpaper", "Aerial", "Screensaver", "屏保", "桌面背景", "动态壁纸", "デスクトップピクチャ", "Bildschirmschoner", "Économiseur d'écran"]
        ),
        // 27. Notifications
        (
            "Notifications Settings",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "bell.badge.fill",
            ["Notifications", "通知", "알림", "Mitteilungen", "Notificaciones", "الإشعارات", "Уведомления"],
            ["Alerts", "Banners", "Badges", "Do Not Disturb", "Notification Center", "提醒", "横幅", "角标", "通知センター", "배지"]
        ),
        // 28. Sound
        (
            "Sound Settings",
            "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            "speaker.wave.3.fill",
            ["Sound", "Audio", "声音", "聲音", "サウンド", "사운드", "Ton", "Son", "Sonido", "الصوت", "Звук"],
            ["Volume", "Output Device", "Input Device", "Microphone", "Speakers", "Alert Sound", "Mute", "Balance", "音量", "扬声器", "麦克风", "输出设备", "输入设备", "オーディオ", "スピーカー", "마이크", "Lautstärke"]
        ),
        // 29. Focus
        (
            "Focus Settings",
            "x-apple.systempreferences:com.apple.Focus-Settings.extension",
            "moon.fill",
            ["Focus", "专注模式", "專注模式", "集中モード", "집중 모드", "Fokus", "Concentration", "Enfoque", "التركيز"],
            ["Do Not Disturb", "DND", "Work Focus", "Personal Focus", "Sleep Focus", "勿扰模式", "免打扰", "おやすみモード", "방해 금지 모드", "Nicht stören", "Ne pas déranger"]
        ),
        // 30. Screen Time
        (
            "Screen Time Settings",
            "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension",
            "hourglass",
            ["Screen Time", "屏幕使用时间", "螢幕使用時間", "スクリーンタイム", "스크린 타임", "Bildschirmzeit", "Temps d'écran", "Tiempo de uso"],
            ["App Limits", "Downtime", "Content & Privacy", "Parental Controls", "停用时间", "应用限额", "家长控制", "休止時間", "앱 시간 제한"]
        ),
        // 31. Lock Screen
        (
            "Lock Screen Settings",
            "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension",
            "lock.fill",
            ["Lock Screen", "锁定屏幕", "鎖定畫面", "ロック画面", "잠금 화면", "Sperrbildschirm", "Écran verrouillé", "Pantalla bloqueada", "شاشة القفل"],
            ["Require Password", "Sleep Display", "Start Screen Saver", "Lock Message", "Fast User Switching", "锁屏", "自动锁屏", "息屏时间", "画面ロック", "자동 잠금"]
        ),
        // 32. Privacy & Security
        (
            "Privacy & Security Settings",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            "hand.raised.fill",
            ["Privacy & Security", "Privacy", "Security", "隐私与安全性", "隱私權與安全性", "プライバシーとセキュリティ", "개인정보 보호 및 보안", "Datenschutz & Sicherheit", "Confidentialité et sécurité", "Privacidad y seguridad", "الخصوصية والأمن"],
            ["Full Disk Access", "Accessibility Permission", "Screen Recording", "Camera", "Microphone", "Location Services", "FileVault", "Lockdown Mode", "Gatekeeper", "App Permissions", "Input Monitoring", "Automation", "完全磁盘访问权限", "隐私", "安全", "定位服务", "录屏权限", "摄像头权限", "フルディスクアクセス", "전체 디스크 접근 권한", "Festplattenvollzugriff"]
        ),
        // 33. Touch ID & Password
        (
            "Touch ID & Password Settings",
            "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension",
            "touchid",
            ["Touch ID & Password", "Touch ID", "触控 ID 与密码", "Touch ID 與密碼", "Touch IDとパスワード", "Touch ID 및 암호", "Touch ID & Passwort", "Touch ID et mot de passe"],
            ["Fingerprint", "Change Password", "Apple Watch Unlock", "Login Password", "指纹", "修改密码", "手表解锁", "指紋認証", "지문", "Passwort ändern"]
        ),
        // 34. Users & Groups
        (
            "Users & Groups Settings",
            "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
            "person.2.fill",
            ["Users & Groups", "用户与群组", "使用者與群組", "ユーザとグループ", "사용자 및 그룹", "Benutzer:innen & Gruppen", "Utilisateurs et groupes", "Usuarios y grupos"],
            ["Add User", "Admin", "Guest User", "Automatic Login", "User Account", "添加用户", "管理员", "访客用户", "自動ログイン", "계정 추가"]
        ),
        // 35. Internet Accounts
        (
            "Internet Accounts Settings",
            "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
            "at",
            ["Internet Accounts", "互联网账户", "網際網路帳號", "インターネットアカウント", "인터넷 계정", "Internetaccounts", "Comptes Internet", "Cuentas de internet"],
            ["Mail Account", "Google Account", "Exchange", "CalDAV", "CardDAV", "IMAP", "邮箱账户", "日历账户", "メールアカウント"]
        ),
        // 36. Wallet & Apple Pay
        (
            "Wallet & Apple Pay Settings",
            "x-apple.systempreferences:com.apple.WalletSettingsExtension",
            "creditcard.fill",
            ["Wallet & Apple Pay", "Apple Pay", "钱包与 Apple Pay", "錢包與 Apple Pay", "ウォレットとApple Pay", "지갑 및 Apple Pay", "Wallet & Apple Pay"],
            ["Credit Card", "Payment", "Billing Address", "Shipping Address", "信用卡", "支付", "カード", "결제"]
        ),
        // 37. Keyboard
        (
            "Keyboard Settings",
            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            "keyboard.fill",
            ["Keyboard", "键盘", "鍵盤", "キーボード", "키보드", "Tastatur", "Clavier", "Teclado", "لوحة المفاتيح", "Клавиатура"],
            ["Keyboard Shortcuts", "Shortcuts", "Key Repeat", "Input Sources", "Text Replacement", "Dictation", "Modifier Keys", "Function Keys", "Caps Lock", "Spotlight Shortcut", "快捷键", "输入法", "按键重复", "修饰键", "听写", "キーボードショートカット", "入力ソース", "단축키", "입력 소스", "Kurzbefehle", "Raccourcis clavier"]
        ),
        // 38. Trackpad
        (
            "Trackpad Settings",
            "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            "hand.tap.fill",
            ["Trackpad", "触控板", "觸控式軌跡板", "トラックパッド", "트랙패드", "Pavé tactile"],
            ["Tap to Click", "Natural Scrolling", "Three Finger Drag", "Gestures", "Force Click", "Tracking Speed", "轻点来点按", "自然滚动", "手势", "跟踪速度", "タップでクリック", "탭하여 클릭"]
        ),
        // 39. Mouse
        (
            "Mouse Settings",
            "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
            "computermouse.fill",
            ["Mouse", "鼠标", "滑鼠", "マウス", "마우스", "Maus", "Souris", "Ratón", "الماوس"],
            ["Pointer Speed", "Tracking Speed", "Natural Scrolling", "Secondary Click", "Right Click", "Scroll Direction", "鼠标速度", "右键", "滚动方向", "スクロール方向", "마우스 속도"]
        ),
        // 40. Printers & Scanners
        (
            "Printers & Scanners Settings",
            "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
            "printer.fill",
            ["Printers & Scanners", "打印机与扫描仪", "印表機與掃描器", "プリンタとスキャナ", "프린터 및 스캐너", "Drucker & Scanner", "Imprimantes et scanners", "Impresoras y escáneres"],
            ["Print", "Add Printer", "AirPrint", "Scanner", "Print Queue", "Default Printer", "打印", "扫描", "添加打印机", "印刷", "프린터"]
        ),
        // 41. Game Center
        (
            "Game Center Settings",
            "x-apple.systempreferences:com.apple.Game-Center-Settings.extension",
            "gamecontroller.fill",
            ["Game Center", "游戏中心", "ゲームセンター", "게임 센터"],
            ["Achievements", "Friends", "Profile", "Nickname", "游戏成就"]
        ),
        // 42. Game Controllers
        (
            "Game Controllers Settings",
            "x-apple.systempreferences:com.apple.Game-Controller-Settings.extension",
            "dpad.fill",
            ["Game Controllers", "游戏控制器", "遊戲控制器", "ゲームコントローラ", "게임 컨트롤러", "Gamecontroller", "Manettes de jeu"],
            ["Gamepad", "Xbox Controller", "PlayStation", "DualSense", "Joystick", "手柄", "コントローラー", "조이스틱"]
        ),
    ].compactMap { title, urlString, symbol, aliases, keywords in
        guard let url = URL(string: urlString) else { return nil }
        return AppItem(
            id: urlString,
            name: title,
            bundleID: "com.apple.systempreferences",
            url: url,
            acronyms: AppCatalog.acronym(of: title),
            isSystemSetting: true,
            localizedNames: aliases,
            symbolName: symbol,
            keywords: keywords
        )
    }
}
