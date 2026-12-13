import Carbon.HIToolbox
import Foundation
import PerglassesCore
@testable import PerglassesLauncher
import Testing

@Suite struct FrecencyAndHotkeyTests {
    @Test func queryScopedFrecencyPromotesLearnedPickImmediatelyAndIsolatesPrefixes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesQueryFrecency-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let appsDir = dir.appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        for name in ["Safari.app", "Slack.app", "Spotify.app"] {
            try FileManager.default.createDirectory(
                at: appsDir.appendingPathComponent(name),
                withIntermediateDirectories: true
            )
        }

        let catalog = AppCatalog(roots: [appsDir], includeSystemSettings: true)
        let store = try FrecencyStore(directory: dir)
        let now = Date().timeIntervalSince1970

        let safariID = appsDir.appendingPathComponent("Safari.app").standardizedFileURL.path
        let slackID = appsDir.appendingPathComponent("Slack.app").standardizedFileURL.path
        let spotifyID = appsDir.appendingPathComponent("Spotify.app").standardizedFileURL.path

        // Give Safari a massive global & "safari"-query head start
        for _ in 0..<15 {
            store.recordUse(of: safariID, at: now)
        }
        for _ in 0..<5 {
            store.recordUse(of: safariID, query: "safari", at: now)
        }
        #expect(catalog.match("s", frecency: store).first?.name == "Safari")
        #expect(catalog.match("sa", frecency: store).first?.name == "Safari")

        // Pick Slack ONCE for "s" -> immediately promoted to #1 for "s", while "sa" still ranks Safari #1!
        store.recordUse(of: slackID, query: "s", at: now)
        #expect(catalog.match("s", frecency: store).first?.name == "Slack")
        #expect(catalog.match("sa", frecency: store).first?.name == "Safari")

        // Pick Slack a second time for "s" -> decisively #1 for "s", still isolated from "sa"
        store.recordUse(of: slackID, query: "s", at: now)
        #expect(catalog.match("s", frecency: store).first?.name == "Slack")
        #expect(catalog.match("sa", frecency: store).first?.name == "Safari")

        // Pick Spotify for "sp" -> #1 for "sp" without disturbing "s" (Slack) or "sa" (Safari)
        store.recordUse(of: spotifyID, query: "sp", at: now)
        #expect(catalog.match("sp", frecency: store).first?.name == "Spotify")
        #expect(catalog.match("s", frecency: store).first?.name == "Slack")
        #expect(catalog.match("sa", frecency: store).first?.name == "Safari")
    }

    @Test func queryScopedFrecencyFoldsMultilingualQueriesDecaysAndPersists() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesQueryFrecencyI18n-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let appsDir = dir.appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // Create WXTool.app (direct ASCII prefix match for "wx") and WeChat.app with zh-Hans "微信" (Pinyin initials "wx")
        try FileManager.default.createDirectory(
            at: appsDir.appendingPathComponent("WXTool.app"),
            withIntermediateDirectories: true
        )
        let weChatURL = appsDir.appendingPathComponent("WeChat.app")
        let zhLproj = weChatURL.appendingPathComponent("Contents/Resources/zh-Hans.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: zhLproj, withIntermediateDirectories: true)
        let stringsData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "微信"],
            format: .xml,
            options: 0
        )
        try stringsData.write(to: zhLproj.appendingPathComponent("InfoPlist.strings"))

        let catalog = AppCatalog(roots: [appsDir], includeSystemSettings: false)
        let store = try FrecencyStore(directory: dir)
        let now: Double = 1_800_000_000
        let weChatID = weChatURL.standardizedFileURL.path

        // Before learning, WXTool wins "wx" by direct primary prefix over Pinyin initials
        #expect(catalog.match("wx", frecency: store).first?.name == "WXTool")

        // Pick WeChat for uppercase/spaced "  WX  " -> G1 folding normalizes to "wx" and promotes WeChat to #1
        store.recordUse(of: weChatID, query: "  WX  ", at: Date().timeIntervalSince1970)
        #expect(catalog.match("wx", frecency: store).first?.id == weChatID)

        // Verify G1 query folding consistency (diacritics + Traditional->Simplified + Katakana->Hiragana)
        #expect(FrecencyStore.normalizeQuery("  Café   Latte ") == "cafe latte")
        #expect(FrecencyStore.normalizeQuery("繁體設置") == "繁体设置")
        #expect(FrecencyStore.normalizeQuery("サファリ") == "さふぁり")

        // Verify 14-day exponential decay on query_affinity
        let fourteenDaysAgo = now - 14.0 * 86_400.0
        store.recordUse(of: "item.old", query: "notes", at: fourteenDaysAgo)
        store.recordUse(of: "item.fresh", query: "notes", at: now)
        let oldAffinity = store.queryAffinityScore(for: "item.old", query: "notes", now: now)
        let freshAffinity = store.queryAffinityScore(for: "item.fresh", query: "notes", now: now)
        #expect(abs(oldAffinity - 0.5) < 0.01)
        #expect(abs(freshAffinity - 1.0) < 0.01)
        #expect(store.score(for: "item.fresh", query: "notes", now: now) > store.score(for: "item.old", query: "notes", now: now))

        // Reopen store from SQLite to confirm persistence across restarts
        let reopened = try FrecencyStore(directory: dir)
        #expect(abs(reopened.queryAffinityScore(for: "item.old", query: "notes", now: now) - 0.5) < 0.01)
        #expect(abs(reopened.queryAffinityScore(for: "item.fresh", query: "notes", now: now) - 1.0) < 0.01)
        #expect(catalog.match("wx", frecency: reopened).first?.id == weChatID)
    }

    @Test func legacyFrecencyDatabaseMigratesNonDestructively() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesLegacyFrecency-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now: Double = 1_800_000_000
        // Seed a legacy frecency.sqlite WITHOUT the query_affinity table
        let legacyDB = try Database(path: dir.appendingPathComponent("frecency.sqlite").path)
        try legacyDB.execute("""
            CREATE TABLE frecency (
                item_id TEXT PRIMARY KEY,
                count INTEGER NOT NULL DEFAULT 1,
                last_used REAL NOT NULL
            );
            INSERT INTO frecency (item_id, count, last_used)
            VALUES ('/Applications/LegacyApp.app', 7, \(now));
            """)

        // Opening FrecencyStore must preserve legacy global rows AND add query_affinity non-destructively
        let store = try FrecencyStore(directory: dir)
        #expect(abs(store.score(for: "/Applications/LegacyApp.app", now: now) - 7.0) < 0.01)

        store.recordUse(of: "/Applications/NewApp.app", query: "la", at: now)
        let reopened = try FrecencyStore(directory: dir)
        #expect(abs(reopened.score(for: "/Applications/LegacyApp.app", now: now) - 7.0) < 0.01)
        #expect(abs(reopened.queryAffinityScore(for: "/Applications/NewApp.app", query: "la", now: now) - 1.0) < 0.01)
    }

    @Test func spotlightHotkeyInspectorDetectsConflictsReleaseAndClaim() {
        let carbonCmdSpace: [[String: Any]] = [[
            kHISymbolicHotKeyEnabled as String: true,
            kHISymbolicHotKeyCode as String: kVK_Space,
            kHISymbolicHotKeyModifiers as String: Int(cmdKey),
        ]]
        let plistSpotlightEnabled: [String: Any] = [
            "64": [
                "enabled": true,
                "value": ["parameters": [32, kVK_Space, 1_048_576], "type": "standard"],
            ],
        ]
        let plistSpotlightDisabled: [String: Any] = [
            "64": [
                "enabled": false,
                "value": ["parameters": [32, kVK_Space, 1_048_576], "type": "standard"],
            ],
        ]
        let plistSpotlightRemappedToOptionSpace: [String: Any] = [
            "64": [
                "enabled": true,
                "value": ["parameters": [32, kVK_Space, 524_288], "type": "standard"],
            ],
        ]
        let plistInputSourceOnCmdSpace: [String: Any] = [
            "64": [
                "enabled": false,
                "value": ["parameters": [32, kVK_Space, 1_048_576], "type": "standard"],
            ],
            "60": [
                "enabled": true,
                "value": ["parameters": [32, kVK_Space, 1_048_576], "type": "standard"],
            ],
        ]

        // 1. Already claimed by Perglasses
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+space",
            symbolicHotKeyEntries: carbonCmdSpace,
            plistSymbolicHotKeys: plistSpotlightEnabled
        ) == .claimedByPerglasses)

        // 2. Spotlight enabled on ⌘Space
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: carbonCmdSpace,
            plistSymbolicHotKeys: plistSpotlightEnabled
        ) == .takenBySpotlight)

        // 3. Spotlight explicitly disabled in com.apple.symbolichotkeys key 64 -> immediately available even if Carbon cache lags!
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: carbonCmdSpace,
            plistSymbolicHotKeys: plistSpotlightDisabled
        ) == .available)

        // 4. Spotlight remapped to ⌥Space -> ⌘Space is available
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: carbonCmdSpace,
            plistSymbolicHotKeys: plistSpotlightRemappedToOptionSpace
        ) == .available)

        // 5. Spotlight disabled, but Input Sources (key 60) uses ⌘Space -> takenByOther
        let otherStatus = SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: [],
            plistSymbolicHotKeys: plistInputSourceOnCmdSpace
        )
        #expect(otherStatus == .takenByOther("Switching input sources uses ⌘Space"))

        // 6. Factory default (key 64 absent from plist, active in Carbon) -> takenBySpotlight
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: carbonCmdSpace,
            plistSymbolicHotKeys: [:]
        ) == .takenBySpotlight)

        // 7. Neither plist nor Carbon claims ⌘Space -> available
        #expect(SpotlightHotkeyInspector.evaluate(
            currentHotkeySpec: "cmd+shift+space",
            symbolicHotKeyEntries: [],
            plistSymbolicHotKeys: [:]
        ) == .available)

        // 8. Deep link URL targets Keyboard Shortcuts directly
        #expect(
            SpotlightHotkeyInspector.keyboardShortcutsDeepLinkURL.absoluteString
                == "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts"
        )
    }

    @Test func doubleCommandTapDetectorFiresOnlyOnStrictBareCommandDoubleTap() {
        // 1. Valid fast bare ⌘ double-tap (<320ms gap, <250ms each hold) fires once, and triple-tap does NOT double-fire
        var detector = DoubleCommandTapDetector(maxTapDuration: 0.25, maxDoubleTapInterval: 0.32)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 10.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 10.07) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 10.20) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 10.26) == true)
        // Third tap right after must start fresh, NOT fire again
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 10.34) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 10.40) == false)

        // 2. Rapid ⌘C followed by ⌘V MUST NEVER fire (explicit keyDown monitor)
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 20.00) == false)
        detector.handleInterveningKeyDown() // 'C'
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 20.06) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 20.14) == false)
        detector.handleInterveningKeyDown() // 'V'
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 20.20) == false)

        // 3. Rapid ⌘C + ⌘V protected via lastSystemKeyDownAt alone (even without Input Monitoring permission!)
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 30.00, lastSystemKeyDownAt: 25.0) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 30.06, lastSystemKeyDownAt: 30.03) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 30.14, lastSystemKeyDownAt: 30.03) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 30.20, lastSystemKeyDownAt: 30.17) == false)

        // 4. Bare ⌘ tap, intervening bare letter keyDown, then bare ⌘ tap within 200ms MUST NOT fire
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 40.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 40.05) == false)
        detector.handleInterveningKeyDown()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 40.15) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 40.20) == false)

        // 5. ⌘-click + ⌘-click MUST NOT fire (both direct mouseDown and system mouse timestamp)
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 50.00) == false)
        detector.handleInterveningMouseDown()
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 50.06) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 50.14) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 50.20, lastSystemMouseDownAt: 50.17) == false)

        // 6. Slow double-tap (>320ms gap) MUST NOT fire, and 2nd tap cleanly becomes new 1st tap
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 60.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 60.06) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 60.45) == false) // 390ms gap
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 60.51) == false)
        // Quick tap after that completes a valid pair
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 60.65) == false) // 140ms gap
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 60.71) == true)

        // 7. Long ⌘-hold (>250ms) followed by a quick tap MUST NOT fire
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 70.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 70.40) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 70.50) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 70.56) == false)

        // 8. Chording Shift/Option/Control with Command MUST NOT fire
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 80.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: true, at: 80.03) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 80.06) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 80.09) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 80.16) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 80.22) == false)

        // 9. Duplicate flagsChanged while Command stays held (e.g. Left+Right ⌘ overlap) does not break valid tap
        detector.reset()
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 90.00) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 90.03) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 90.08) == false)
        #expect(detector.handleFlagsChanged(commandDown: true, otherModifiersDown: false, at: 90.18) == false)
        #expect(detector.handleFlagsChanged(commandDown: false, otherModifiersDown: false, at: 90.24) == true)
    }
}
