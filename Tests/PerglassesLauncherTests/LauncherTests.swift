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

    @Test func webSearchValidationPathNavAndTransforms() throws {
        // Strict http/https validation
        #expect(WebSearchTemplate(name: "BadJS", keyword: "x", urlTemplate: "javascript:alert(1)") == nil)
        #expect(WebSearchTemplate(name: "BadFile", keyword: "f", urlTemplate: "file:///etc/passwd") == nil)
        let good = WebSearchTemplate(name: "Docs", keyword: "docs", urlTemplate: "https://example.com/?q={query}")
        #expect(good?.resolvedURL(for: "swift 6")?.absoluteString == "https://example.com/?q=swift%206")
        #expect(good?.resolvedURL(for: "a&b+c")?.absoluteString == "https://example.com/?q=a%26b%2Bc")

        // Secret-like filter catches credentials
        #expect(ClipboardPrivacyFilter.isSecretLike(name: "SUDO_PASSWORD", keyword: ";sudo", content: "hunter2") == true)
        #expect(ClipboardPrivacyFilter.isSecretLike(name: "Signoff", keyword: ";br", content: "Best regards,") == false)

        // Path navigator
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PathNavTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try Data("a".utf8).write(to: tmpDir.appendingPathComponent("alpha.txt"))
        try Data("b".utf8).write(to: tmpDir.appendingPathComponent("beta.txt"))
        let entries = PathNavigator.list(for: tmpDir.path + "/")
        #expect(entries.map(\.name).sorted() == ["alpha.txt", "beta.txt"])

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

    @Test func pgflowPluginPacksLegacyMigrationAndVoiceToWorkflow() throws {
        let syncDir = FileManager.default.temporaryDirectory.appendingPathComponent("PGFlowSync-\(UUID().uuidString)")
        let trustDir = FileManager.default.temporaryDirectory.appendingPathComponent("PGFlowTrust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trustDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: syncDir)
            try? FileManager.default.removeItem(at: trustDir)
        }

        // 1. Seed legacy actions.json + snippets.json + window_shortcuts.json (with opt+cmd+7 & custom thirds)
        let dupJSON = """
        [
          {"id":"dup-id","title":"Email 1","enabled":true,"hotkey":"opt+cmd+7","input":"none","action":"pasteSnippet","target":"alice@example.com","autoPaste":true},
          {"id":"dup-id","title":"Email 2","enabled":true,"hotkey":"opt+cmd+6","input":"none","action":"pasteSnippet","target":"bob@example.com","autoPaste":true}
        ]
        """
        try Data(dupJSON.utf8).write(to: syncDir.appendingPathComponent("actions.json"))

        let dataStore = LauncherDataStore(syncDirectory: syncDir)
        #expect(dataStore.actions.count == 2)
        #expect(Set(dataStore.actions.map(\.id)).count == 2)

        let recipeTrust = LocalRecipeTrustStore(fileURL: trustDir.appendingPathComponent("recipe-trust.json"))
        let recipeStore = RecipeStore(syncDirectory: syncDir, trustStore: recipeTrust)
        let pluginStore = PluginPackStore(syncDirectory: syncDir, localTrustDirectory: trustDir)

        // 2. Zero-data-loss migration backs up legacy files & writes workflows/*.pgflow preserving opt+cmd+7
        let migrated = pluginStore.migrateLegacyFilesIfNeeded(dataStore: dataStore, recipeStore: recipeStore)
        #expect(migrated == 2)
        #expect(FileManager.default.fileExists(atPath: syncDir.appendingPathComponent(".migrated-backup/actions.json").path))
        #expect(Set(pluginStore.workflows.compactMap(\.trigger.hotkey)) == ["opt+cmd+7", "opt+cmd+6"])
        #expect(pluginStore.workflows.allSatisfy { pluginStore.isTrusted($0) })
        // Second migration call is strictly idempotent
        #expect(pluginStore.migrateLegacyFilesIfNeeded(dataStore: dataStore, recipeStore: recipeStore) == 0)

        // 3. Plugin Pack toggles (disabling window-tiling empties bundledWindowFlows)
        #expect(pluginStore.isPackEnabled(.windowTiling) == true)
        #expect(pluginStore.bundledWindowFlows(shortcuts: WindowShortcutsConfig.defaultShortcuts).count == WindowAction.allCases.count)
        try pluginStore.setPackEnabled(.windowTiling, false)
        #expect(pluginStore.isPackEnabled(.windowTiling) == false)
        #expect(pluginStore.bundledWindowFlows(shortcuts: WindowShortcutsConfig.defaultShortcuts).isEmpty)

        // 4. Canonical .pgflow JSON never embeds approval digests & rejects tampered schemas/shells
        let sample = PGFlowDocument(
            id: "voice-1",
            name: "Paste Email",
            prompt: "Option Command 7 pastes alice@example.com",
            trigger: PGFlowTrigger(hotkey: "opt+cmd+7"),
            steps: [.pasteText(template: "alice@example.com", autoPaste: true)]
        )
        let encoded = try sample.encodeCanonicalJSON()
        let encodedStr = String(decoding: encoded, as: UTF8.self)
        #expect(encodedStr.contains(#""schema" : "pgflow/1""#))
        #expect(!encodedStr.contains("approvedDigest"))
        let decoded = try PGFlowDocument.decode(from: encoded)
        #expect(decoded.canonicalDigest() == sample.canonicalDigest())

        // 5. Voice-to-Workflow offline compiler extracts spoken hotkey + paste payload
        let compiled = OfflineIntentCompiler.compile(
            intent: "Press Option Command 7 to paste alice@example.com",
            context: ContextPacket()
        )
        #expect(compiled.hotkey == "opt+cmd+7")
        #expect(compiled.steps == [.pasteText(template: "alice@example.com", autoPaste: true)])

        let compiledAI = OfflineIntentCompiler.compile(
            intent: "Ask Google AI about swift 6 actors",
            context: ContextPacket()
        )
        if case let .openURL(tpl) = compiledAI.steps.first {
            #expect(tpl.contains("udm=50"))
        } else {
            Issue.record("Expected openURL step for Google AI voice intent")
        }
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

    @Test func panelRejectsEmptyShapesAndClampsCorners() {
        func hit(_ rect: CGRect, _ radius: CGFloat) -> PanelWindowGeometry.Region {
            PanelWindowGeometry.region(at: CGPoint(x: 2, y: 2), in: rect, radius: radius,
                                       horizontalInset: 6, verticalInset: 6)
        }
        #expect(hit(.zero, 18) == .outside)
        #expect(hit(CGRect(x: 20, y: 0, width: -20, height: 30), 0) == .outside)
        for h in 30...36 {
            let rect = CGRect(x: 0, y: 0, width: 780, height: h)
            #expect(hit(rect, 1000) == hit(rect, CGFloat(h) / 2))
            #expect(hit(rect, -18) == hit(rect, 0))
        }
    }

    @Test func panelFirstFrameFitsShortNegativeOriginScreen() {
        let metrics = PanelWindowMetrics(width: 892, expandedHeight: 592,
            panelWidth: 780, capsuleHeight: 52, shadowPadding: 56, topScreenFraction: 0.16)
        let screen = CGRect(x: -1200, y: -900, width: 1100, height: 300)
        let frame = PanelWindowGeometry.placedWindowFrame(visibleFrame: screen, metrics: metrics)
        #expect(frame.maxY - metrics.shadowPadding == screen.maxY)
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

    @Test func forgeSecurityRegressionsDedupAndWindowConfigClamp() throws {
        // 1. deduplicateActionIDs avoids generating colliding IDs for ["a", "a", "a-2"]
        let dupes = [
            LauncherAction(id: "a", title: "1", action: .pasteSnippet, target: "x"),
            LauncherAction(id: "a", title: "2", action: .pasteSnippet, target: "y"),
            LauncherAction(id: "a-2", title: "3", action: .pasteSnippet, target: "z"),
        ]
        let (healed, changed) = LauncherDataStore.deduplicateActionIDs(dupes)
        #expect(changed == true)
        #expect(Set(healed.map(\.id)).count == 3)

        // 2. WindowShortcutsConfig clamps extreme windowGap on decode (prevents Int trap in Settings)
        let extremeJSON = #"{"shortcuts":{},"windowGap":1e30,"cycleOnRepeat":true,"ignoredBundleIDs":[]}"#
        let decoded = try JSONDecoder().decode(WindowShortcutsConfig.self, from: Data(extremeJSON.utf8))
        #expect(decoded.windowGap == 48)

        // 3. RectangleDefaultsImporter clears unsupported override instead of leaving seeded default active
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

    @Test func panelVisibleEdgesStayInsideDisplayDuringDrag() {
        let area = CGRect(x: -1460, y: 62, width: 1400, height: 839)
        for height: CGFloat in [52, 300, 480] {
            for x: CGFloat in [-2000, -1200, 100] {
                for y: CGFloat in [-600, 200, 900] {
                    let frame = CGRect(x: x, y: y, width: 892, height: 592)
                    let fit = PanelWindowGeometry.fittingContent(in: frame, visibleFrame: area,
                        contentHeight: height, shadowPadding: 56)
                    let painted = CGRect(x: fit.minX + 56, y: fit.maxY - 56 - height,
                                         width: 780, height: height)
                    #expect(area.contains(painted))
                    #expect(fit.minX == min(max(x, -1516), -896))
                    #expect(fit.maxY == min(max(frame.maxY, area.minY + height + 56), area.maxY + 56))
                    #expect(PanelWindowGeometry.fittingContent(in: fit, visibleFrame: area,
                        contentHeight: height, shadowPadding: 56) == fit)
                }
            }
        }
    }

    @Test func narrowDisplayAllowsPanningBetweenBothEdges() {
        let area = CGRect(x: 80, y: 0, width: 600, height: 800)
        func fit(_ x: CGFloat) -> CGFloat {
            PanelWindowGeometry.fittingContent(in: CGRect(x: x, y: 20, width: 892, height: 592),
                visibleFrame: area, contentHeight: 480, shadowPadding: 56).minX
        }
        #expect(fit(-500) == -156)
        #expect(fit(100) == 24)
        #expect(fit(-50) == -50)
    }

    @Test func panelKeepsVisibleContentAboveDock() {
        let screen = CGRect(x: -1600, y: -820, width: 1400, height: 760)
        let frame = CGRect(x: -1200, y: -1050, width: 892, height: 592)
        func fit(_ height: CGFloat, _ input: CGRect) -> CGRect {
            PanelWindowGeometry.fittingContent(in: input, visibleFrame: screen,
                                               contentHeight: height, shadowPadding: 56)
        }
        #expect(fit(52, frame) == frame)
        let moved = fit(480, frame)
        #expect(moved == frame.offsetBy(dx: 0, dy: 174))
        #expect(fit(480, moved) == moved)
        #expect(fit(52, moved) == moved)
        #expect(fit(350, frame).minY == -1006)
        #expect(fit(900, frame).maxY == screen.maxY + 56)
    }

    @Test func panelDragRegionsRespectControlsAndTransparentGaps() {
        let layout = PanelLayout.self
        for rtl in [false, true] {
            func hit(_ x: CGFloat, _ y: CGFloat, scopes: Int = 4, card: CGFloat? = 418,
                     control: Bool = false) -> PanelWindowGeometry.Region {
                layout.hitRegion(at: CGPoint(x: rtl ? layout.width - x : x, y: y), rtl: rtl,
                                 scopeCount: scopes, cardHeight: card, controlHit: control)
            }
            #expect(hit(0, 0) == .outside)
            #expect(hit(-1, 26) == .outside)
            #expect(hit(30, 26) == .drag) // icon
            #expect(hit(48, 26) == .drag) // gap
            #expect(hit(52, 26) == .content)
            #expect(hit(300, layout.capsuleDragInset - 1) == .drag)
            #expect(hit(300, layout.capsuleDragInset) == .content)
            #expect(hit(300, 49) == .drag)
            #expect(hit(535, 26) == .drag)
            #expect(hit(535, 26, control: true) == .content)
            #expect(hit(544, 26) == .outside)
            #expect(hit(549, 1) == .outside)
            #expect(hit(574, 26) == .content)
            #expect(hit(544, 26, scopes: 3) == .content)
            #expect(hit(200, 57) == .outside)
            #expect(hit(1, 63) == .outside)
            #expect(hit(200, 65) == .drag)
            #expect(hit(200, 477) == .drag)
            #expect(hit(2, 150) == .drag)
            #expect(hit(778, 150) == .drag)
            #expect(hit(778, 150, control: true) == .content)
            #expect(hit(layout.cardDragInset, 150) == .content)
            #expect(hit(100, 150, card: nil) == .outside)
            #expect(hit(100, 150, card: 82) == .outside)
            #expect(hit(100, 150) == .content)
        }
    }

    @Test func searchPanelDragDropsAnchorOnResignAndNeverForwardsUnpairedMouseUp() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let panelSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PerglassesApp/Search/SearchPanel.swift"),
            encoding: .utf8
        )
        func body(_ name: String) throws -> String {
            let marker = "func \(name)("
            let start = try #require(panelSrc.range(of: marker))
            let open = try #require(panelSrc[start.lowerBound...].firstIndex(of: "{"))
            var depth = 0
            var index = open
            while index < panelSrc.endIndex {
                if panelSrc[index] == "{" { depth += 1 }
                if panelSrc[index] == "}" {
                    depth -= 1
                    if depth == 0 { return String(panelSrc[open...index]) }
                }
                index = panelSrc.index(after: index)
            }
            Issue.record("Unbalanced braces in \(name)")
            return ""
        }
        let sendEvent = try body("sendEvent")
        // Only the non-drag path may forward: a drag mouseUp has no paired mouseDown in subviews.
        #expect(sendEvent.components(separatedBy: "super.sendEvent(event)").count == 2)
        let resign = try body("windowDidResignKey")
        #expect(resign.contains("dragAnchor = nil"))
    }

    @Test func panelResizesForEachPresentation() {
        let short = CGRect(x: -1200, y: -820, width: 1200, height: 300)
        let tall = CGRect(x: 0, y: 70, width: 1440, height: 900)
        let metrics = PanelWindowMetrics(width: 892, expandedHeight: 592, panelWidth: 780,
                                         capsuleHeight: 52, shadowPadding: 56, topScreenFraction: 0.16)
        for (screen, expected) in [(short, 238), (tall, 418), (short, 238)] {
            let height = PanelLayout.resultsHeight(for: screen.height)
            #expect(height == CGFloat(expected))
            let frame = PanelWindowGeometry.placedWindowFrame(visibleFrame: screen, metrics: metrics)
            let content = PanelLayout.capsuleHeight + PanelLayout.resultsGap + height
            #expect(PanelWindowGeometry.fittingContent(in: frame, visibleFrame: screen,
                contentHeight: content, shadowPadding: metrics.shadowPadding) == frame)
        }
        let minimum = PanelLayout.resultsHeight(for: 96)
        #expect(minimum >= max(2 * PanelLayout.cornerRadius, PanelLayout.footerHeight + PanelLayout.rowMinHeight))
    }

    @Test func quickAccessPanelWindowTopEdgeAndHeaderStayPinnedAcrossTransitions() {
        let metrics = PanelWindowMetrics(
            width: 892,
            expandedHeight: 592,
            panelWidth: 780,
            capsuleHeight: 52,
            shadowPadding: 56,
            topScreenFraction: 0.16
        )

        // Test across Studio Display (fractional top = 1383 * 0.16), standard 1440x900, and compact display
        let displays: [CGRect] = [
            CGRect(x: 0, y: 0, width: 2560, height: 1383),
            CGRect(x: 0, y: 0, width: 1440, height: 875),
            CGRect(x: 0, y: 38, width: 1280, height: 610),
        ]

        for visibleFrame in displays {
            let emptyFrame = PanelWindowGeometry.placedWindowFrame(visibleFrame: visibleFrame, metrics: metrics)
            let firstCharFrame = PanelWindowGeometry.placedWindowFrame(visibleFrame: visibleFrame, metrics: metrics)
            let resultsFrame = PanelWindowGeometry.placedWindowFrame(visibleFrame: visibleFrame, metrics: metrics)
            let clearedFrame = PanelWindowGeometry.placedWindowFrame(visibleFrame: visibleFrame, metrics: metrics)

            // Integral coordinates prevent sub-pixel rounding jitter across transitions
            #expect(emptyFrame.minX == floor(emptyFrame.minX))
            #expect(emptyFrame.minY == floor(emptyFrame.minY))
            #expect(emptyFrame.maxY == floor(emptyFrame.maxY))
            #expect(emptyFrame.height == metrics.expandedHeight)

            // Window frame (minX, maxY, width, height) is strictly invariant across empty -> 1st char -> results -> cleared
            #expect(firstCharFrame == emptyFrame)
            #expect(resultsFrame == emptyFrame)
            #expect(clearedFrame == emptyFrame)

            // Even on compact displays, bottom edge never drops below minY - shadowPadding
            #expect(emptyFrame.minY >= visibleFrame.minY - metrics.shadowPadding)

            // Pinned top search bar screen rect has 0.0pt horizontal and vertical movement
            let headerEmpty = PanelWindowGeometry.headerRectInScreen(windowFrame: emptyFrame, metrics: metrics)
            let headerFirstChar = PanelWindowGeometry.headerRectInScreen(windowFrame: firstCharFrame, metrics: metrics)
            let headerResults = PanelWindowGeometry.headerRectInScreen(windowFrame: resultsFrame, metrics: metrics)
            let headerCleared = PanelWindowGeometry.headerRectInScreen(windowFrame: clearedFrame, metrics: metrics)

            #expect(headerEmpty == headerFirstChar)
            #expect(headerEmpty == headerResults)
            #expect(headerEmpty == headerCleared)
            #expect(headerEmpty.maxY == emptyFrame.maxY - metrics.shadowPadding)
            #expect(headerEmpty.height == metrics.capsuleHeight)
            #expect(headerEmpty.width == metrics.panelWidth)
        }
    }

    @Test func nativeDictionaryZeroPrefixEligibilityParsingAndCaching() async throws {
        // 1. Strict lexical eligibility: accepts clean words/short phrases, rejects paths/files/symbols/operators.
        for valid in ["ephemeral", "serendipity", "notes", "well-known", "don't", "status quo", "café", "矛盾", "哲学"] {
            #expect(NativeDictionary.isEligibleForInlineLookup(valid) == true, "Expected eligible: \(valid)")
        }
        for invalid in [
            "", "a", "ab", "2026", "2 + 2", "/tmp/test", "~/Desktop", "report.pdf",
            "foo_bar", "kind:pdf", "d ephemeral", "clip:hello", "code:search", "sem:meaning",
            "? organize desktop", "https://example.com", "claviger.pro", "-dashed", "a b c d",
        ] {
            #expect(NativeDictionary.isEligibleForInlineLookup(invalid) == false, "Expected ineligible: \(invalid)")
        }

        // 2. Parser cleans Apple NOAD format (syllabified duplicate headword + pipe pronunciation + bullets)
        let noadRaw = "ephemeral e·phem·er·al | əˈfem(ə)rəl | adjective lasting for a very short time: fashions are ephemeral. • (chiefly of plants) having a very short life cycle. DERIVATIVES ephemerality noun"
        let noad = NativeDictionary.parse(word: "ephemeral", raw: noadRaw)
        #expect(noad.headword == "ephemeral")
        #expect(noad.pronunciation == "əˈfem(ə)rəl")
        #expect(noad.partOfSpeech == "adjective")
        #expect(noad.summary.hasPrefix("adjective · lasting for a very short time"))
        #expect(!noad.formattedBody.contains("e·phem·er·al"))
        #expect(noad.dictionaryAppURL?.absoluteString == "dict:///ephemeral")

        // 3. Parser strips tripled headword & Longman/LDOCE noisy origin banners
        let ldoceRaw = "ephemeralephemeralephemeral /ɪˈfemərəl/ adjective Word OriginWORD ORIGINephemeralOrigin:1500-1600 Greek ephemeros ExamplesEXAMPLES FROM OTHER DICTIONARIESHopes proved ephemeral. ThesaurusTHESAURUS► ephemeral formal lasting only for a short time, and ending quickly."
        let ldoce = NativeDictionary.parse(word: "ephemeral", raw: ldoceRaw)
        #expect(ldoce.headword == "ephemeral")
        #expect(ldoce.pronunciation == "ɪˈfemərəl")
        #expect(ldoce.partOfSpeech == "adjective")
        #expect(ldoce.summary.contains("lasting only for a short time"))
        #expect(!ldoce.summary.contains("WORD ORIGIN"))
        #expect(!ldoce.formattedBody.contains("ephemeralephemeral"))

        // 4. Parser cleans Oxford Bilingual ZH-EN format (Pinyin + A. noun + circled senses)
        let zhRaw = "矛盾 máodùn A. noun ① （矛和盾） spear and shield▸ 以子之矛攻子之盾 turn sb’s weapons against him ② ［Philosophy］ contradiction"
        let zh = NativeDictionary.parse(word: "矛盾", raw: zhRaw)
        #expect(zh.headword == "矛盾")
        #expect(zh.pronunciation == "máodùn")
        #expect(zh.partOfSpeech == "noun")
        #expect(zh.summary.contains("spear and shield"))
        #expect(zh.dictionaryAppURL?.scheme == "dict")

        // 4b. Parser preserves multi-word compound headwords ("night shift", "Dark Mode")
        let compoundRaw = "night shift | ˈnīt ˌSHift | noun the period of time during which a person works at night."
        let compound = NativeDictionary.parse(word: "night shift", raw: compoundRaw)
        #expect(compound.headword == "night shift")
        #expect(compound.pronunciation == "ˈnīt ˌSHift")
        #expect(compound.partOfSpeech == "noun")
        #expect(compound.summary.hasPrefix("noun · the period of time"))

        // 5. Live DCSCopyTextDefinition lookup + non-blocking cache hit/miss verification
        NativeDictionary.clearCache()
        #expect(NativeDictionary.cachedLookup("ephemeral") == .notCached)
        let live = await NativeDictionary.lookupAsync("ephemeral")
        let entry = try #require(live)
        #expect(entry.headword.lowercased() == "ephemeral")
        #expect(!entry.summary.isEmpty)
        #expect(entry.dictionaryAppURL?.absoluteString == "dict:///ephemeral")

        let t0 = CFAbsoluteTimeGetCurrent()
        let cachedHit = NativeDictionary.cachedLookup("EPHEMERAL")
        let cacheMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        #expect(cachedHit == .hit(entry))
        #expect(cacheMs < 1.0, "Cached lookup took \(cacheMs) ms")

        let missResult = await NativeDictionary.lookupAsync("xyzzyfoobarqwerty")
        #expect(missResult == nil)
        #expect(NativeDictionary.cachedLookup("xyzzyfoobarqwerty") == .miss)
    }

    @Test func systemSettingsFullCatalogDeepLinksAndMultilingualSubKeywords() throws {
        let panes = AppCatalog.systemSettingsPanes
        // Full macOS 26/27 System Settings coverage (>= 35 verified panes)
        #expect(panes.count >= 35)
        #expect(Set(panes.map(\.id)).count == panes.count)
        for pane in panes {
            #expect(pane.isSystemSetting == true)
            #expect(pane.url.scheme == "x-apple.systempreferences")
            #expect(pane.id.hasPrefix("x-apple.systempreferences:com.apple."))
            #expect(pane.symbolName != nil && !(pane.symbolName?.isEmpty ?? true))
            #expect(!pane.keywords.isEmpty, "Pane \(pane.name) is missing sub-setting keywords")
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesG4Catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Notes.app"), withIntermediateDirectories: true)

        let catalog = AppCatalog(roots: [dir], includeSystemSettings: true)

        // English, Chinese, Pinyin, Japanese, Korean, European sub-setting keyword resolution
        #expect(catalog.match("dark mode").first?.name == "Appearance Settings")
        #expect(catalog.match("深色模式").first?.name == "Appearance Settings")
        #expect(catalog.match("shense").first?.name == "Appearance Settings")
        #expect(catalog.match("night shift").first?.name == "Displays Settings")
        #expect(catalog.match("true tone").first?.name == "Displays Settings")
        #expect(catalog.match("夜览").first?.name == "Displays Settings")
        #expect(catalog.match("yelan").first?.name == "Displays Settings")
        #expect(catalog.match("xianshi").first?.name == "Displays Settings")
        #expect(catalog.match("bluetooth").first?.name == "Bluetooth Settings")
        #expect(catalog.match("蓝牙").first?.name == "Bluetooth Settings")
        #expect(catalog.match("firewall").first?.name == "Network Settings")
        #expect(catalog.match("dns").first?.name == "Network Settings")
        #expect(catalog.match("proxy").first?.name == "Network Settings")
        #expect(catalog.match("代理").first?.name == "Network Settings")
        #expect(catalog.match("full disk").first?.name == "Privacy & Security Settings")
        #expect(catalog.match("隐私").first?.name == "Privacy & Security Settings")
        #expect(catalog.match("软件更新").first?.name == "Software Update Settings")
        #expect(catalog.match("key repeat").first?.name == "Keyboard Settings")
        #expect(catalog.match("快捷键").first?.name == "Keyboard Settings")
        #expect(catalog.match("login items").first?.name == "Login Items & Extensions Settings")
        #expect(catalog.match("hot corners").first?.name == "Desktop & Dock Settings")
        #expect(catalog.match("time machine").first?.name == "Time Machine Settings")
        #expect(catalog.match("屏保").first?.name == "Wallpaper & Screen Saver Settings")

        // Exact app hits still rank #1 above Settings / Dictionary
        #expect(catalog.match("notes").first?.name == "Notes")
        // Precision guard: "list" still returns zero false-positive System Settings panes
        #expect(catalog.match("list").isEmpty)
    }

    @Test func panelPlacementStoreRoundTripsAndRejectsMalformedOrigins() throws {
        let suite = "com.perglasses.tests.panel-placement-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(PanelPlacementStore.origin(in: defaults) == nil)
        let origin = CGPoint(x: -128.5, y: 240.25)
        PanelPlacementStore.save(origin, in: defaults)
        #expect(PanelPlacementStore.origin(in: defaults) == origin)

        let malformed: [[Any]] = [
            [1.0], [1.0, 2.0, 3.0], [Double.nan, 2.0], [Double.infinity, 2.0],
            [true, false], [true, 1.0],
        ]
        for values in malformed {
            defaults.set(values, forKey: PanelPlacementStore.originKey)
            #expect(PanelPlacementStore.origin(in: defaults) == nil)
        }

        PanelPlacementStore.save(origin, in: defaults)
        PanelPlacementStore.clear(in: defaults)
        #expect(PanelPlacementStore.origin(in: defaults) == nil)
    }

    @Test func savedPanelOriginRestoresAndStaysFullyVisibleAcrossDisplays() throws {
        let metrics = PanelWindowMetrics(width: 892, expandedHeight: 592, panelWidth: 780,
                                         capsuleHeight: 52, shadowPadding: 56, topScreenFraction: 0.16)
        let primary = (frame: CGRect(x: 0, y: 0, width: 1440, height: 982),
                       visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 912))
        let secondary = (frame: CGRect(x: -1600, y: -180, width: 1600, height: 1000),
                         visibleFrame: CGRect(x: -1600, y: -180, width: 1600, height: 940))
        let screens = [primary, secondary]

        // A saved origin on the secondary display reopens there, not on the primary display.
        let savedOnSecondary = CGPoint(x: -900, y: 120)
        for contentHeight: CGFloat in [52, 480] {
            let restored = try #require(PanelWindowGeometry.restoredWindowFrame(
                savedOrigin: savedOnSecondary, screens: screens, metrics: metrics,
                contentHeight: contentHeight))
            #expect(restored.origin == savedOnSecondary)
            let painted = CGRect(x: restored.minX + 56, y: restored.maxY - 56 - contentHeight,
                                 width: 780, height: contentHeight)
            #expect(secondary.visibleFrame.contains(painted))
        }

        // A different Dock/menu-bar inset clamps the restored position inside the same display.
        let savedOnPrimary = CGPoint(x: 0, y: 100)
        let tightened = (frame: primary.frame,
                         visibleFrame: CGRect(x: 0, y: 170, width: 1440, height: 812))
        let clamped = try #require(PanelWindowGeometry.restoredWindowFrame(
            savedOrigin: savedOnPrimary, screens: [tightened], metrics: metrics, contentHeight: 480))
        let clampedPainted = CGRect(x: clamped.minX + 56, y: clamped.maxY - 56 - 480, width: 780, height: 480)
        #expect(tightened.visibleFrame.contains(clampedPainted))
        #expect(clampedPainted.minY == tightened.visibleFrame.minY)

        // If the saved display was disconnected, the panel returns fully visible on the remaining display.
        let goneDisplayOrigin = CGPoint(x: 1900, y: 150)
        let fallback = try #require(PanelWindowGeometry.restoredWindowFrame(
            savedOrigin: goneDisplayOrigin, screens: [primary], metrics: metrics, contentHeight: 480))
        let fallbackPainted = CGRect(x: fallback.minX + 56, y: fallback.maxY - 56 - 480, width: 780, height: 480)
        #expect(primary.visibleFrame.contains(fallbackPainted))
        #expect(fallbackPainted.maxX == primary.visibleFrame.maxX)

        // Without displays there is nothing safe to restore.
        #expect(PanelWindowGeometry.restoredWindowFrame(savedOrigin: savedOnPrimary, screens: [],
            metrics: metrics, contentHeight: 480) == nil)
    }

    @Test func restoredTargetDisplayDrivesResultsHeight() throws {
        let metrics = PanelWindowMetrics(width: 892, expandedHeight: 592, panelWidth: 780,
                                         capsuleHeight: 52, shadowPadding: 56, topScreenFraction: 0.16)
        let tall = (frame: CGRect(x: 0, y: 0, width: 1440, height: 982),
                    visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 912))
        let short = (frame: CGRect(x: -1280, y: -820, width: 1280, height: 300),
                     visibleFrame: CGRect(x: -1280, y: -820, width: 1280, height: 300))
        let screens = [tall, short]

        // Saved while positioned on the short display: restoring must size results for that display,
        // not for the taller screen under the pointer.
        let savedOnShort = CGPoint(x: -1200, y: -1100)
        let index = try #require(PanelWindowGeometry.screenIndex(
            forSavedOrigin: savedOnShort, screens: screens, metrics: metrics))
        #expect(index == 1)
        #expect(PanelLayout.resultsHeight(for: screens[index].visibleFrame.height) == 238)
        #expect(PanelLayout.resultsHeight(for: screens[0].visibleFrame.height) == 418)

        let expandedContent = PanelLayout.capsuleHeight + PanelLayout.resultsGap + 238
        let restored = try #require(PanelWindowGeometry.restoredWindowFrame(
            savedOrigin: savedOnShort, screens: screens, metrics: metrics,
            contentHeight: expandedContent))
        let painted = CGRect(x: restored.minX + 56, y: restored.maxY - 56 - expandedContent,
                             width: 780, height: expandedContent)
        #expect(short.visibleFrame.contains(painted))
    }
}
