import Foundation
import Testing
@testable import PerglassesCore

@Suite struct SpotlightBridgeTests {
    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private static let fixedNow: Date = {
        utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 30, second: 0))!
    }()

    // MARK: - Predicate Generation

    @Test func generatesMDQueryPredicatesForAllOperators() {
        let parsed = QueryFilterParser.parse(
            "kind:pdf ext:pdf modified:>2026-01-01 size:>10mb tag:work \"annual report\" -draft budget",
            now: Self.fixedNow,
            calendar: Self.utcCalendar,
            homeDirectory: "/Users/tester"
        )
        let query = SpotlightMetadataBridge.buildQueryString(for: parsed)
        #expect(query != nil)
        let q = query!
        #expect(q.contains("kMDItemContentTypeTree == \"com.adobe.pdf\""))
        #expect(q.contains("kMDItemFSName == \"*.pdf\"c"))
        #expect(q.contains("kMDItemFSContentChangeDate >= $time.iso(2026-01-02T00:00:00Z)"))
        #expect(q.contains("kMDItemFSSize > 10000000"))
        #expect(q.contains("kMDItemUserTags == \"*work*\"cd"))
        #expect(q.contains("annual report"))
        #expect(q.contains("budget"))
        #expect(q.contains("kMDItemDisplayName != \"*draft*\"cd"))
    }

    @Test func escapesSpecialCharactersAndHandlesEmptyQueries() {
        #expect(SpotlightMetadataBridge.escapeLiteral("a\"b\\c*d") == "a\\\"b\\\\c\\*d")
        let empty = QueryFilterParser.parse("   ")
        #expect(SpotlightMetadataBridge.buildQueryString(for: empty) == nil)
    }

    @Test func respectsScopeKindsWhenNoExplicitKindFilter() {
        let parsed = QueryFilterParser.parse("vacation")
        let q = SpotlightMetadataBridge.buildQueryString(for: parsed, scopeKinds: [.video])
        #expect(q?.contains("kMDItemContentTypeTree == \"public.movie\"") == true)
    }

    // MARK: - Noise & Privacy Exclusions

    @Test func filtersOutNoiseSystemCacheSecretAndTrashedPaths() {
        let home = "/Users/tester"
        let noisePaths = [
            "/Users/tester/repo/.git/HEAD",
            "/Users/tester/app/node_modules/lodash/index.js",
            "/Users/tester/Library/Caches/com.apple.Safari/cache.db",
            "/Users/tester/Library/Application Support/Perglasses/index.sqlite",
            "/Users/tester/.Trash/deleted.pdf",
            "/System/Library/Frameworks/QTKit.framework/Versions/A/Resources/Play.pdf",
            "/Applications/Safari.app/Contents/Resources/icon.png",
            "/Users/tester/Documents/.env",
            "/Users/tester/Documents/id_rsa",
            "/Users/tester/Documents/passwords.txt",
            "/Users/tester/Work/DerivedData/Build/app.swift",
            "/Users/tester/Work/Pods/Alamofire/file.swift",
        ]
        for path in noisePaths {
            #expect(
                SpotlightMetadataBridge.isNoisePath(path, homeDirectory: home),
                "Expected noise path to be excluded: \(path)"
            )
        }

        let cleanPaths = [
            "/Users/tester/Downloads/Invoice_2026.pdf",
            "/Users/tester/Desktop/Design.png",
            "/Applications/Safari.app",
            "/Users/tester/Library/Mobile Documents/com~apple~CloudDocs/Notes.md",
            "/Users/tester/Library/CloudStorage/GoogleDrive/Budget.xlsx",
            "/Volumes/ExternalSSD/Archive/Photo.jpg",
        ]
        for path in cleanPaths {
            #expect(
                !SpotlightMetadataBridge.isNoisePath(path, homeDirectory: home),
                "Expected user path to be allowed: \(path)"
            )
        }

        // User-configured excluded folders & extensions
        #expect(SpotlightMetadataBridge.isNoisePath(
            "/Users/tester/Downloads/secret-folder/doc.pdf",
            homeDirectory: home,
            excludedFolders: ["/Users/tester/Downloads/secret-folder"]
        ))
        #expect(SpotlightMetadataBridge.isNoisePath(
            "/Users/tester/Downloads/clip.heic",
            homeDirectory: home,
            excludedExtensions: ["heic"]
        ))
    }

    // MARK: - Canonical Deduplication & Merging

    @Test func deduplicatesByCanonicalPathAndPreservesLocalRichMetadata() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesDedup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let realFile = dir.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: realFile)
        let symlinkFile = dir.appendingPathComponent("report-link.pdf")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realFile)

        let extraFile = dir.appendingPathComponent("external.pdf")
        try Data("pdf".utf8).write(to: extraFile)

        let localStrong = SearchHit(
            path: realFile.path,
            kind: .pdf,
            score: 4.5,
            z: 3.1,
            keywordRank: 1,
            segment: .page,
            segmentID: 42,
            loc: 7,
            excerpt: "«quarterly» revenue rose",
            modified: 1_700_000_000,
            size: 500_000,
            info: ["pages": "12"]
        )
        let localWeaker = SearchHit(
            path: dir.appendingPathComponent("weak.pdf").path,
            kind: .pdf,
            score: 1.0,
            segment: .page,
            segmentID: 43,
            loc: 1
        )
        let spotlightDuplicate = SearchHit(
            path: symlinkFile.path,
            kind: .pdf,
            score: 2.0,
            segment: .name,
            segmentID: 0,
            info: ["source": "spotlight"]
        )
        let spotlightNew = SearchHit(
            path: extraFile.path,
            kind: .pdf,
            score: 1.9,
            segment: .name,
            segmentID: 0,
            info: ["source": "spotlight"]
        )

        let merged = SpotlightMetadataBridge.merge(
            local: [localStrong, localWeaker],
            spotlight: [spotlightDuplicate, spotlightNew],
            limit: 10
        )

        #expect(merged.count == 3)
        // Local hit kept with its rich page number, excerpt, and semantic z-score.
        #expect(merged[0].path == realFile.path)
        #expect(merged[0].loc == 7)
        #expect(merged[0].excerpt == "«quarterly» revenue rose")
        #expect(!merged[0].isSpotlightFallback)

        // Whole-Mac Spotlight hit appears immediately after strong local hits (above weaker tail) and stays strong.
        #expect(merged[1].path == extraFile.path)
        #expect(merged[1].isSpotlightFallback)
        #expect(merged[1].score < merged[0].score)
        #expect(Searcher.strongCount(merged) == 2)

        // Weak local hit stays in the weaker tail.
        #expect(merged[2].path == localWeaker.path)

        // APFS `/System/Volumes/Data` firmlink normalization & deduplication
        #expect(SpotlightMetadataBridge.normalizeFirmlinkPath("/System/Volumes/Data/Users/tester/Downloads/a.pdf")
            == "/Users/tester/Downloads/a.pdf")
        let firmlinkDup = SearchHit(
            path: "/System/Volumes/Data" + realFile.path,
            kind: .pdf,
            score: 2.0,
            segment: .name,
            segmentID: 0,
            info: ["source": "spotlight"]
        )
        let firmlinkMerged = SpotlightMetadataBridge.merge(local: [localStrong], spotlight: [firmlinkDup], limit: 10)
        #expect(firmlinkMerged.count == 1)
        #expect(!firmlinkMerged[0].isSpotlightFallback)
    }

    // MARK: - Live Cancellation & Bounded Latency

    @Test func handlesImmediateCancellationAndBoundedTimeoutCleanly() async {
        let cancelledTask = Task {
            await SpotlightMetadataBridge.search(query: "kind:pdf", limit: 10, timeoutMs: 250)
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        #expect(cancelledResult.isEmpty)

        // Short bounded timeout on a real MDQuery must finish quickly without hanging and resolve real macOS apps.
        let started = Date()
        let appHits = await SpotlightMetadataBridge.search(query: "kind:app Safari", limit: 5, timeoutMs: 400)
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 2.0)
        #expect(appHits.contains { $0.path.hasSuffix("Safari.app") && $0.isSpotlightFallback })
    }
}
