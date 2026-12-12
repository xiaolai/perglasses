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
}
