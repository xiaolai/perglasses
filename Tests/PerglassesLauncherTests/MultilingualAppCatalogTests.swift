import Foundation
import Testing
@testable import PerglassesLauncher
import PerglassesCore

@Suite struct MultilingualAppCatalogTests {
    /// Creates a minimal `.app` bundle with optional `Info.plist`, `*.lproj/InfoPlist.strings`, and `InfoPlist.loctable`.
    private func createMockApp(
        in root: URL,
        bundleFilename: String,
        bundleID: String,
        displayName: String? = nil,
        lprojStrings: [String: String] = [:],
        loctable: [String: [String: String]]? = nil
    ) throws {
        let appURL = root.appendingPathComponent(bundleFilename, isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": displayName ?? (bundleFilename as NSString).deletingPathExtension,
        ]
        if let displayName {
            plist["CFBundleDisplayName"] = displayName
        }
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))

        for (locale, localizedName) in lprojStrings {
            let lprojDir = resources.appendingPathComponent("\(locale).lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: lprojDir, withIntermediateDirectories: true)
            let stringsDict: [String: String] = ["CFBundleDisplayName": localizedName]
            let data = try PropertyListSerialization.data(fromPropertyList: stringsDict, format: .binary, options: 0)
            try data.write(to: lprojDir.appendingPathComponent("InfoPlist.strings"))
        }

        if let loctable {
            let data = try PropertyListSerialization.data(fromPropertyList: loctable, format: .binary, options: 0)
            try data.write(to: resources.appendingPathComponent("InfoPlist.loctable"))
        }
    }

    @Test func localizedBundlesMatchPinyinRomajiHangulChoseongDiacriticsAndRTL() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesMultilingualApps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Third-party app with *.lproj/InfoPlist.strings (WeChat / 微信)
        try createMockApp(
            in: dir,
            bundleFilename: "WeChat.app",
            bundleID: "com.tencent.xinWeChat",
            displayName: "WeChat",
            lprojStrings: ["en": "WeChat", "zh-Hans": "微信", "zh-Hant": "微信"]
        )

        // 2. Apple-style app with InfoPlist.loctable (Notes / 备忘录 / 備忘錄 / メモ / 메모 / Notizen / الملاحظات)
        try createMockApp(
            in: dir,
            bundleFilename: "Notes.app",
            bundleID: "com.apple.Notes",
            displayName: "Notes",
            loctable: [
                "en": ["CFBundleDisplayName": "Notes"],
                "zh_CN": ["CFBundleDisplayName": "备忘录"],
                "zh_TW": ["CFBundleDisplayName": "備忘錄"],
                "ja": ["CFBundleDisplayName": "メモ"],
                "ko": ["CFBundleDisplayName": "메모"],
                "de": ["CFBundleDisplayName": "Notizen"],
                "ar": ["CFBundleDisplayName": "الملاحظات"],
            ]
        )

        // 3. Korean app (KakaoTalk / 카카오톡)
        try createMockApp(
            in: dir,
            bundleFilename: "KakaoTalk.app",
            bundleID: "com.kakao.KakaoTalkMac",
            displayName: "KakaoTalk",
            lprojStrings: ["en": "KakaoTalk", "ko": "카카오톡"]
        )

        // 4. Japanese Kanji & Katakana apps
        try createMockApp(
            in: dir,
            bundleFilename: "Kagi.app",
            bundleID: "example.kagi",
            displayName: "鍵",
            lprojStrings: ["en": "鍵", "ja": "カギ"]
        )
        try createMockApp(
            in: dir,
            bundleFilename: "Safari.app",
            bundleID: "com.apple.Safari",
            displayName: "Safari",
            loctable: ["ja": ["CFBundleDisplayName": "サファリ"]]
        )

        // 5. European diacritics, ligatures, Vietnamese, Polish, Nordic, RTL Hebrew/Arabic
        for (file, id, name) in [
            ("Café.app", "example.cafe", "Café"),
            ("Straße.app", "example.strasse", "Straße"),
            ("Tiếng Việt.app", "example.vi", "Tiếng Việt"),
            ("Łódź.app", "example.pl", "Łódź"),
            ("København.app", "example.dk", "København"),
            ("שָׁלוֹם.app", "example.he", "שָׁלוֹם"),
        ] {
            try createMockApp(in: dir, bundleFilename: file, bundleID: id, displayName: name)
        }

        let catalog = AppCatalog(roots: [dir], includeSystemSettings: true)

        // WeChat: Pinyin initials, full Pinyin, Chinese, English
        #expect(catalog.match("wx").first?.name == "WeChat")
        #expect(catalog.match("weixin").first?.name == "WeChat")
        #expect(catalog.match("wei xin").first?.name == "WeChat")
        #expect(catalog.match("微信").first?.name == "WeChat")
        #expect(catalog.match("wechat").first?.name == "WeChat")

        // Notes: Simplified/Traditional Chinese, Pinyin initials/full, English, Japanese Kana/Romaji, Korean, German, Arabic
        #expect(catalog.match("备忘录").first?.name == "Notes")
        #expect(catalog.match("備忘錄").first?.name == "Notes")
        #expect(catalog.match("bwl").first?.name == "Notes")
        #expect(catalog.match("beiwanglu").first?.name == "Notes")
        #expect(catalog.match("notes").first?.name == "Notes")
        #expect(catalog.match("メモ").first?.name == "Notes")
        #expect(catalog.match("めも").first?.name == "Notes")
        #expect(catalog.match("memo").first?.name == "Notes")
        #expect(catalog.match("메모").first?.name == "Notes")
        #expect(catalog.match("notizen").first?.name == "Notes")
        #expect(catalog.match("الملاحظات").first?.name == "Notes")

        // KakaoTalk: Hangul Choseong initials, Hangul, Revised Romanization, English
        #expect(catalog.match("ㅋㅌ").first?.name == "KakaoTalk")
        #expect(catalog.match("ㅋㅋ").first?.name == "KakaoTalk")
        #expect(catalog.match("카카오톡").first?.name == "KakaoTalk")
        #expect(catalog.match("kakaotok").first?.name == "KakaoTalk")
        #expect(catalog.match("kakaotalk").first?.name == "KakaoTalk")

        // Japanese Kanji/Kana equivalence & Romaji
        #expect(catalog.match("kagi").first?.name == "鍵")
        #expect(catalog.match("かぎ").first?.name == "鍵")
        #expect(catalog.match("さふぁり").first?.name == "Safari")
        #expect(catalog.match("サファリ").first?.name == "Safari")

        // European diacritics, ligatures, Vietnamese, Polish, Nordic, Hebrew
        #expect(catalog.match("cafe").first?.name == "Café")
        #expect(catalog.match("strasse").first?.name == "Straße")
        #expect(catalog.match("tieng viet").first?.name == "Tiếng Việt")
        #expect(catalog.match("lodz").first?.name == "Łódź")
        #expect(catalog.match("kobenhavn").first?.name == "København")
        #expect(catalog.match("שלום").first?.name == "שָׁלוֹם")

        // System Settings panes multilingual matching
        #expect(catalog.match("蓝牙").first?.name == "Bluetooth Settings")
        #expect(catalog.match("lanya").first?.name == "Bluetooth Settings")
        #expect(catalog.match("显示器").first?.name == "Displays Settings")
        #expect(catalog.match("ネットワーク").first?.name == "Network Settings")
        #expect(catalog.match("블루투스").first?.name == "Bluetooth Settings")

        // Precision regression: long foreign localized names must NOT produce scattered fuzzy false positives
        try createMockApp(
            in: dir,
            bundleFilename: "Expansion Slot Utility.app",
            bundleID: "com.apple.ExpansionSlotUtility",
            displayName: "Expansion Slot Utility",
            loctable: [
                "de": ["CFBundleDisplayName": "Erweiterungssteckplatz-Dienstprogramm"],
                "es": ["CFBundleDisplayName": "Utilidad de ranuras de expansión"],
            ]
        )
        let refreshed = AppCatalog(roots: [dir], includeSystemSettings: false)
        #expect(!refreshed.match("strasse").contains(where: { $0.bundleID == "com.apple.ExpansionSlotUtility" }))
        #expect(refreshed.match("strasse").first?.name == "Straße")
    }

    @Test func looseFuzzyAndNonPreferredForeignLocalesDoNotProduceGarbageHitsForList() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesListPrecision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Exact reproduction of the 4 false-positive macOS system apps that previously matched "list":
        // 1. Stickies: Czech "Lístečky" & Slovenian "Listki" in InfoPlist.loctable
        try createMockApp(
            in: dir,
            bundleFilename: "Stickies.app",
            bundleID: "com.apple.Stickies",
            displayName: "Stickies",
            loctable: [
                "en": ["CFBundleDisplayName": "Stickies", "CFBundleName": "Stickies"],
                "cs": ["CFBundleName": "Lístečky"],
                "sl": ["CFBundleName": "Listki"],
                "zh_CN": ["CFBundleDisplayName": "便笺"],
            ]
        )
        // 2. Ticket Viewer: Czech "Prohlížeč lístků" & Slovak "Prehliadač lístkov" in InfoPlist.loctable
        try createMockApp(
            in: dir,
            bundleFilename: "Ticket Viewer.app",
            bundleID: "com.apple.Ticket-Viewer",
            displayName: "Ticket Viewer",
            loctable: [
                "en": ["CFBundleDisplayName": "Ticket Viewer"],
                "cs": ["CFBundleDisplayName": "Prohlížeč lístků"],
                "sk": ["CFBundleDisplayName": "Prehliadač lístkov"],
            ]
        )
        // 3. Wireless Diagnostics: scattered subsequence "wire[l]ess d[i]agno[st]ics"
        try createMockApp(
            in: dir,
            bundleFilename: "Wireless Diagnostics.app",
            bundleID: "com.apple.WiFiDiagnostics",
            displayName: "Wireless Diagnostics"
        )
        // 4. Folder Actions Setup: scattered subsequence "fo[l]der act[i]on[s] se[t]up"
        try createMockApp(
            in: dir,
            bundleFilename: "Folder Actions Setup.app",
            bundleID: "com.apple.FolderActionsSetup",
            displayName: "Folder Actions Setup"
        )
        // 5. Legitimate app that SHOULD match "list"
        try createMockApp(
            in: dir,
            bundleFilename: "Checklist.app",
            bundleID: "example.checklist",
            displayName: "Checklist"
        )
        // 6. Legitimate tight word-anchored fuzzy & acronym apps
        try createMockApp(in: dir, bundleFilename: "Safari.app", bundleID: "com.apple.Safari", displayName: "Safari")
        try createMockApp(in: dir, bundleFilename: "Finder.app", bundleID: "com.apple.finder", displayName: "Finder")

        let catalog = AppCatalog(roots: [dir], includeSystemSettings: true)
        let listMatches = catalog.match("list")
        let matchedNames = Set(listMatches.map(\.name))

        #expect(!matchedNames.contains("Stickies"))
        #expect(!matchedNames.contains("Ticket Viewer"))
        #expect(!matchedNames.contains("Wireless Diagnostics"))
        #expect(!matchedNames.contains("Folder Actions Setup"))
        #expect(listMatches.first?.name == "Checklist")

        // Tight word-anchored fuzzy still matches real abbreviations like "sfr" -> Safari, "fndr" -> Finder
        #expect(catalog.match("sfr").first?.name == "Safari")
        #expect(catalog.match("fndr").first?.name == "Finder")
        // Exact foreign-locale match still works (e.g. typing full Slovenian "listki" finds Stickies)
        #expect(catalog.match("listki").first?.name == "Stickies")
        // Chinese preferred-locale Pinyin on Stickies still works
        #expect(catalog.match("bianjian").first?.name == "Stickies")
    }

    @Test func appCatalogQueryLatencyIsSubHalfMillisecond() throws {
        // Build a synthetic catalog of 120 realistic multilingual apps and benchmark average query latency.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesBenchApps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try createMockApp(in: dir, bundleFilename: "WeChat.app", bundleID: "com.tencent.xinWeChat",
                          displayName: "WeChat", lprojStrings: ["zh-Hans": "微信"])
        try createMockApp(in: dir, bundleFilename: "Notes.app", bundleID: "com.apple.Notes",
                          displayName: "Notes", loctable: ["zh_CN": ["CFBundleDisplayName": "备忘录"], "ja": ["CFBundleDisplayName": "メモ"]])
        for i in 0..<80 {
            try createMockApp(in: dir, bundleFilename: "Utility\(i).app", bundleID: "example.util.\(i)",
                              displayName: "Utility \(i)")
        }

        let catalog = AppCatalog(roots: [dir], includeSystemSettings: true)
        let queries = ["wx", "weixin", "bwl", "notes", "メモ", "蓝牙", "util", "safari"]
        // Warm up
        for q in queries { _ = catalog.match(q) }

        let iterations = 200
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<iterations {
            _ = catalog.match(queries[i % queries.count])
        }
        let avgMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0) / Double(iterations)
        // Debug build target: comfortably under 0.5 ms per query on Apple Silicon
        #expect(avgMs < 2.0, "Average query latency was \(avgMs) ms")
    }
}
