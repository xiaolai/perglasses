import Foundation

/// Structured file-kind filter parsed from Spotlight-style `kind:` queries.
public enum MetadataKindFilter: String, CaseIterable, Hashable, Sendable {
    case pdf
    case image
    case screenshot
    case video
    case audio
    case doc
    case folder
    case app
    case archive
    case spreadsheet
    case presentation
    case code
    case aiFolder

    private static let aliasMap: [String: MetadataKindFilter] = {
        let pairs: [(MetadataKindFilter, [String])] = [
            (.pdf, ["pdf", "pdfs"]),
            (.image, ["image", "images", "img", "photo", "photos", "pic", "pics", "picture", "pictures",
                      "图片", "照片", "图像", "画像", "写真", "사진", "이미지"]),
            (.screenshot, ["screenshot", "screenshots", "screen", "screencap",
                           "截图", "截屏", "スクショ", "スクリーンショット", "스크린샷"]),
            (.video, ["video", "videos", "movie", "movies", "film", "clip", "clips",
                      "视频", "影片", "動画", "동영상"]),
            (.audio, ["audio", "music", "sound", "song", "songs", "podcast", "voice", "recording",
                      "音频", "音乐", "录音", "音声", "音楽", "오디오", "음악"]),
            (.doc, ["doc", "docs", "document", "documents", "text", "note", "notes", "word", "pages",
                    "文档", "文件", "文稿", "文書", "문서"]),
            (.folder, ["folder", "folders", "dir", "dirs", "directory", "directories",
                       "文件夹", "目录", "フォルダ", "폴더"]),
            (.app, ["app", "apps", "application", "applications", "program",
                    "应用", "程序", "アプリ", "앱"]),
            (.archive, ["archive", "archives", "zip", "compressed", "dmg",
                        "压缩包", "压缩", "アーカイブ", "압축"]),
            (.spreadsheet, ["spreadsheet", "spreadsheets", "sheet", "sheets", "excel", "numbers", "csv",
                            "表格", "电子表格", "スプレッドシート", "스프레드시트"]),
            (.presentation, ["presentation", "presentations", "slide", "slides", "deck", "keynote", "ppt", "powerpoint",
                             "演示", "演示文稿", "幻灯片", "プレゼン", "프레젠테이션"]),
            (.code, ["code", "source", "script", "scripts", "src",
                     "代码", "源码", "源代码", "コード", "코드"]),
            (.aiFolder, ["aifolder", "aifolders", "smartfolder", "smartfolders",
                         "智能文件夹", "ai文件夹"]),
        ]
        var map: [String: MetadataKindFilter] = [:]
        for (kind, aliases) in pairs {
            for alias in aliases {
                map[MultilingualSearchNormalizer.fold(alias)] = kind
            }
        }
        return map
    }()

    /// Maps a `kind:` value (ASCII or multilingual alias) to a canonical `MetadataKindFilter`.
    public static func parse(_ raw: String) -> MetadataKindFilter? {
        let key = MultilingualSearchNormalizer.fold(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        return aliasMap[key]
    }

    /// The local SQLite `FileKind` values that can satisfy this filter (nil if no local SQLite `FileKind` can match).
    public var matchingLocalFileKinds: Set<FileKind> {
        switch self {
        case .pdf: return [.pdf]
        case .image: return [.image, .screenshot]
        case .screenshot: return [.screenshot]
        case .video: return [.video]
        case .audio: return [.audio]
        case .doc: return [.doc]
        case .spreadsheet: return [.doc]
        case .presentation: return [.doc]
        case .code: return [.code]
        case .folder, .app, .archive, .aiFolder: return []
        }
    }

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "svg", "avif", "raw", "dng", "cr2", "nef", "ico", "icns",
    ]
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mts", "m2ts", "3gp",
    ]
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aiff", "aif", "flac", "ogg", "opus", "aac", "wma", "caf",
    ]
    static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso", "cpio", "zst",
    ]
    static let spreadsheetExtensions: Set<String> = [
        "xlsx", "xls", "xlsm", "numbers", "csv", "tsv", "ods",
    ]
    static let presentationExtensions: Set<String> = [
        "pptx", "ppt", "pptm", "key", "odp",
    ]
    static let docExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "typ", "rtf", "rtfd", "doc", "docx", "pages", "odt", "html", "htm", "epub", "org", "rst",
    ]

    /// Evaluates whether a file at `path` (with optional indexed `FileKind` and directory flag) matches this kind filter.
    public func matches(path: String, fileKind: FileKind?, isDirectory: Bool? = nil) -> Bool {
        let nsPath = path as NSString
        let name = nsPath.lastPathComponent
        let ext = nsPath.pathExtension.lowercased()
        switch self {
        case .pdf:
            return fileKind == .pdf || ext == "pdf"
        case .image:
            return fileKind == .image || fileKind == .screenshot || Self.imageExtensions.contains(ext)
        case .screenshot:
            if fileKind == .screenshot { return true }
            guard Self.imageExtensions.contains(ext) else { return false }
            return Rules.isScreenshot(URL(fileURLWithPath: path))
        case .video:
            return fileKind == .video || Self.videoExtensions.contains(ext)
        case .audio:
            return fileKind == .audio || Self.audioExtensions.contains(ext)
        case .doc:
            if Self.spreadsheetExtensions.contains(ext) || Self.presentationExtensions.contains(ext) {
                return false
            }
            return fileKind == .doc || Self.docExtensions.contains(ext)
        case .folder:
            if ext == "app" { return false }
            if let isDirectory { return isDirectory }
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
        case .app:
            return ext == "app"
        case .archive:
            return Self.archiveExtensions.contains(ext)
        case .spreadsheet:
            return Self.spreadsheetExtensions.contains(ext)
        case .presentation:
            return Self.presentationExtensions.contains(ext)
        case .code:
            return fileKind == .code
                || Rules.sourceExtensions.contains(ext)
                || Rules.codeFileNames.contains(name)
                || name.hasPrefix("Dockerfile")
        case .aiFolder:
            return false
        }
    }
}

/// Inclusive/exclusive timestamp bounds (seconds since 1970) parsed from `modified:` / `date:`.
public struct DateFilterRange: Equatable, Sendable {
    public let start: TimeInterval?
    public let end: TimeInterval?
    public let startInclusive: Bool
    public let endInclusive: Bool

    public init(start: TimeInterval?, end: TimeInterval?, startInclusive: Bool = true, endInclusive: Bool = false) {
        self.start = start
        self.end = end
        self.startInclusive = startInclusive
        self.endInclusive = endInclusive
    }

    public func matches(_ timestamp: TimeInterval) -> Bool {
        if let start {
            if startInclusive {
                if timestamp < start { return false }
            } else {
                if timestamp <= start { return false }
            }
        }
        if let end {
            if endInclusive {
                if timestamp > end { return false }
            } else {
                if timestamp >= end { return false }
            }
        }
        return true
    }
}

/// Inclusive/exclusive byte-size bounds parsed from `size:`.
public struct SizeFilterRange: Equatable, Sendable {
    public let minBytes: Int64?
    public let maxBytes: Int64?
    public let minInclusive: Bool
    public let maxInclusive: Bool

    public init(minBytes: Int64?, maxBytes: Int64?, minInclusive: Bool = true, maxInclusive: Bool = true) {
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.minInclusive = minInclusive
        self.maxInclusive = maxInclusive
    }

    public func matches(_ bytes: Int64) -> Bool {
        if let minBytes {
            if minInclusive {
                if bytes < minBytes { return false }
            } else {
                if bytes <= minBytes { return false }
            }
        }
        if let maxBytes {
            if maxInclusive {
                if bytes > maxBytes { return false }
            } else {
                if bytes >= maxBytes { return false }
            }
        }
        return true
    }
}

/// Folder constraint parsed from `in:<folder>` or `in:@<ai-folder>`.
public enum FolderFilter: Equatable, Sendable {
    /// One or more absolute standardized directory roots (e.g. `~/Downloads`, or macOS Applications roots).
    case paths([String])
    /// Case- and diacritic-insensitive directory name or path fragment match (e.g. `in:Invoices`).
    case named(String)
    /// Saved AI Folder reference parsed from `in:@<name>` or `folder:@<name>`.
    case aiFolder(id: String?, name: String)

    /// Concrete directory paths usable as `MDQuery` search scopes when this filter targets absolute paths.
    public var searchScopePaths: [String]? {
        if case let .paths(list) = self { return list }
        return nil
    }

    public func matches(path: String) -> Bool {
        switch self {
        case let .paths(roots):
            let stdPath = Self.standardize(path)
            let realPath = FolderSelection.realPath(path)
            return roots.contains { root in
                let stdRoot = Self.standardize(root)
                let realRoot = FolderSelection.realPath(root)
                return Self.isInside(stdPath, stdRoot)
                    || Self.isInside(realPath, realRoot)
                    || Self.isInside(stdPath, realRoot)
                    || Self.isInside(realPath, stdRoot)
            }
        case let .named(fragment):
            let needle = MultilingualSearchNormalizer.fold(fragment)
            guard !needle.isEmpty else { return true }
            let parent = (path as NSString).deletingLastPathComponent
            let components = parent.split(separator: "/")
            for component in components {
                let folded = MultilingualSearchNormalizer.fold(String(component))
                if folded == needle || folded.contains(needle) { return true }
            }
            return false
        case .aiFolder:
            // AI Folder membership is enforced via `AIFolder` resolution in `Searcher` / `ObserveService`.
            return true
        }
    }

    private static func standardize(_ path: String) -> String {
        var std = (path as NSString).standardizingPath
        let firmlinkPrefix = "/System/Volumes/Data/"
        if std.hasPrefix(firmlinkPrefix) {
            std = "/" + std.dropFirst(firmlinkPrefix.count)
        }
        return std.count > 1 && std.hasSuffix("/") ? String(std.dropLast()) : std
    }

    private static func isInside(_ path: String, _ root: String) -> Bool {
        guard !root.isEmpty else { return false }
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }
}

/// Structured filters extracted from a user search query.
public struct QueryFilters: Equatable, Sendable {
    public var kinds: Set<MetadataKindFilter> = []
    public var extensions: Set<String> = []
    public var folders: [FolderFilter] = []
    public var modified: [DateFilterRange] = []
    public var sizes: [SizeFilterRange] = []
    public var tags: [String] = []
    public var exactPhrases: [String] = []
    public var excludedTerms: [String] = []

    public init(
        kinds: Set<MetadataKindFilter> = [],
        extensions: Set<String> = [],
        folders: [FolderFilter] = [],
        modified: [DateFilterRange] = [],
        sizes: [SizeFilterRange] = [],
        tags: [String] = [],
        exactPhrases: [String] = [],
        excludedTerms: [String] = []
    ) {
        self.kinds = kinds
        self.extensions = extensions
        self.folders = folders
        self.modified = modified
        self.sizes = sizes
        self.tags = tags
        self.exactPhrases = exactPhrases
        self.excludedTerms = excludedTerms
    }

    public var isEmpty: Bool {
        kinds.isEmpty && extensions.isEmpty && folders.isEmpty && modified.isEmpty
            && sizes.isEmpty && tags.isEmpty && exactPhrases.isEmpty && excludedTerms.isEmpty
    }

    /// True when at least one Spotlight metadata operator (`kind:`, `ext:`, `in:`, `modified:`/`date:`, `size:`, `tag:`) is active.
    public var hasMetadataFilters: Bool {
        !kinds.isEmpty || !extensions.isEmpty || !folders.isEmpty
            || !modified.isEmpty || !sizes.isEmpty || !tags.isEmpty
    }

    /// Checks whether a candidate file matches all active metadata filters (and optional Finder tags / exclusion text).
    public func matches(
        path: String,
        fileKind: FileKind?,
        modified mtime: TimeInterval,
        size: Int64,
        isDirectory: Bool? = nil,
        fileTags: [String]? = nil,
        tagsProvider: ((String) -> [String])? = nil,
        textForExclusion: String? = nil
    ) -> Bool {
        if !kinds.isEmpty {
            let matchedKind = kinds.contains { $0.matches(path: path, fileKind: fileKind, isDirectory: isDirectory) }
            if !matchedKind { return false }
        }
        if !extensions.isEmpty {
            let ext = (path as NSString).pathExtension.lowercased()
            if !extensions.contains(ext) { return false }
        }
        for folder in folders where !folder.matches(path: path) {
            return false
        }
        for range in modified where !range.matches(mtime) {
            return false
        }
        for range in sizes where !range.matches(size) {
            return false
        }
        if !tags.isEmpty {
            let actual = fileTags ?? tagsProvider?(path) ?? FinderTags.tags(atPath: path)
            let foldedActual = actual.map { MultilingualSearchNormalizer.fold($0) }
            for required in tags {
                let needle = MultilingualSearchNormalizer.fold(required)
                guard foldedActual.contains(where: { $0 == needle || $0.contains(needle) }) else {
                    return false
                }
            }
        }
        if !excludedTerms.isEmpty {
            let haystack = MultilingualSearchNormalizer.fold(
                ((path as NSString).lastPathComponent) + " " + (textForExclusion ?? "")
            )
            for excluded in excludedTerms {
                let needle = MultilingualSearchNormalizer.fold(excluded)
                if !needle.isEmpty, haystack.contains(needle) { return false }
            }
        }
        return true
    }
}

/// Result of parsing a raw search query into free-text terms and structured Spotlight metadata filters.
public struct ParsedSearchQuery: Equatable, Sendable {
    public let raw: String
    public let freeText: String
    public let filters: QueryFilters

    public var hasFilters: Bool { !filters.isEmpty }
    public var hasMetadataFilters: Bool { filters.hasMetadataFilters }
    public var isFilterOnly: Bool {
        freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && filters.hasMetadataFilters
    }

    public init(raw: String, freeText: String, filters: QueryFilters) {
        self.raw = raw
        self.freeText = freeText
        self.filters = filters
    }
}

/// Reads macOS Finder user tags (`kMDItemUserTags`) for a file URL.
public enum FinderTags {
    public static func tags(atPath path: String) -> [String] {
        let url = URL(fileURLWithPath: path)
        return (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }
}

/// Parses Spotlight-style structured filters (`kind:`, `ext:`, `in:`, `modified:`/`date:`, `size:`, `tag:`,
/// exact `"phrases"`, and negated `-terms`) alongside multilingual free text without interfering with
/// `code:`, `sem:`, `clip:`, URLs, or calculator expressions.
public enum QueryFilterParser {
    private static let operatorKeys: Set<String> = [
        "kind", "类型",
        "ext", "extension",
        "in", "folder",
        "modified", "date", "mtime",
        "size",
        "tag", "tags", "标签",
    ]

    public static func parse(
        _ raw: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ParsedSearchQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedSearchQuery(raw: raw, freeText: "", filters: QueryFilters())
        }

        let tokens = tokenize(trimmed)
        var filters = QueryFilters()
        var freeParts: [String] = []

        for token in tokens {
            switch token {
            case let .quoted(phrase, negated):
                let cleaned = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                if negated {
                    filters.excludedTerms.append(cleaned)
                } else {
                    filters.exactPhrases.append(cleaned)
                    freeParts.append(cleaned)
                }

            case let .word(word):
                if parseOperatorToken(word, into: &filters, now: now, calendar: calendar, homeDirectory: homeDirectory) {
                    continue
                }
                if word.hasPrefix("-"), word.count > 1 {
                    let rest = String(word.dropFirst())
                    // Preserve negative numbers (e.g. "-5", "-3.14") for Calculator and numeric searches.
                    if let first = rest.first, first.isLetter || first == "_" || MultilingualSearchNormalizer.containsHanOrKana(rest) || MultilingualSearchNormalizer.containsHangul(rest) {
                        filters.excludedTerms.append(rest)
                        continue
                    }
                }
                freeParts.append(word)
            }
        }

        return ParsedSearchQuery(
            raw: raw,
            freeText: freeParts.joined(separator: " "),
            filters: filters
        )
    }

    // MARK: - Tokenization

    private enum Token {
        case word(String)
        case quoted(String, negated: Bool)
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        var i = input.startIndex
        let end = input.endIndex

        while i < end {
            while i < end, input[i].isWhitespace { i = input.index(after: i) }
            guard i < end else { break }

            // Negated quoted phrase: -"foo bar"
            if input[i] == "-" {
                let next = input.index(after: i)
                if next < end, isQuote(input[next]) {
                    let quoteChar = input[next]
                    let (content, after) = readQuoted(input, from: input.index(after: next), closing: closingQuote(for: quoteChar))
                    tokens.append(.quoted(content, negated: true))
                    i = after
                    continue
                }
            }

            // Quoted phrase: "foo bar"
            if isQuote(input[i]) {
                let quoteChar = input[i]
                let (content, after) = readQuoted(input, from: input.index(after: i), closing: closingQuote(for: quoteChar))
                tokens.append(.quoted(content, negated: false))
                i = after
                continue
            }

            // Word or operator:"quoted value"
            var buffer = ""
            while i < end, !input[i].isWhitespace {
                let ch = input[i]
                if isQuote(ch) {
                    let (content, after) = readQuoted(input, from: input.index(after: i), closing: closingQuote(for: ch))
                    buffer.append(content)
                    i = after
                } else {
                    buffer.append(ch)
                    i = input.index(after: i)
                }
            }
            if !buffer.isEmpty {
                tokens.append(.word(buffer))
            }
        }

        return tokens
    }

    private static func isQuote(_ ch: Character) -> Bool {
        ch == "\"" || ch == "“" || ch == "”"
    }

    private static func closingQuote(for open: Character) -> Set<Character> {
        open == "“" ? ["”", "\""] : ["\"", "”"]
    }

    private static func readQuoted(_ input: String, from start: String.Index, closing: Set<Character>) -> (String, String.Index) {
        var out = ""
        var i = start
        while i < input.endIndex {
            let ch = input[i]
            if ch == "\\" {
                let next = input.index(after: i)
                if next < input.endIndex {
                    out.append(input[next])
                    i = input.index(after: next)
                    continue
                }
            }
            if closing.contains(ch) {
                return (out, input.index(after: i))
            }
            out.append(ch)
            i = input.index(after: i)
        }
        return (out, i)
    }

    // MARK: - Operator Parsing

    private static func parseOperatorToken(
        _ token: String,
        into filters: inout QueryFilters,
        now: Date,
        calendar: Calendar,
        homeDirectory: String
    ) -> Bool {
        // Never treat URLs (http://, https://, file://, mailto:, etc.) as metadata filters.
        guard let colonIdx = token.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let rawKey = String(token[..<colonIdx]).lowercased()
        let rawValue = String(token[token.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard operatorKeys.contains(rawKey), !rawValue.isEmpty else { return false }

        switch rawKey {
        case "kind", "类型":
            let parts = rawValue.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard !parts.isEmpty else { return false }
            var parsed: [MetadataKindFilter] = []
            for part in parts {
                guard let kind = MetadataKindFilter.parse(part) else { return false }
                parsed.append(kind)
            }
            filters.kinds.formUnion(parsed)
            return true

        case "ext", "extension":
            let parts = rawValue.split(separator: ",").map {
                String($0).trimmingCharacters(in: .whitespaces)
                    .drop(while: { $0 == "*" || $0 == "." })
                    .lowercased()
            }
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "_" || $0 == "-" }) }) else {
                return false
            }
            filters.extensions.formUnion(parts)
            return true

        case "in", "folder":
            guard let folder = parseFolder(rawValue, homeDirectory: homeDirectory) else { return false }
            filters.folders.append(folder)
            return true

        case "modified", "date", "mtime":
            guard let range = parseDateRange(rawValue, now: now, calendar: calendar) else { return false }
            filters.modified.append(range)
            return true

        case "size":
            guard let range = parseSizeRange(rawValue) else { return false }
            filters.sizes.append(range)
            return true

        case "tag", "tags", "标签":
            let parts = rawValue.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !parts.isEmpty else { return false }
            filters.tags.append(contentsOf: parts)
            return true

        default:
            return false
        }
    }

    // MARK: - Folder Resolution

    private static func parseFolder(_ raw: String, homeDirectory: String) -> FolderFilter? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory

        if cleaned.hasPrefix("@") {
            let aiName = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !aiName.isEmpty else { return nil }
            return .aiFolder(id: nil, name: aiName)
        }
        if cleaned == "~" {
            return .paths([home])
        }
        if cleaned.hasPrefix("~/") {
            let expanded = home + "/" + cleaned.dropFirst(2)
            return .paths([(expanded as NSString).standardizingPath])
        }
        if cleaned.hasPrefix("/") {
            return .paths([(cleaned as NSString).standardizingPath])
        }

        let key = MultilingualSearchNormalizer.fold(cleaned)
        switch key {
        case "downloads", "download", "dl", "下载":
            return .paths(["\(home)/Downloads"])
        case "desktop", "桌面":
            return .paths(["\(home)/Desktop"])
        case "documents", "document", "docs", "文稿", "文档":
            return .paths(["\(home)/Documents"])
        case "pictures", "picture", "photos", "图片":
            return .paths(["\(home)/Pictures"])
        case "movies", "movie", "videos", "影片", "视频":
            return .paths(["\(home)/Movies"])
        case "music", "音乐":
            return .paths(["\(home)/Music"])
        case "applications", "application", "apps", "app", "应用", "应用程序":
            return .paths(["/Applications", "/System/Applications", "\(home)/Applications"])
        case "home", "主目录":
            return .paths([home])
        case "icloud", "iclouddrive":
            return .paths(["\(home)/Library/Mobile Documents"])
        default:
            return .named(cleaned)
        }
    }

    // MARK: - Date Parsing

    private static func parseDateRange(_ raw: String, now: Date, calendar: Calendar) -> DateFilterRange? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // Range syntax: YYYY-MM-DD..YYYY-MM-DD
        if let dots = cleaned.range(of: "..") {
            let left = String(cleaned[..<dots.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(cleaned[dots.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty,
                  let startDay = parseCalendarSpan(left, calendar: calendar),
                  let endDay = parseCalendarSpan(right, calendar: calendar) else {
                return nil
            }
            return DateFilterRange(start: startDay.start, end: endDay.end, startInclusive: true, endInclusive: false)
        }

        // Comparison prefix: >=, <=, >, <
        var op: String?
        var body = cleaned
        for prefix in [">=", "<=", ">", "<"] where cleaned.hasPrefix(prefix) {
            op = prefix
            body = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }

        if let op {
            guard let span = parseCalendarSpan(body, calendar: calendar) else { return nil }
            switch op {
            case ">":
                // `date:>2026-01-01` means strictly after that calendar day (or timestamp >= end of that day).
                return DateFilterRange(start: span.end, end: nil, startInclusive: true, endInclusive: false)
            case ">=":
                return DateFilterRange(start: span.start, end: nil, startInclusive: true, endInclusive: false)
            case "<":
                return DateFilterRange(start: nil, end: span.start, startInclusive: true, endInclusive: false)
            case "<=":
                return DateFilterRange(start: nil, end: span.end, startInclusive: true, endInclusive: false)
            default:
                return nil
            }
        }

        // Relative presets
        let key = MultilingualSearchNormalizer.fold(cleaned)
        let startOfToday = calendar.startOfDay(for: now)
        switch key {
        case "today", "今天", "今日":
            let end = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86_400)
            return DateFilterRange(start: startOfToday.timeIntervalSince1970, end: end.timeIntervalSince1970, startInclusive: true, endInclusive: false)
        case "yesterday", "昨天", "昨日":
            let start = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday.addingTimeInterval(-86_400)
            return DateFilterRange(start: start.timeIntervalSince1970, end: startOfToday.timeIntervalSince1970, startInclusive: true, endInclusive: false)
        case "week", "thisweek", "7d", "本周", "一周":
            let start = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? now.addingTimeInterval(-7 * 86_400)
            return DateFilterRange(start: start.timeIntervalSince1970, end: nil, startInclusive: true, endInclusive: false)
        case "month", "thismonth", "30d", "本月", "一月":
            let start = calendar.date(byAdding: .day, value: -30, to: startOfToday) ?? now.addingTimeInterval(-30 * 86_400)
            return DateFilterRange(start: start.timeIntervalSince1970, end: nil, startInclusive: true, endInclusive: false)
        case "year", "thisyear", "365d", "今年", "一年":
            let start = calendar.date(byAdding: .year, value: -1, to: startOfToday) ?? now.addingTimeInterval(-365 * 86_400)
            return DateFilterRange(start: start.timeIntervalSince1970, end: nil, startInclusive: true, endInclusive: false)
        default:
            break
        }

        // Compact relative durations: 24h, 3d, 2w, 6m, 2y
        if let durationStart = parseRelativeDuration(key, now: now, calendar: calendar) {
            return DateFilterRange(start: durationStart.timeIntervalSince1970, end: nil, startInclusive: true, endInclusive: false)
        }

        // Exact calendar day / month / year
        if let span = parseCalendarSpan(cleaned, calendar: calendar) {
            return DateFilterRange(start: span.start, end: span.end, startInclusive: true, endInclusive: false)
        }
        return nil
    }

    private static func parseRelativeDuration(_ key: String, now: Date, calendar: Calendar) -> Date? {
        guard key.count >= 2, let unit = key.last, let value = Int(key.dropLast()), value > 0, value <= 3650 else {
            return nil
        }
        switch unit {
        case "h": return calendar.date(byAdding: .hour, value: -value, to: now)
        case "d": return calendar.date(byAdding: .day, value: -value, to: calendar.startOfDay(for: now))
        case "w": return calendar.date(byAdding: .day, value: -(value * 7), to: calendar.startOfDay(for: now))
        case "m": return calendar.date(byAdding: .month, value: -value, to: calendar.startOfDay(for: now))
        case "y": return calendar.date(byAdding: .year, value: -value, to: calendar.startOfDay(for: now))
        default: return nil
        }
    }

    private static func parseCalendarSpan(_ text: String, calendar: Calendar) -> (start: TimeInterval, end: TimeInterval)? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count) else { return nil }
        guard parts[0].count == 4, let year = Int(parts[0]), (1970...2999).contains(year) else { return nil }

        if parts.count == 1 {
            guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = calendar.date(byAdding: .year, value: 1, to: start) else { return nil }
            return (start.timeIntervalSince1970, end.timeIntervalSince1970)
        }

        guard (1...2).contains(parts[1].count), let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        if parts.count == 2 {
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
            return (start.timeIntervalSince1970, end.timeIntervalSince1970)
        }

        guard (1...2).contains(parts[2].count), let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        var comps = DateComponents(year: year, month: month, day: day)
        comps.calendar = calendar
        guard comps.isValidDate(in: calendar),
              let start = calendar.date(from: comps),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    // MARK: - Size Parsing

    private static func parseSizeRange(_ raw: String) -> SizeFilterRange? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }

        // Range syntax: 1mb..10mb
        if let dots = cleaned.range(of: "..") {
            let left = String(cleaned[..<dots.lowerBound])
            let right = String(cleaned[dots.upperBound...])
            guard let minB = parseByteCount(left), let maxB = parseByteCount(right), minB <= maxB else { return nil }
            return SizeFilterRange(minBytes: minB, maxBytes: maxB, minInclusive: true, maxInclusive: true)
        }

        for (prefix, builder) in [
            (">=", { (b: Int64) in SizeFilterRange(minBytes: b, maxBytes: nil, minInclusive: true, maxInclusive: true) }),
            ("<=", { (b: Int64) in SizeFilterRange(minBytes: nil, maxBytes: b, minInclusive: true, maxInclusive: true) }),
            (">", { (b: Int64) in SizeFilterRange(minBytes: b, maxBytes: nil, minInclusive: false, maxInclusive: true) }),
            ("<", { (b: Int64) in SizeFilterRange(minBytes: nil, maxBytes: b, minInclusive: true, maxInclusive: false) }),
            ("=", { (b: Int64) in SizeFilterRange(minBytes: b, maxBytes: b, minInclusive: true, maxInclusive: true) }),
        ] where cleaned.hasPrefix(prefix) {
            let rest = String(cleaned.dropFirst(prefix.count))
            guard let bytes = parseByteCount(rest) else { return nil }
            return builder(bytes)
        }

        // Bare size (e.g. `size:10mb`) defaults to >= 10mb.
        guard let bytes = parseByteCount(cleaned) else { return nil }
        return SizeFilterRange(minBytes: bytes, maxBytes: nil, minInclusive: true, maxInclusive: true)
    }

    /// Parses byte counts using macOS decimal SI units (`kb`/`mb`/`gb`/`tb`) and IEC binary units (`kib`/`mib`/`gib`/`tib`).
    public static func parseByteCount(_ raw: String) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }

        var numPart = ""
        var unitPart = ""
        var seenDot = false
        for ch in s {
            if unitPart.isEmpty && (ch.isNumber || (ch == "." && !seenDot)) {
                if ch == "." { seenDot = true }
                numPart.append(ch)
            } else {
                unitPart.append(ch)
            }
        }
        guard !numPart.isEmpty, let value = Double(numPart), value.isFinite, value >= 0 else { return nil }

        let multiplier: Double
        switch unitPart {
        case "", "b", "byte", "bytes": multiplier = 1
        case "k", "kb": multiplier = 1_000
        case "m", "mb": multiplier = 1_000_000
        case "g", "gb": multiplier = 1_000_000_000
        case "t", "tb": multiplier = 1_000_000_000_000
        case "kib": multiplier = 1_024
        case "mib": multiplier = 1_048_576
        case "gib": multiplier = 1_073_741_824
        case "tib": multiplier = 1_099_511_627_776
        default: return nil
        }

        let product = value * multiplier
        guard product.isFinite, product <= Double(Int64.max) else { return nil }
        return Int64(product.rounded())
    }
}
