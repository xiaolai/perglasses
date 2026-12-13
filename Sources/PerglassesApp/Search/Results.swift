import AppKit
import PerglassesCore
import PerglassesLauncher

/// One search result as the panel and the window show it: a file, the part of it that matched, and why.
struct ResultRow: Identifiable, Equatable {
    let id: String          // the file's path
    let url: URL
    let name: String
    let folder: String      // "~/Downloads/Screenshots"
    let kind: FileKind
    let segment: SegmentKind
    let segmentID: Int64
    let loc: Double?        // PDF page, seconds into audio or video, or a stretch of code's first line
    let locEnd: Double?
    /// Code: the line to open at (where the name is defined, or the first line with the query's words).
    let focus: Double?
    let excerpt: String?    // matched words are wrapped in « »
    let matchedMeaning: Bool
    let matchedWords: Bool
    let modified: Date
    let size: Int64
    let info: [String: String]
    /// The query's words (`Searcher.terms`): what the preview highlights on a page or in a passage.
    let terms: [String]

    init(_ hit: SearchHit, terms: [String] = [], id: String? = nil) {
        self.id = id ?? hit.path
        url = URL(fileURLWithPath: hit.path)
        name = url.lastPathComponent
        // Code says where it is in its repo: "billing/payments".
        if hit.kind == .code, let repo = hit.info["repo"], hit.path.hasPrefix(repo + "/") {
            let parent = (repo as NSString).deletingLastPathComponent
            folder = String(url.deletingLastPathComponent().path.dropFirst(parent.count + 1))
        } else {
            folder = tildePath(url.deletingLastPathComponent().path)
        }
        kind = hit.kind
        segment = hit.segment
        segmentID = hit.segmentID
        loc = hit.loc
        locEnd = hit.locEnd
        focus = hit.focus
        excerpt = hit.excerpt.flatMap { $0.isEmpty ? nil : $0 }
        matchedMeaning = (hit.z ?? 0) >= 2
        matchedWords = hit.keywordRank != nil
        modified = Date(timeIntervalSince1970: hit.modified)
        size = hit.size
        info = hit.info
        self.terms = terms
    }

    /// The file name shown left-to-right as Finder displays it.
    var title: String { name }

    /// Concise parent folder name for Spotlight-style result rows (full path lives in inspector & ⌘-held footer).
    var parentFolderName: String {
        let parentURL = url.deletingLastPathComponent()
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let parentPath = parentURL.standardizedFileURL.path
        if parentPath == homePath { return L10n.tr("Home") }
        let last = parentURL.lastPathComponent
        if last.isEmpty || last == "/" { return "Macintosh HD" }
        return last
    }

    /// The words keyword search found in the excerpt (marked « »), as they're written there.
    var foundWords: [String] {
        guard let excerpt else { return [] }
        var words: [String] = []
        var rest = excerpt[...]
        while let open = rest.firstIndex(of: "«"), let close = rest[open...].firstIndex(of: "»") {
            let word = String(rest[rest.index(after: open)..<close])
            if !word.isEmpty, !words.contains(word) { words.append(word) }
            rest = rest[rest.index(after: close)...]
        }
        return words
    }

    /// The page or moment that matched, as a badge: "p. 3", "0:06", "♪ 0:25" (a video's sound), "L12–40" (code).
    var place: String? {
        guard let loc else { return nil }
        switch segment {
        case .page, .pageImage: return "p. \(Int(loc))"
        case .frame: return Self.clock(loc)
        case .audio: return kind == .video ? "♪ \(Self.clock(loc))" : Self.clock(loc)
        case .lines: return Int(loc) == Int(locEnd ?? loc) ? "L\(Int(loc))" : "L\(Int(loc))–\(Int(locEnd ?? loc))"
        case .cells: return span
        default: return nil
        }
    }

    /// The lines (or a notebook's cells) of code that matched: "lines 12–40", "cell 3".
    var span: String? {
        guard let loc else { return nil }
        let (first, last) = (Int(loc), Int(locEnd ?? loc))
        switch segment {
        case .lines: return first == last ? L10n.fmt("line %lld", first) : L10n.fmt("lines %lld–%lld", first, last)
        case .cells: return first == last ? L10n.fmt("cell %lld", first) : L10n.fmt("cells %lld–%lld", first, last)
        default: return nil
        }
    }

    /// What the preview shows: the moment or the page that matched, else the file.
    var previewKey: String { "\(id)|\(loc.map { "\($0)" } ?? "")" }

    var duration: Double? { info["duration"].flatMap(Double.init) }
    var isSpotlight: Bool { info["source"] == "spotlight" }
    var displayKindTitle: String { info["spotlight_kind"] ?? kind.localizedTitle }
    var finderTags: String? { info["tags"].flatMap { $0.isEmpty ? nil : $0 } }

    /// Why it's here, in a few words: "Matches the picture", "Matches the frame at 0:06".
    var reason: String {
        if isSpotlight {
            return finderTags.map { L10n.fmt("Found via Spotlight · %@", $0) } ?? L10n.tr("Found via Spotlight")
        }
        guard matchedMeaning else { return matchedWords ? L10n.tr("Has your words") : L10n.tr("Matches its name") }
        let place = loc.map(Self.clock) ?? ""
        let page = loc.map { L10n.fmt("page %lld", Int($0)) } ?? L10n.tr("a page")
        switch segment {
        case .image: return kind == .screenshot ? L10n.tr("Matches what's on screen") : L10n.tr("Matches the picture")
        case .ocr: return L10n.tr("Matches the text in it")
        case .frame: return L10n.fmt("Matches the frame at %@", place)
        case .audio: return kind == .video ? L10n.fmt("Matches the sound at %@", place) : L10n.fmt("Matches what's heard at %@", place)
        case .page: return L10n.fmt("Matches the text on %@", page)
        case .pageImage: return L10n.fmt("Matches %@", page)
        case .chunk: return L10n.tr("Matches its text")
        case .name: return L10n.tr("Matches its name")
        case .lines, .cells: return L10n.fmt("Matches %@", span ?? L10n.tr("the code"))
        }
    }

    /// "Screenshot · Oct 1, 2026 · 1440 × 900 · 2.1 MB", "PDF · … · 463 pages, 120 read so far · 23 MB",
    /// "Python · 63 lines · Oct 1, 2026 · 2 KB"
    var details: String {
        if kind == .code {
            var parts = [CodeExtractor.language(of: url.path)]
            if let cells = info["cells"].flatMap(Int.init) {
                parts.append(cells == 1 ? L10n.tr("1 cell") : L10n.fmt("%@ cells", cells.formatted()))
            } else if let lines = info["lines"].flatMap(Int.init) {
                parts.append(lines == 1 ? L10n.tr("1 line") : L10n.fmt("%@ lines", lines.formatted()))
            }
            parts.append(modified.formatted(date: .abbreviated, time: .omitted))
            if size > 0 { parts.append(bytes(size)) }
            return parts.joined(separator: " · ")
        }
        var parts = [displayKindTitle, modified.formatted(date: .abbreviated, time: .omitted)]
        if let width = info["width"], let height = info["height"] { parts.append("\(width) × \(height)") }
        // A long file still being read (`Indexer.finishLongFiles`): what isn't read yet can't match.
        let readTo = info["read_to"].flatMap(Int.init)
        if let pages = info["pages"].flatMap(Int.init) {
            let pageText = pages == 1 ? L10n.tr("1 page") : L10n.fmt("%@ pages", pages.formatted())
            parts.append(readTo.map { L10n.fmt("%@, %@ read so far", pageText, $0.formatted()) } ?? pageText)
        } else if readTo != nil {
            parts.append(L10n.tr("partly read so far"))
        }
        if let duration { parts.append(Self.clock(duration)) }
        if size > 0 { parts.append(bytes(size)) }
        if let finderTags { parts.append(finderTags) }
        return parts.joined(separator: " · ")
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct ResultGroup: Identifiable, Equatable {
    let kind: ResultGroupKind
    let rows: [ResultRow]
    /// Strong results of this kind, shown or not (the panel shows a few).
    var total: Int
    var id: ResultGroupKind { kind }
}

/// Search results the way they're shown: the strong ones grouped by kind (the best hit's group first, as many rows per
/// group as there's room for), and the weaker ones (below half the top score) folded underneath.
struct ResultSet: Equatable {
    var groups: [ResultGroup] = []
    /// The strong ones in score order (the window's grid; the panel shows `groups`).
    var ranked: [ResultRow] = []
    var weaker: [ResultRow] = []

    static let empty = ResultSet()

    init() {}

    init(_ hits: [SearchHit], query: String = "", rowsPerGroup: Int = .max) {
        let strong = Searcher.strongCount(hits)
        let terms = Searcher.terms(query)
        var order: [ResultGroupKind] = []
        var byGroup: [ResultGroupKind: [ResultRow]] = [:]
        ranked = hits.prefix(strong).map { ResultRow($0, terms: terms) }
        for row in ranked {
            let group = ResultGroupKind(row.kind)
            if byGroup[group] == nil { order.append(group) }
            byGroup[group, default: []].append(row)
        }
        groups = order.map {
            ResultGroup(kind: $0, rows: Array(byGroup[$0]!.prefix(rowsPerGroup)), total: byGroup[$0]!.count)
        }
        weaker = hits.dropFirst(strong).map { ResultRow($0, terms: terms) }
    }

    var strongRows: [ResultRow] { groups.flatMap(\.rows) }
    var isEmpty: Bool { groups.isEmpty && weaker.isEmpty }
    var count: Int { strongRows.count + weaker.count }
}

extension FileKind {
    var title: String {
        switch self {
        case .screenshot: "Screenshot"
        case .image: "Image"
        case .pdf: "PDF"
        case .doc: "Document"
        case .audio: "Audio"
        case .video: "Video"
        case .code: "Code"
        }
    }

    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .doc: "doc.text"
        case .audio: "waveform"
        case .video: "film"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }
}
