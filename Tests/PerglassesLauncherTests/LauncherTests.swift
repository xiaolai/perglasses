import Foundation
import Testing
@testable import PerglassesLauncher
import PerglassesCore

@Suite struct LauncherTests {
    @Test func calculatorEvaluatesArithmeticRadicesAndPercentages() {
        #expect(Calculator.evaluate("2 + 3 * 4")?.formattedValue == "14")
        #expect(Calculator.evaluate("(2 + 3) * 4")?.formattedValue == "20")
        #expect(Calculator.evaluate("2^10")?.formattedValue == "1024")
        #expect(Calculator.evaluate("10 % 3")?.formattedValue == "1")
        #expect(Calculator.evaluate("200 * 15%")?.formattedValue == "30")
        #expect(Calculator.evaluate("200 * 15% + 0x10")?.formattedValue == "46")
        #expect(Calculator.evaluate("15% + 1")?.formattedValue == "1.15")
        #expect(Calculator.evaluate("-2^2")?.formattedValue == "-4")
        #expect(Calculator.evaluate("15% of 200")?.formattedValue == "30")
        #expect(Calculator.evaluate("0xFF + 1")?.formattedValue == "256")
        #expect(Calculator.evaluate("0b1010 * 2")?.formattedValue == "20")
        #expect(Calculator.evaluate("hex(255)")?.formattedValue == "0xFF")
        #expect(Calculator.evaluate("bin(10)")?.formattedValue == "0b1010")
        #expect(Calculator.evaluate("sqrt(144)")?.formattedValue == "12")
        // Plain words and standalone years must NOT hijack file search
        #expect(Calculator.evaluate("2026") == nil)
        #expect(Calculator.evaluate("Safari") == nil)
        #expect(Calculator.evaluate("1 / 0") == nil)
    }

    @Test func frecencyDecaysExponentiallyAndBoostsRecentUses() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesFrecency-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try FrecencyStore(directory: dir)
        let now: Double = 1_800_000_000
        let fourteenDaysAgo = now - 14 * 86_400

        store.recordUse(of: "app.old", at: fourteenDaysAgo)
        store.recordUse(of: "app.new", at: now)
        let oldScore = store.score(for: "app.old", now: now)
        let newScore = store.score(for: "app.new", now: now)

        #expect(newScore > oldScore)
        #expect(abs(oldScore - 0.5) < 0.01)
        #expect(abs(newScore - 1.0) < 0.01)

        store.recordUse(of: "app.new", at: now)
        #expect(abs(store.score(for: "app.new", now: now) - 2.0) < 0.01)
    }

    @Test func appCatalogMatchesFuzzyAndAcronym() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesApps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["Visual Studio Code.app", "Safari.app", "Activity Monitor.app"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }

        let catalog = AppCatalog(roots: [dir], includeSystemSettings: false)
        #expect(catalog.count == 3)
        #expect(catalog.match("vsc").first?.name == "Visual Studio Code")
        #expect(catalog.match("sfr").first?.name == "Safari")
        #expect(catalog.match("am").first?.name == "Activity Monitor")
    }

    @Test func clipboardPrivacyFilterZeroClavigerAndConcealedLeaks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesClip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try ClipboardStore(directory: dir)

        // 1. Claviger + ConcealedType MUST produce 0 leaks
        let leak1 = try store.recordText(
            "super-secret-password",
            pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            frontmostBundleID: "com.lixiaolai.claviger.macOS",
            frontmostAppName: "Claviger"
        )
        #expect(leak1 == nil)

        // 2. ConcealedType from any app MUST be dropped
        let leak2 = try store.recordText(
            "secret-from-browser",
            pasteboardTypes: ["org.nspasteboard.ConcealedType"],
            frontmostBundleID: "com.apple.Safari",
            frontmostAppName: "Safari"
        )
        #expect(leak2 == nil)

        // 3. Keychain Access / Passwords / SecurityAgent MUST be dropped even without ConcealedType
        for (bundle, name) in [
            ("com.apple.keychainaccess", "Keychain Access"),
            ("com.apple.Passwords", "Passwords"),
            ("com.apple.SecurityAgent", "SecurityAgent"),
            ("com.lixiaolai.claviger", "Claviger"),
        ] {
            let blocked = try store.recordText("vault-item", pasteboardTypes: ["public.utf8-plain-text"],
                                               frontmostBundleID: bundle, frontmostAppName: name)
            #expect(blocked == nil)
        }

        // 4. Normal copy succeeds
        let ok = try store.recordText("Hello Perglasses", pasteboardTypes: ["public.utf8-plain-text"],
                                      frontmostBundleID: "com.apple.Notes", frontmostAppName: "Notes")
        #expect(ok != nil)
        #expect(store.search().count == 1)

        // 5. fastAppend merges into latest text item
        let merged = try store.fastAppend("Line 2", separator: "\n", frontmostBundleID: "com.apple.Notes", frontmostAppName: "Notes")
        #expect(merged?.text == "Hello Perglasses\nLine 2")
        #expect(store.search().count == 1)

        // 6. Pause toggle blocks capture
        store.isPaused = true
        let pausedDrop = try store.recordText("Should not record while paused", frontmostAppName: "Notes")
        #expect(pausedDrop == nil)
        #expect(store.search().count == 1)
    }

    @Test func clipboardImageBlobLRUEvictionAndFileURLRefs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesClipLRU-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 100-byte total LRU cap: 3 distinct 40-byte blobs must evict the oldest blob from SQLite and disk.
        let store = try ClipboardStore(directory: dir, maxBlobTotalBytes: 100)
        let b1 = Data(repeating: 0x11, count: 40)
        let b2 = Data(repeating: 0x22, count: 40)
        let b3 = Data(repeating: 0x33, count: 40)

        _ = try store.recordImageBlob(b1, caption: "img1", at: 100)
        _ = try store.recordImageBlob(b2, caption: "img2", at: 200)
        _ = try store.recordImageBlob(b3, caption: "img3", at: 300)

        let items = store.search(now: 500)
        #expect(items.count == 2)
        #expect(items.map(\.text) == ["img3", "img2"])
        #expect(store.stats().blobBytes <= 100)

        // File URL reference stores path only without copying file bytes
        let fileID = try store.recordFileURLs(["/tmp/example.pdf"], frontmostAppName: "Finder", at: 400)
        #expect(fileID != nil)
        #expect(store.search("example.pdf", now: 500).first?.kind == .fileURL)
        // Expired rows (>30d) are excluded by TTL
        #expect(store.search(now: 500 + 31 * 86_400).isEmpty)
    }

    @Test func webSearchValidationAlfredNonSecretImportPathNavAndTransforms() throws {
        // Strict http/https validation
        #expect(WebSearchTemplate(name: "BadJS", keyword: "x", urlTemplate: "javascript:alert(1)") == nil)
        #expect(WebSearchTemplate(name: "BadFile", keyword: "f", urlTemplate: "file:///etc/passwd") == nil)
        let good = WebSearchTemplate(name: "Docs", keyword: "docs", urlTemplate: "https://example.com/?q={query}")
        #expect(good?.resolvedURL(for: "swift 6")?.absoluteString == "https://example.com/?q=swift%206")
        #expect(good?.resolvedURL(for: "a&b+c")?.absoluteString == "https://example.com/?q=a%26b%2Bc")

        // Alfred importer MUST skip SUDO_PASSWORD and other secrets
        let alfredDir = FileManager.default.temporaryDirectory.appendingPathComponent("AlfredTest-\(UUID().uuidString)")
        let catDir = alfredDir.appendingPathComponent("snippets/General")
        try FileManager.default.createDirectory(at: catDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: alfredDir) }

        let safeJSON = #"{"alfredsnippet":{"snippet":"Best regards,","uid":"1","name":"Signoff","keyword":";br"}}"#
        let secretJSON = #"{"alfredsnippet":{"snippet":"hunter2","uid":"2","name":"SUDO_PASSWORD","keyword":";sudo"}}"#
        try Data(safeJSON.utf8).write(to: catDir.appendingPathComponent("safe.json"))
        try Data(secretJSON.utf8).write(to: catDir.appendingPathComponent("secret.json"))

        let result = AlfredImporter.importSnippets(from: alfredDir)
        #expect(result.imported.count == 1)
        #expect(result.imported.first?.name == "Signoff")
        #expect(result.skippedSecrets == 1)

        // Path navigator
        let entries = PathNavigator.list(for: catDir.path + "/")
        #expect(entries.map(\.name).sorted() == ["safe.json", "secret.json"])

        // Text transforms
        #expect(TextTransformer.evaluate("b64 hello")?.output == "aGVsbG8=")
        #expect(TextTransformer.evaluate("b64d aGVsbG8=")?.output == "hello")
        #expect(TextTransformer.evaluate("url hello world")?.output == "hello%20world")
        #expect(TextTransformer.evaluate("urld hello%20world")?.output == "hello world")
        #expect(TextTransformer.evaluate("json {\"b\":1,\"a\":2}")?.output.contains("\"a\"") == true)
    }

    @Test func clipboardSourceBundleIDMigrationAndRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesClipBundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create legacy clipboard.sqlite WITHOUT source_bundle_id column
        let legacyDB = try Database(path: dir.appendingPathComponent("clipboard.sqlite").path)
        try legacyDB.execute("""
            CREATE TABLE items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL,
                content_hash TEXT NOT NULL,
                text_body TEXT,
                file_paths_json TEXT,
                blob_name TEXT,
                byte_size INTEGER NOT NULL DEFAULT 0,
                source_app TEXT,
                created_at REAL NOT NULL
            );
            INSERT INTO items (kind, content_hash, text_body, byte_size, source_app, created_at)
            VALUES ('text', 'legacyhash', 'Legacy entry', 12, 'Notes', \(Date().timeIntervalSince1970));
            """)

        // Opening ClipboardStore runs additive ALTER TABLE migration safely
        let store = try ClipboardStore(directory: dir)
        let before = store.search()
        #expect(before.count == 1)
        #expect(before.first?.sourceBundleID == nil)

        _ = try store.recordText(
            "New entry with bundle ID",
            frontmostBundleID: "com.apple.Terminal",
            frontmostAppName: "Terminal"
        )
        let after = store.search()
        #expect(after.count == 2)
        #expect(after.first?.sourceBundleID == "com.apple.Terminal")
        #expect(after.first?.sourceApp == "Terminal")
    }

    @Test func hotkeySnippetsActionsAndAlfredWorkflowImporter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesActions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Backward-compatible decoding of legacy snippets.json without hotkey/autoPaste
        let legacySnippetsJSON = #"[{"id":"s1","name":"Legacy","keyword":";lg","content":"hello","category":"General"}]"#
        try Data(legacySnippetsJSON.utf8).write(to: dir.appendingPathComponent("snippets.json"))

        let store = LauncherDataStore(syncDirectory: dir)
        #expect(store.snippets.count == 1)
        #expect(store.snippets.first?.hotkey == nil)
        #expect(store.snippets.first?.autoPaste == true)

        // Save hotkey snippet + actions.json and verify reload + keyword match
        let hkSnippet = SnippetItem(id: "s2", name: "Quick", keyword: ";q", content: "world", category: "General", hotkey: "opt+cmd+7", autoPaste: true)
        try store.saveSnippets([hkSnippet])
        let act = LauncherAction(
            id: "a1",
            title: "Open Notes",
            enabled: true,
            hotkey: "opt+cmd+n",
            keyword: "notes",
            input: .none,
            action: .openPathOrApp,
            target: "/System/Applications/Notes.app"
        )
        try store.saveActions([act])

        let reloaded = LauncherDataStore(syncDirectory: dir)
        #expect(reloaded.snippets.first?.hotkey == "opt+cmd+7")
        #expect(reloaded.actions.count == 1)
        #expect(reloaded.matchActions("notes").first?.action.id == "a1")

        // Alfred workflow importer: safe hotkey->clipboard + secret workflow skipped
        let alfredDir = FileManager.default.temporaryDirectory.appendingPathComponent("AlfredWF-\(UUID().uuidString)")
        let safeWF = alfredDir.appendingPathComponent("workflows/user.workflow.safe")
        let secretWF = alfredDir.appendingPathComponent("workflows/user.workflow.secret")
        try FileManager.default.createDirectory(at: safeWF, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretWF, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: alfredDir) }

        let safePlist: [String: Any] = [
            "name": "Paste Greeting",
            "disabled": false,
            "objects": [
                [
                    "uid": "TRIG1",
                    "type": "alfred.workflow.trigger.hotkey",
                    "config": ["hotkey": 26, "hotmod": (1 << 19) | (1 << 20), "argument": 0],
                ],
                [
                    "uid": "OUT1",
                    "type": "alfred.workflow.output.clipboard",
                    "config": ["clipboardtext": "Hello from workflow!", "autopaste": true],
                ],
            ],
            "connections": [
                "TRIG1": [["destinationuid": "OUT1"]],
            ],
        ]
        let secretPlist: [String: Any] = [
            "name": "SUDO_PASSWORD Paste",
            "disabled": false,
            "objects": [
                [
                    "uid": "TRIG2",
                    "type": "alfred.workflow.trigger.hotkey",
                    "config": ["hotkey": 28, "hotmod": (1 << 19) | (1 << 20), "argument": 0],
                ],
                [
                    "uid": "OUT2",
                    "type": "alfred.workflow.output.clipboard",
                    "config": ["clipboardtext": "hunter2", "autopaste": true],
                ],
            ],
            "connections": [
                "TRIG2": [["destinationuid": "OUT2"]],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: safePlist, format: .xml, options: 0)
            .write(to: safeWF.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(fromPropertyList: secretPlist, format: .xml, options: 0)
            .write(to: secretWF.appendingPathComponent("info.plist"))

        let imported = AlfredImporter.importWorkflows(from: alfredDir)
        #expect(imported.actions.count == 1)
        #expect(imported.actions.first?.title == "Paste Greeting")
        #expect(imported.actions.first?.hotkey == "opt+cmd+7")
        #expect(imported.actions.first?.action == .pasteSnippet)
        #expect(imported.skippedSecrets == 1)
    }

    @Test func windowLayoutEngineGeometryGapsCyclingAndMultiDisplay() {
        let primary = WindowScreen(
            id: "main",
            fullFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let secondary = WindowScreen(
            id: "ext",
            fullFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        )
        let screens = [primary, secondary]
        let start = CGRect(x: 100, y: 100, width: 800, height: 600)

        // Halves without gap
        let left = WindowLayoutEngine.targetFrame(for: .leftHalf, currentFrame: start, on: primary, allScreens: screens)
        let right = WindowLayoutEngine.targetFrame(for: .rightHalf, currentFrame: start, on: primary, allScreens: screens)
        #expect(left == CGRect(x: 0, y: 0, width: 720, height: 875))
        #expect(right == CGRect(x: 720, y: 0, width: 720, height: 875))

        // Halves with 10pt gap do not overlap and keep exact 10pt separation
        let leftGap = WindowLayoutEngine.targetFrame(for: .leftHalf, currentFrame: start, on: primary, allScreens: screens, gap: 10)!
        let rightGap = WindowLayoutEngine.targetFrame(for: .rightHalf, currentFrame: start, on: primary, allScreens: screens, gap: 10)!
        #expect(leftGap.minX == 10)
        #expect(rightGap.minX - leftGap.maxX == 10)
        #expect(rightGap.maxX == 1430)

        // Repeat cycling: leftHalf -> firstTwoThirds -> firstThird -> leftHalf
        let twoThirds = WindowLayoutEngine.targetFrame(for: .leftHalf, currentFrame: left!, on: primary, allScreens: screens, cycleOnRepeat: true)!
        #expect(twoThirds.width == 960)
        let oneThird = WindowLayoutEngine.targetFrame(for: .leftHalf, currentFrame: twoThirds, on: primary, allScreens: screens, cycleOnRepeat: true)!
        #expect(oneThird.width == 480)
        let backToHalf = WindowLayoutEngine.targetFrame(for: .leftHalf, currentFrame: oneThird, on: primary, allScreens: screens, cycleOnRepeat: true)!
        #expect(backToHalf.width == 720)

        // Quartz Y-flip round-trip
        let quartz = WindowLayoutEngine.appKitToQuartz(left!, primaryScreenHeight: 900)
        #expect(quartz == CGRect(x: 0, y: 25, width: 720, height: 875))
        #expect(WindowLayoutEngine.quartzToAppKit(quartz, primaryScreenHeight: 900) == left!)

        // Multi-display nextDisplay moves into secondary visibleFrame
        let moved = WindowLayoutEngine.targetFrame(for: .nextDisplay, currentFrame: left!, on: primary, allScreens: screens)!
        #expect(moved.minX >= secondary.visibleFrame.minX)
        #expect(moved.maxX <= secondary.visibleFrame.maxX)

        // Snap zone edge/corner detection
        #expect(WindowLayoutEngine.snapZoneAction(for: CGPoint(x: 4, y: 400), on: primary) == .leftHalf)
        #expect(WindowLayoutEngine.snapZoneAction(for: CGPoint(x: 1436, y: 400), on: primary) == .rightHalf)
        #expect(WindowLayoutEngine.snapZoneAction(for: CGPoint(x: 720, y: 870), on: primary) == .maximize)
        #expect(WindowLayoutEngine.snapZoneAction(for: CGPoint(x: 5, y: 870), on: primary) == .topLeft)
        #expect(WindowLayoutEngine.snapZoneAction(for: CGPoint(x: 720, y: 400), on: primary) == nil)
    }

    @Test func rectangleDefaultsImporterMapsAlternateCustomAndClearedShortcuts() {
        let dict: [String: Any] = [
            "alternateDefaultShortcuts": true,
            "firstThird": ["keyCode": 2, "modifierFlags": (1 << 18) | (1 << 19)],   // ctrl+opt+d
            "centerThird": ["keyCode": 3, "modifierFlags": (1 << 18) | (1 << 19)],  // ctrl+opt+f
            "lastThird": ["keyCode": 5, "modifierFlags": (1 << 18) | (1 << 19)],    // ctrl+opt+g
            "bottomHalf": [:] as [String: Any],                                     // explicitly cleared
        ]
        let parsed = RectangleDefaultsImporter.parse(dictionary: dict)
        #expect(parsed[WindowAction.leftHalf.rawValue] == "opt+cmd+left")
        #expect(parsed[WindowAction.maximize.rawValue] == "opt+cmd+f")
        #expect(parsed[WindowAction.firstThird.rawValue] == "ctrl+opt+d")
        #expect(parsed[WindowAction.centerThird.rawValue] == "ctrl+opt+f")
        #expect(parsed[WindowAction.lastThird.rawValue] == "ctrl+opt+g")
        #expect(parsed[WindowAction.bottomHalf.rawValue] == nil)
    }

    @Test func alfredDuplicatedWorkflowsProduceDistinctActionIDsAndAutoHealLegacyDuplicates() throws {
        // Reproduce Alfred's duplicate-workflow behavior: two different workflow directories
        // sharing the EXACT SAME internal trigger/output UIDs (8DA02EA6-... -> DD4414B3-...).
        let alfredDir = FileManager.default.temporaryDirectory.appendingPathComponent("AlfredDupWF-\(UUID().uuidString)")
        let wfA = alfredDir.appendingPathComponent("workflows/user.workflow.AAA111")
        let wfB = alfredDir.appendingPathComponent("workflows/user.workflow.BBB222")
        try FileManager.default.createDirectory(at: wfA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wfB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: alfredDir) }

        func makePlist(name: String, keyCode: Int, email: String) -> [String: Any] {
            [
                "name": name,
                "disabled": false,
                "objects": [
                    [
                        "uid": "8DA02EA6-B2AB-4561-B6A6-08BBD630DD0D",
                        "type": "alfred.workflow.trigger.hotkey",
                        "config": ["hotkey": keyCode, "hotmod": 1_572_864, "argument": 0], // opt+cmd
                    ],
                    [
                        "uid": "DD4414B3-7BA4-42DA-986A-72767CECF554",
                        "type": "alfred.workflow.output.clipboard",
                        "config": ["clipboardtext": email, "autopaste": true, "transient": true],
                    ],
                ],
                "connections": [
                    "8DA02EA6-B2AB-4561-B6A6-08BBD630DD0D": [["destinationuid": "DD4414B3-7BA4-42DA-986A-72767CECF554"]],
                ],
            ]
        }

        try PropertyListSerialization.data(
            fromPropertyList: makePlist(name: "Primary Email", keyCode: 26, email: "alice@example.com"),
            format: .xml, options: 0
        ).write(to: wfA.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: makePlist(name: "Secondary Email", keyCode: 22, email: "bob@example.com"),
            format: .xml, options: 0
        ).write(to: wfB.appendingPathComponent("info.plist"))

        let imported = AlfredImporter.importWorkflows(from: alfredDir)
        #expect(imported.actions.count == 2)
        let ids = Set(imported.actions.map(\.id))
        #expect(ids.count == 2)
        let hotkeys = Set(imported.actions.compactMap(\.hotkey))
        #expect(hotkeys == ["opt+cmd+7", "opt+cmd+6"])
        #expect(imported.actions.allSatisfy { $0.autoPaste == true })

        // Verify LauncherDataStore.reload() auto-heals pre-existing actions.json containing duplicate IDs
        let syncDir = FileManager.default.temporaryDirectory.appendingPathComponent("SyncHeal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: syncDir) }

        let dupJSON = """
        [
          {"id":"dup-id","title":"Email 1","enabled":true,"hotkey":"opt+cmd+7","input":"none","action":"pasteSnippet","target":"alice@example.com","autoPaste":true},
          {"id":"dup-id","title":"Email 2","enabled":true,"hotkey":"opt+cmd+6","input":"none","action":"pasteSnippet","target":"bob@example.com","autoPaste":true}
        ]
        """
        try Data(dupJSON.utf8).write(to: syncDir.appendingPathComponent("actions.json"))

        let store = LauncherDataStore(syncDirectory: syncDir)
        #expect(store.actions.count == 2)
        #expect(Set(store.actions.map(\.id)).count == 2)
        #expect(Set(store.actions.compactMap(\.hotkey)) == ["opt+cmd+7", "opt+cmd+6"])
    }

    @Test func quickSearchPanelIsNonActivatingAndCmdQNeverQuitsApp() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let panelSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/Search/SearchPanel.swift"),
            encoding: .utf8
        )
        #expect(panelSrc.contains(".nonactivatingPanel"))
        #expect(!panelSrc.contains("bringAppToFront()"))

        let appSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/App/App.swift"),
            encoding: .utf8
        )
        #expect(appSrc.contains("applicationShouldTerminate"))
        #expect(appSrc.contains("closeFrontmostWindowForCmdQ"))

        let statusMenuSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/MenuBar/StatusMenu.swift"),
            encoding: .utf8
        )
        #expect(!statusMenuSrc.contains(#"ActionMenuItem("Quit Perglasses", key: "q")"#))
    }

    @Test func quickSearchPanelFirstShowFocusInvariants() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let panelSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/Search/SearchPanel.swift"),
            encoding: .utf8
        )
        #expect(panelSrc.contains("override var canBecomeKey: Bool { true }"))
        #expect(panelSrc.contains("becomesKeyOnlyIfNeeded = false"))
        #expect(panelSrc.contains("backing: .buffered, defer: false"))
        #expect(panelSrc.contains("func focusSearchField("))
        #expect(panelSrc.contains("hosting.layoutSubtreeIfNeeded()"))
        #expect(panelSrc.contains("live.focusSearchField(self.field)"))
    }

    @Test func appLaunchesQuietlyInMenuBarTrayOnly() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/App/App.swift"),
            encoding: .utf8
        )
        #expect(appSrc.contains("app.setActivationPolicy(.accessory)"))
        #expect(appSrc.contains("app.start(showWindow: false)"))
        #expect(!appSrc.contains("app?.showSearchWindow()"))

        let controllerSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/App/AppController.swift"),
            encoding: .utf8
        )
        #expect(controllerSrc.contains("if showWindow, !settings.onboarded, settings.roots.isEmpty"))
    }

    @Test func forgeSecurityRegressionsAlfredSymlinksPasswordsDedupAndWindowConfigClamp() throws {
        // 1. deduplicateActionIDs avoids generating colliding IDs for ["a", "a", "a-2"]
        let dupes = [
            LauncherAction(id: "a", title: "1", action: .pasteSnippet, target: "x"),
            LauncherAction(id: "a", title: "2", action: .pasteSnippet, target: "y"),
            LauncherAction(id: "a-2", title: "3", action: .pasteSnippet, target: "z"),
        ]
        let (healed, changed) = LauncherDataStore.deduplicateActionIDs(dupes)
        #expect(changed == true)
        #expect(Set(healed.map(\.id)).count == 3)

        // 2. AlfredImporter filters Passwords collection name, skips symlinks outside tree, and skips unsafe {query} scripts
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AlfredSec-\(UUID().uuidString)")
        let passCat = root.appendingPathComponent("snippets/Passwords")
        let wfInline = root.appendingPathComponent("workflows/user.workflow.inline")
        let wfArgv = root.appendingPathComponent("workflows/user.workflow.argv")
        let outsideFile = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).json")
        try FileManager.default.createDirectory(at: passCat, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wfInline, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wfArgv, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outsideFile)
        }

        // Neutral snippet inside Passwords collection MUST be skipped
        let neutralInPass = #"{"alfredsnippet":{"snippet":"abc123","uid":"p1","name":"Server","keyword":";srv"}}"#
        try Data(neutralInPass.utf8).write(to: passCat.appendingPathComponent("srv.json"))
        // Symlinked JSON pointing outside root MUST be ignored
        let safeOutside = #"{"alfredsnippet":{"snippet":"hello","uid":"o1","name":"Outside","keyword":";out"}}"#
        try Data(safeOutside.utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("snippets/leak.json").path,
            withDestinationPath: outsideFile.path
        )
        let snipRes = AlfredImporter.importSnippets(from: root)
        #expect(snipRes.imported.isEmpty)
        #expect(snipRes.skippedSecrets == 1)

        // Unsafe inline {query} script (scriptargtype=0) skipped; argv script (scriptargtype=1) imported
        func scriptPlist(name: String, argType: Int, script: String) -> [String: Any] {
            [
                "name": name,
                "disabled": false,
                "objects": [
                    ["uid": "T1", "type": "alfred.workflow.input.keyword", "config": ["keyword": "run", "argumenttype": 0]],
                    ["uid": "S1", "type": "alfred.workflow.action.script", "config": ["script": script, "scriptargtype": argType]],
                ],
                "connections": ["T1": [["destinationuid": "S1"]]],
            ]
        }
        try PropertyListSerialization.data(
            fromPropertyList: scriptPlist(name: "Unsafe Inline", argType: 0, script: "echo {query}"),
            format: .xml, options: 0
        ).write(to: wfInline.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: scriptPlist(name: "Safe Argv", argType: 1, script: "echo \"$1\""),
            format: .xml, options: 0
        ).write(to: wfArgv.appendingPathComponent("info.plist"))
        let wfRes = AlfredImporter.importWorkflows(from: root)
        #expect(wfRes.actions.count == 1)
        #expect(wfRes.actions.first?.title == "Safe Argv")
        #expect(wfRes.skippedUnsupported == 1)

        // 3. WindowShortcutsConfig clamps extreme windowGap on decode (prevents Int trap in Settings)
        let extremeJSON = #"{"shortcuts":{},"windowGap":1e30,"cycleOnRepeat":true,"ignoredBundleIDs":[]}"#
        let decoded = try JSONDecoder().decode(WindowShortcutsConfig.self, from: Data(extremeJSON.utf8))
        #expect(decoded.windowGap == 48)

        // 4. RectangleDefaultsImporter clears unsupported override instead of leaving seeded default active
        let rectDict: [String: Any] = [
            "leftHalf": ["keyCode": 9999, "modifierFlags": 1 << 20],
        ]
        let parsedRect = RectangleDefaultsImporter.parse(dictionary: rectDict)
        #expect(parsedRect[WindowAction.leftHalf.rawValue] == nil)
    }

    @Test func googleAIModeFallbacksDirectURLAndNonDestructiveBackfill() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WebSearchAI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Fresh store has Google + Google AI Mode (`ai` / `gai` / `udm=50`) both marked as fallbacks
        let store = LauncherDataStore(syncDirectory: dir)
        let aiMatch = try #require(store.matchWebSearch("ai swift concurrency actors"))
        #expect(aiMatch.template.id == "google-ai")
        #expect(aiMatch.url.absoluteString == "https://www.google.com/search?q=swift%20concurrency%20actors&udm=50")

        let aliasMatch = try #require(store.matchWebSearch("gai how does udm 50 work"))
        #expect(aliasMatch.template.id == "google-ai")
        #expect(aliasMatch.url.absoluteString.contains("udm=50"))

        let fallbacks = store.fallbackWebSearches(for: "quantum computing")
        #expect(fallbacks.count == 2)
        #expect(fallbacks[0].template.id == "google")
        #expect(fallbacks[1].template.id == "google-ai")

        let quickGoogle = try #require(store.quickWebSearchURL(for: "a&b=c", aiMode: false))
        #expect(quickGoogle.url.absoluteString == "https://www.google.com/search?q=a%26b%3Dc")
        let quickAI = try #require(store.quickWebSearchURL(for: "a&b=c", aiMode: true))
        #expect(quickAI.url.absoluteString == "https://www.google.com/search?q=a%26b%3Dc&udm=50")

        // 2. Direct URL / bare domain detection (strict http/https only)
        #expect(WebSearchTemplate.directURL(from: "claviger.pro")?.absoluteString == "https://claviger.pro")
        #expect(WebSearchTemplate.directURL(from: "docs.swift.org/swift-book")?.absoluteString == "https://docs.swift.org/swift-book")
        #expect(WebSearchTemplate.directURL(from: "https://perglasses.com/")?.absoluteString == "https://perglasses.com/")
        #expect(WebSearchTemplate.directURL(from: "javascript:alert(1)") == nil)
        #expect(WebSearchTemplate.directURL(from: "file:///etc/passwd") == nil)
        #expect(WebSearchTemplate.directURL(from: "/tmp/local.txt") == nil)
        #expect(WebSearchTemplate.directURL(from: "hello world") == nil)

        // 3. Non-destructive backfill for legacy websearches.json without `google-ai`
        let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent("WebSearchLegacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        let legacyJSON = """
        [
          {"id":"google","name":"Google","keyword":"g","urlTemplate":"https://www.google.com/search?q={query}"},
          {"id":"custom","name":"My Docs","keyword":"myd","urlTemplate":"https://docs.example.com/?q={query}"}
        ]
        """
        try Data(legacyJSON.utf8).write(to: legacyDir.appendingPathComponent("websearches.json"))

        let migrated = LauncherDataStore(syncDirectory: legacyDir)
        #expect(migrated.webSearches.count == 3)
        #expect(migrated.webSearches.map(\.id) == ["google", "google-ai", "custom"])
        #expect(migrated.webSearches[0].isFallback == true)
        #expect(migrated.webSearches[1].isFallback == true)
        #expect(migrated.webSearches[2].id == "custom")
        #expect(migrated.webSearches[2].isFallback == false)
    }
}
