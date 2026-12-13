import Foundation
import Testing
@testable import PerglassesCore

@Suite struct QueryFilterParserTests {
    /// Fixed reference clock: 2026-12-13 15:30:00 UTC
    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private static let fixedNow: Date = {
        utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 30, second: 0))!
    }()

    private static let testHome = "/Users/tester"

    private func parse(_ raw: String) -> ParsedSearchQuery {
        QueryFilterParser.parse(raw, now: Self.fixedNow, calendar: Self.utcCalendar, homeDirectory: Self.testHome)
    }

    // MARK: - kind:

    @Test func parsesAllKindFiltersAndAliases() {
        let cases: [(String, MetadataKindFilter)] = [
            ("kind:pdf", .pdf),
            ("kind:image", .image),
            ("kind:photo", .image),
            ("kind:screenshot", .screenshot),
            ("kind:video", .video),
            ("kind:movie", .video),
            ("kind:audio", .audio),
            ("kind:music", .audio),
            ("kind:doc", .doc),
            ("kind:document", .doc),
            ("kind:folder", .folder),
            ("kind:dir", .folder),
            ("kind:app", .app),
            ("kind:application", .app),
            ("kind:archive", .archive),
            ("kind:zip", .archive),
            ("kind:spreadsheet", .spreadsheet),
            ("kind:excel", .spreadsheet),
            ("kind:presentation", .presentation),
            ("kind:keynote", .presentation),
            ("kind:code", .code),
            ("kind:source", .code),
        ]
        for (query, expected) in cases {
            let parsed = parse(query)
            #expect(parsed.filters.kinds == [expected], "query: \(query)")
            #expect(parsed.freeText.isEmpty, "query: \(query)")
            #expect(parsed.isFilterOnly)
        }
    }

    @Test func parsesMultilingualKindAliasesAndFullwidthColon() {
        #expect(parse("kind:图片").filters.kinds == [.image])
        #expect(parse("kind:文档").filters.kinds == [.doc])
        #expect(parse("kind:文件夹").filters.kinds == [.folder])
        #expect(parse("kind:代码").filters.kinds == [.code])
        #expect(parse("类型：视频").filters.kinds == [.video])
        #expect(parse("kind:写真").filters.kinds == [.image])
        #expect(parse("kind:フォルダ").filters.kinds == [.folder])
        #expect(parse("kind:문서").filters.kinds == [.doc])
        #expect(parse("kind:pdf,image").filters.kinds == [.pdf, .image])
    }

    // MARK: - ext:

    @Test func parsesExtensionFilters() {
        #expect(parse("ext:swift").filters.extensions == ["swift"])
        #expect(parse("ext:.PDF").filters.extensions == ["pdf"])
        #expect(parse("ext:*.md").filters.extensions == ["md"])
        #expect(parse("ext:png,jpg,HEIC").filters.extensions == ["png", "jpg", "heic"])
        #expect(parse("ext:swift Searcher").freeText == "Searcher")
    }

    // MARK: - in:

    @Test func parsesFolderShortcutsAndNamedFolders() {
        let dl = parse("in:downloads")
        #expect(dl.filters.folders == [.paths(["/Users/tester/Downloads"])])
        #expect(dl.filters.folders[0].matches(path: "/Users/tester/Downloads/report.pdf"))
        #expect(!dl.filters.folders[0].matches(path: "/Users/tester/Documents/report.pdf"))

        #expect(parse("in:desktop").filters.folders == [.paths(["/Users/tester/Desktop"])])
        #expect(parse("in:documents").filters.folders == [.paths(["/Users/tester/Documents"])])
        #expect(parse("in:下载").filters.folders == [.paths(["/Users/tester/Downloads"])])
        #expect(parse("in:~/Projects/Alpha").filters.folders == [.paths(["/Users/tester/Projects/Alpha"])])
        #expect(parse("in:/Applications").filters.folders == [.paths(["/Applications"])])
        #expect(parse("in:apps").filters.folders == [.paths(["/Applications", "/System/Applications", "/Users/tester/Applications"])])

        let named = parse("in:\"Project Alpha\" budget")
        #expect(named.filters.folders == [.named("Project Alpha")])
        #expect(named.freeText == "budget")
        #expect(named.filters.folders[0].matches(path: "/Volumes/Work/Project Alpha/Q4.pdf"))
        #expect(!named.filters.folders[0].matches(path: "/Volumes/Work/Project Beta/Q4.pdf"))
    }

    // MARK: - modified: / date:

    @Test func parsesRelativeAndAbsoluteModifiedDates() {
        let startOfToday = Self.utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 13))!.timeIntervalSince1970
        let startOfTomorrow = Self.utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 14))!.timeIntervalSince1970
        let startOfYesterday = Self.utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12))!.timeIntervalSince1970

        let today = parse("modified:today")
        #expect(today.filters.modified.count == 1)
        #expect(today.filters.modified[0].matches(startOfToday + 3600))
        #expect(!today.filters.modified[0].matches(startOfToday - 1))
        #expect(!today.filters.modified[0].matches(startOfTomorrow))

        let yesterday = parse("date:yesterday")
        #expect(yesterday.filters.modified[0].matches(startOfYesterday + 100))
        #expect(!yesterday.filters.modified[0].matches(startOfToday))

        let week = parse("modified:week")
        #expect(week.filters.modified[0].matches(startOfToday - 6 * 86_400))
        #expect(!week.filters.modified[0].matches(startOfToday - 8 * 86_400))

        let month = parse("modified:month")
        #expect(month.filters.modified[0].matches(startOfToday - 25 * 86_400))
        #expect(!month.filters.modified[0].matches(startOfToday - 35 * 86_400))

        let year = parse("modified:year")
        #expect(year.filters.modified[0].matches(startOfToday - 300 * 86_400))
        #expect(!year.filters.modified[0].matches(startOfToday - 400 * 86_400))

        let exactDay = parse("date:2026-06-15")
        let june15Noon = Self.utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!.timeIntervalSince1970
        let june16Start = Self.utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 16))!.timeIntervalSince1970
        #expect(exactDay.filters.modified[0].matches(june15Noon))
        #expect(!exactDay.filters.modified[0].matches(june16Start))

        let afterDate = parse("date:>2026-06-15")
        #expect(!afterDate.filters.modified[0].matches(june15Noon))
        #expect(afterDate.filters.modified[0].matches(june16Start))

        let beforeDate = parse("modified:<2026-06-15")
        #expect(beforeDate.filters.modified[0].matches(june15Noon - 86_400))
        #expect(!beforeDate.filters.modified[0].matches(june15Noon))
    }

    // MARK: - size:

    @Test func parsesSizeFiltersAcrossUnits() {
        let gt10mb = parse("size:>10mb")
        #expect(gt10mb.filters.sizes.count == 1)
        #expect(gt10mb.filters.sizes[0].matches(10_000_001))
        #expect(!gt10mb.filters.sizes[0].matches(10_000_000))

        let lt500kb = parse("size:<500kb")
        #expect(lt500kb.filters.sizes[0].matches(499_999))
        #expect(!lt500kb.filters.sizes[0].matches(500_000))

        let gt1gb = parse("size:>1gb")
        #expect(gt1gb.filters.sizes[0].matches(1_500_000_000))
        #expect(!gt1gb.filters.sizes[0].matches(500_000_000))

        let iec = parse("size:>=1mib")
        #expect(iec.filters.sizes[0].matches(1_048_576))
        #expect(!iec.filters.sizes[0].matches(1_048_575))

        let range = parse("size:1mb..5mb")
        #expect(range.filters.sizes[0].matches(2_000_000))
        #expect(!range.filters.sizes[0].matches(6_000_000))
    }

    // MARK: - tag:, phrases, negations & combined multilingual queries

    @Test func parsesTagsPhrasesNegationsAndCombinedMultilingualQuery() {
        let q = parse("kind:pdf in:downloads modified:week size:>1mb tag:work tag:\"Tax 2026\" \"annual report\" -draft 财务")
        #expect(q.filters.kinds == [.pdf])
        #expect(q.filters.folders == [.paths(["/Users/tester/Downloads"])])
        #expect(q.filters.modified.count == 1)
        #expect(q.filters.sizes.count == 1)
        #expect(q.filters.tags == ["work", "Tax 2026"])
        #expect(q.filters.exactPhrases == ["annual report"])
        #expect(q.filters.excludedTerms == ["draft"])
        #expect(q.freeText == "annual report 财务")
        #expect(!q.isFilterOnly)
        #expect(q.hasMetadataFilters)
    }

    // MARK: - Non-interference & invalid inputs

    @Test func preservesExistingPrefixesURLsCalculatorAndInvalidTokens() {
        for untouched in [
            "code:retry with backoff",
            "sem:beach sunset",
            "clip:password",
            "https://example.com/docs:latest",
            "12:30 meeting",
            "-5 + 10",
            "kind:",
            "kind:notakind",
            "ext:",
            "in:",
            "modified:someday",
            "size:huge",
            "tag:",
        ] {
            let parsed = parse(untouched)
            #expect(!parsed.hasMetadataFilters, "should not consume as metadata filter: \(untouched)")
            #expect(parsed.freeText == untouched, "should preserve freeText verbatim: \(untouched)")
        }
    }

    // MARK: - Local SQLite Searcher Integration

    @Test func searcherAppliesStructuredFiltersAndFinderTagsLocally() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesFilterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let invoices = dir.appendingPathComponent("Invoices")
        let docs = dir.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: invoices, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)

        let taggedPDF = invoices.appendingPathComponent("Q4_Budget_2026.pdf")
        try Data("pdf".utf8).write(to: taggedPDF)
        try (taggedPDF as NSURL).setResourceValue(["Work", "Finance"], forKey: .tagNamesKey)

        let draftPDF = invoices.appendingPathComponent("Q4_Budget_Draft.pdf")
        try Data("pdf".utf8).write(to: draftPDF)

        let smallMD = docs.appendingPathComponent("notes.md")
        try Data("notes".utf8).write(to: smallMD)

        let now = Date().timeIntervalSince1970
        let oldTime = now - 40 * 86_400

        let store = try IndexStore(directory: dir.appendingPathComponent("idx"))
        let id1 = try store.insert(Candidate(path: taggedPDF.path, kind: .pdf, size: 15_000_000, mtime: now - 300, inode: 1, device: 1))
        try store.addSegment(file: id1, kind: .page, modality: .text, loc: 1, text: "Quarterly budget approval for 2026.")

        let id2 = try store.insert(Candidate(path: draftPDF.path, kind: .pdf, size: 2_000_000, mtime: oldTime, inode: 2, device: 1))
        try store.addSegment(file: id2, kind: .page, modality: .text, loc: 1, text: "Quarterly budget draft notes.")

        let id3 = try store.insert(Candidate(path: smallMD.path, kind: .doc, size: 4_000, mtime: now - 60, inode: 3, device: 1))
        try store.addSegment(file: id3, kind: .chunk, modality: .text, loc: 1, text: "Quarterly budget checklist in markdown.")

        let searcher = try Searcher(store: store, loadVectors: false)

        // Filter-only: kind:pdf
        let allPDFs = try searcher.search("kind:pdf", queryVector: nil)
        #expect(Set(allPDFs.map(\.path)) == [taggedPDF.path, draftPDF.path])

        // Filter-only: kind:pdf modified:today
        let todayPDFs = try searcher.search("kind:pdf modified:today", queryVector: nil)
        #expect(todayPDFs.map(\.path) == [taggedPDF.path])

        // Combined: size:>10mb budget
        let bigBudget = try searcher.search("size:>10mb budget", queryVector: nil)
        #expect(bigBudget.map(\.path) == [taggedPDF.path])

        // Combined: ext:md budget
        let mdBudget = try searcher.search("ext:md budget", queryVector: nil)
        #expect(mdBudget.map(\.path) == [smallMD.path])

        // Combined: named folder match + negated -draft
        let noDraft = try searcher.search("in:Invoices budget -draft", queryVector: nil)
        #expect(noDraft.map(\.path) == [taggedPDF.path])

        // Combined: absolute folder path match
        let absFolder = try searcher.search("in:\(invoices.path) kind:pdf", queryVector: nil)
        #expect(Set(absFolder.map(\.path)) == [taggedPDF.path, draftPDF.path])

        // Finder tag filter: tag:work
        let tagged = try searcher.search("tag:work", queryVector: nil)
        #expect(tagged.map(\.path) == [taggedPDF.path])

        let wrongTag = try searcher.search("tag:Personal", queryVector: nil)
        #expect(wrongTag.isEmpty)
    }
}
