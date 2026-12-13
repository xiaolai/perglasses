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

    public init(
        id: String,
        name: String,
        bundleID: String?,
        url: URL,
        acronyms: String,
        isSystemSetting: Bool = false,
        localizedNames: [String] = [],
        exactOnlyLatinNames: [String] = []
    ) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.url = url
        self.acronyms = acronyms
        self.isSystemSetting = isSystemSetting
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
                } else if cho.contains(qCho) {
                    consider(90 - Double(cho.count - qCho.count) * 0.2)
                } else if fuzzySubsequence(query: qCho, target: cho) != nil {
                    consider(86 - Double(cho.count - qCho.count) * 0.2)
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

        // 6. Bundle ID suffix match
        if let bundleID = item.bundleID?.lowercased(), bundleID.hasSuffix("." + q) {
            consider(68)
        }

        // 7. Tight word-anchored subsequence match on primary display name only (e.g. "sfr" -> "Safari", "fndr" -> "Finder").
        // Rejects scattered mid-word subsequences across unrelated multi-word names (e.g. "list" -> "Wireless Diagnostics"
        // or "Folder Actions Setup").
        if best == nil {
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

    static let systemSettingsPanes: [AppItem] = [
        (
            "Wi-Fi Settings",
            "x-apple.systempreferences:com.apple.wifi-settings-extension",
            ["Wi-Fi", "无线局域网", "無線網路", "ワイファイ", "와이파이", "WLAN", "الواي فاي"]
        ),
        (
            "Bluetooth Settings",
            "x-apple.systempreferences:com.apple.BluetoothSettings",
            ["Bluetooth", "蓝牙", "藍牙", "ブルートゥース", "블루투스", "البلوتوث"]
        ),
        (
            "Network Settings",
            "x-apple.systempreferences:com.apple.Network-Settings.extension",
            ["Network", "网络", "網路", "ネットワーク", "네트워크", "Netzwerk", "Réseau", "Red", "الشبكة", "Сеть"]
        ),
        (
            "Sound Settings",
            "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            ["Sound", "声音", "聲音", "サウンド", "사운드", "Ton", "Son", "Sonido", "الصوت", "Звук"]
        ),
        (
            "Displays Settings",
            "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            ["Displays", "显示器", "顯示器", "ディスプレイ", "디스플레이", "Bildschirme", "Moniteurs", "Pantallas", "شاشات العرض", "Дисплеи"]
        ),
        (
            "Keyboard Settings",
            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            ["Keyboard", "键盘", "鍵盤", "キーボード", "키보드", "Tastatur", "Clavier", "Teclado", "لوحة المفاتيح", "Клавиатура"]
        ),
        (
            "Privacy & Security Settings",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            ["Privacy & Security", "隐私与安全性", "隱私權與安全性", "プライバシーとセキュリティ", "개인정보 보호 및 보안", "Datenschutz & Sicherheit", "Confidentialité et sécurité", "Privacidad y seguridad", "الخصوصية والأمن"]
        ),
        (
            "Appearance Settings",
            "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            ["Appearance", "外观", "外觀", "外観", "화면 모드", "Erscheinungsbild", "Apparence", "Aspecto", "المظهر"]
        ),
        (
            "Battery Settings",
            "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            ["Battery", "电池", "電池", "バッテリー", "배터리", "Batterie", "Batería", "البطارية", "Аккумулятор"]
        ),
        (
            "General Settings",
            "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
            ["General", "通用", "一般", "일반", "Allgemein", "Général", "عام", "Основные"]
        ),
    ].compactMap { title, urlString, aliases in
        guard let url = URL(string: urlString) else { return nil }
        return AppItem(
            id: urlString,
            name: title,
            bundleID: "com.apple.systempreferences",
            url: url,
            acronyms: AppCatalog.acronym(of: title),
            isSystemSetting: true,
            localizedNames: aliases
        )
    }
}
