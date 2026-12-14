import Foundation
import Testing
@testable import PerglassesCore

@Suite struct StatusMenuStateTests {
    private let sixFolders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]

    @Test func tinyTwoOfTwoBatchStaysCalmUpToDateWithNoProgressBar() {
        var gate = IndexingProgressGate()
        let pct0 = gate.update(IndexingSample(active: true, done: 0, total: 2), now: 0.0)
        let pct2 = gate.update(IndexingSample(active: true, done: 2, total: 2), now: 3.0)
        #expect(pct0 == nil)
        #expect(pct2 == nil)

        let presentation = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .indexing(done: 2, total: 2),
                sustainedIndexingPercent: pct2,
                searchableCount: 48_320,
                folderNames: sixFolders
            )
        )

        #expect(presentation.kind == .upToDate)
        #expect(presentation.title == "Up to Date")
        #expect(!presentation.title.contains("100%"))
        #expect(!presentation.title.contains("2 of 2"))
        #expect(presentation.subtitle == "48,320 items indexed")
        #expect(presentation.folderLine == "Desktop, Documents, Downloads +3")
        #expect(presentation.progress == nil)
    }

    @Test func genuineBulkBatchShowsIndexingPercentAndFilesSubtitleOnlyAfterGateDelay() {
        var gate = IndexingProgressGate()
        let beforeDelay = gate.update(IndexingSample(active: true, done: 1_240, total: 2_950), now: 0.0)
        #expect(beforeDelay == nil)

        let calmBeforeDelay = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .indexing(done: 1_240, total: 2_950),
                sustainedIndexingPercent: beforeDelay,
                searchableCount: 48_320,
                folderNames: sixFolders
            )
        )
        #expect(calmBeforeDelay.kind == .upToDate)
        #expect(calmBeforeDelay.progress == nil)

        let afterDelay = gate.update(IndexingSample(active: true, done: 1_240, total: 2_950), now: 2.6)
        #expect(afterDelay == 42)

        let active = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .indexing(done: 1_240, total: 2_950),
                sustainedIndexingPercent: afterDelay,
                searchableCount: 48_320,
                folderNames: sixFolders
            )
        )

        #expect(active.kind == .activeIndexing)
        #expect(active.title == "Indexing 42%")
        #expect(active.subtitle == "1,240 of 2,950 files")
        #expect(active.folderLine == nil)
        #expect(active.progress == 0.42)
    }

    @Test func completedBulkPassNeverDisplays100PercentAndTransitionsImmediatelyOnIdle() {
        var gate = IndexingProgressGate()
        _ = gate.update(IndexingSample(active: true, done: 0, total: 2_950), now: 0.0)
        let pctAtEnd = gate.update(IndexingSample(active: true, done: 2_950, total: 2_950), now: 3.0)
        #expect(pctAtEnd == 99)

        let clamped = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .indexing(done: 2_950, total: 2_950),
                sustainedIndexingPercent: 100, // Even if a caller passed 100, presentation clamps to 99%.
                searchableCount: 48_320,
                folderNames: sixFolders
            )
        )
        #expect(clamped.kind == .activeIndexing)
        #expect(clamped.title == "Indexing 99%")
        #expect(!clamped.title.contains("100%"))
        #expect(clamped.progress == 0.99)

        // The instant activity becomes .idle (even while IndexingProgressGate is still in 1s grace),
        // StatusMenu transitions immediately back to calm Up to Date with no progress bar.
        let gracePct = gate.update(.idle, now: 3.1)
        #expect(gracePct == 99)

        let finished = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .idle,
                sustainedIndexingPercent: gracePct,
                searchableCount: 51_270,
                folderNames: sixFolders
            )
        )
        #expect(finished.kind == .upToDate)
        #expect(finished.title == "Up to Date")
        #expect(finished.subtitle == "51,270 items indexed")
        #expect(finished.progress == nil)
    }

    @Test func pausedStateShowsIndexingPausedAndSuppressesProgressBar() {
        let paused = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .indexing(done: 1_240, total: 2_950),
                sustainedIndexingPercent: 42,
                searchableCount: 48_320,
                paused: true,
                pendingCount: 1_710,
                folderNames: sixFolders
            )
        )

        #expect(paused.kind == .paused)
        #expect(paused.title == "Indexing Paused")
        #expect(paused.subtitle == "48,320 items indexed")
        #expect(paused.folderLine == "Desktop, Documents, Downloads +3")
        #expect(paused.progress == nil)
    }

    @Test func folderScopeSummaryStaysSingleLineAndPrioritizesIssueFolders() {
        #expect(StatusMenuPresentation.formatFolderScope([]) == nil)
        #expect(StatusMenuPresentation.formatFolderScope(["Documents"]) == "Documents")
        #expect(
            StatusMenuPresentation.formatFolderScope(["Desktop", "Documents", "Downloads"])
                == "Desktop, Documents, Downloads"
        )
        #expect(
            StatusMenuPresentation.formatFolderScope(sixFolders)
                == "Desktop, Documents, Downloads +3"
        )
        #expect(
            StatusMenuPresentation.formatFolderScope(
                ["Desktop", "Documents", "Downloads", "Backup (not connected)", "Movies"],
                issueNames: ["Backup (not connected)"]
            ) == "Backup (not connected), Desktop, Documents +2"
        )
    }

    @Test func codeIndexingUsesGatedPercentAndFilesSubtitle() {
        let codeActive = StatusMenuPresentation.resolve(
            StatusMenuInput(
                hasFolders: true,
                activity: .idle,
                sustainedCodeIndexingPercent: 58,
                codeIndexing: (done: 174, total: 300),
                searchableCount: 12_400,
                folderNames: ["Desktop", "Documents"]
            )
        )

        #expect(codeActive.kind == .activeIndexing)
        #expect(codeActive.title == "Indexing Code 58%")
        #expect(codeActive.subtitle == "174 of 300 files")
        #expect(codeActive.folderLine == nil)
        #expect(codeActive.progress == 0.58)
    }
}
