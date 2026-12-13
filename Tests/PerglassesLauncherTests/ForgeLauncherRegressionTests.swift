import CoreFoundation
import Foundation
import Testing
@testable import PerglassesLauncher

@Suite("Forge Stage 2 Regression Tests (Launcher)")
struct ForgeLauncherRegressionTests {
    // MARK: - P0-1: CoreAudio CFStringRef ownership (`takeRetainedValue`)

    @Test("CoreAudioCFStringBridge.consumeRetained balances +1 CFString retain count with zero leak")
    func coreAudioCFStringOwnershipBalancesRetainCount() {
        // Create a non-immortal mutable CFString with retain count 1, then manually retain (+1 -> 2)
        // to simulate a CoreAudio HAL Create-Rule CFStringRef returned via AudioObjectGetPropertyData.
        guard let mutable = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, "MacBook Pro Speakers" as CFString) else {
            Issue.record("CFStringCreateMutableCopy failed")
            return
        }
        let baselineCount = CFGetRetainCount(mutable)
        let retainedUnmanaged = Unmanaged<CFString>.passRetained(mutable)
        #expect(CFGetRetainCount(mutable) == baselineCount + 1)

        let bridged = CoreAudioCFStringBridge.consumeRetained(retainedUnmanaged)
        #expect(bridged == "MacBook Pro Speakers")
        // After ARC releases the temporary bridged CFString reference, retain count must return to baseline.
        #expect(CFGetRetainCount(mutable) == baselineCount)
        #expect(CoreAudioCFStringBridge.consumeRetained(nil) == nil)
    }

    // MARK: - P1-4: Browser tab title with embedded tab characters

    @Test("BrowserTabScriptParser preserves URLs when tab titles contain raw tab characters")
    func browserTabParserHandlesUnitSeparatorAndTabsInTitle() {
        let sep = String(BrowserTabScriptParser.fieldSeparator)
        let usOutput = [
            "1\(sep)1\(sep)Sprint\tPlanning\tBoard\(sep)https://linear.app/team/board",
            "2\(sep)3\(sep)Docs\tOverview\(sep)https://swift.org/documentation",
        ].joined(separator: "\n")

        let usTabs = BrowserTabScriptParser.parseOutput(usOutput, browser: .safari)
        #expect(usTabs.count == 2)
        #expect(usTabs[0].title == "Sprint\tPlanning\tBoard")
        #expect(usTabs[0].url.absoluteString == "https://linear.app/team/board")
        #expect(usTabs[1].title == "Docs\tOverview")
        #expect(usTabs[1].url.absoluteString == "https://swift.org/documentation")

        // Even legacy tab-delimited output anchors URL on the final field so titles with tabs don't corrupt URLs.
        let legacyTabTitle = "1\t2\tDesign\tReview\tNotes\thttps://figma.com/file/abc"
        let legacyTabs = BrowserTabScriptParser.parseOutput(legacyTabTitle, browser: .chrome)
        #expect(legacyTabs.count == 1)
        #expect(legacyTabs[0].title == "Design\tReview\tNotes")
        #expect(legacyTabs[0].url.absoluteString == "https://figma.com/file/abc")
    }

    // MARK: - P1-5: Bare-word prefix non-shadowing

    @Test("Bare words (win, window, snip, ipa, sym) are non-exclusive so Quick Keys, screenshotSelection, and files are never shadowed")
    func bareWordsDoNotShadowQuickKeysOrSystemCommands() {
        let nonExclusiveBareWords = ["win", "window", "windows", "snip", "ipa", "sym", "窗口", "視窗", "clip", "cb", "d"]
        for word in nonExclusiveBareWords {
            #expect(
                !InstantPrefixRouter.isDedicatedExclusivePrefix(word),
                "Bare word '\(word)' must NOT be an exclusive instant prefix"
            )
            #expect(InstantPrefixRouter.dedicatedRoute(for: word) == nil)
        }

        // Explicitly delimited forms MUST activate dedicated instant routes
        #expect(InstantPrefixRouter.dedicatedRoute(for: "clip:") == .clipboard(filter: ""))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "clip:invoice") == .clipboard(filter: "invoice"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "cb invoice") == .clipboard(filter: "invoice"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "ipa:") == .symbols(filter: "", isIPA: true))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "ipa schwa") == .symbols(filter: "schwa", isIPA: true))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "sym:") == .symbols(filter: "", isIPA: false))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "sym arrow") == .symbols(filter: "arrow", isIPA: false))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "snip:") == .snippets(filter: ""))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "snip ") == .snippets(filter: ""))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "snip email") == .snippets(filter: "email"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "win ") == .openWindows(filter: ""))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "win:") == .openWindows(filter: ""))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "win safari") == .openWindows(filter: "safari"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "window notes") == .openWindows(filter: "notes"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "windows: Safari") == .openWindows(filter: "Safari"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "視窗: Notes") == .openWindows(filter: "Notes"))
        #expect(WindowSwitcherIndex.parseWindowPrefix("windows: Safari") == (true, "Safari"))
        #expect(WindowSwitcherIndex.parseWindowPrefix("視窗: Notes") == (true, "Notes"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "d serendipity") == .dictionary(word: "serendipity"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "~/Documents") == .path(query: "~/Documents"))
        #expect(InstantPrefixRouter.dedicatedRoute(for: "/Applications") == .path(query: "/Applications"))

        // Bare "snip" continues to match SystemCommandKind.screenshotSelection cleanly!
        let snipCommands = SystemCommandCatalog.match("snip")
        #expect(snipCommands.contains(where: { $0.kind == .screenshotSelection }))
    }

    // MARK: - P1-3: PathNavigator prefetches file size & modification date off SwiftUI render path

    @Test("PathNavigator prefetches fileSizeBytes and modifiedTimestamp for files")
    func pathNavigatorPrefetchesFileMetadata() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perglasses-pathnav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        let payload = Data("hello perglasses".utf8)
        try payload.write(to: fileURL)

        let entries = PathNavigator.list(for: dir.path + "/")
        let match = try #require(entries.first(where: { $0.name == "sample.txt" }))
        #expect(!match.isDirectory)
        #expect(match.fileSizeBytes == Int64(payload.count))
        #expect((match.modifiedTimestamp ?? 0) > 0)
    }

    // MARK: - Stage 2 #3: CachedFormatters thread safety

    @Test("CachedFormatters handles concurrent formatting across locales without crashes")
    func cachedFormattersAreThreadSafe() async {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        await withTaskGroup(of: String.self) { group in
            for i in 0..<32 {
                group.addTask {
                    let loc = Locale(identifier: i % 2 == 0 ? "en_US" : "de_DE")
                    let iso = CachedFormatters.formatISO8601UTC(now)
                    let num = LocaleFormatters.decimal(1234.56, locale: loc)
                    let bytes = LocaleFormatters.byteCount(4096)
                    return "\(iso)|\(num)|\(bytes)"
                }
            }
            var count = 0
            for await line in group {
                #expect(!line.isEmpty)
                count += 1
            }
            #expect(count == 32)
        }
    }
}
