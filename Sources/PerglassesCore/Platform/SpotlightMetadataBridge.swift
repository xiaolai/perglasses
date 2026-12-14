#if canImport(AppKit)
import AppKit
#endif
import CoreServices
import Foundation

/// Async whole-Mac Spotlight (`MDQuery`) bridge with structured metadata predicate generation,
/// privacy/noise exclusion, strict timeout & cancellation, and canonical-path deduplication.
public enum SpotlightMetadataBridge {
    /// Dedicated serial queue for `MDQuery` callbacks and safe lifecycle teardown.
    private static let queryQueue = DispatchQueue(label: "Perglasses.mdquery", qos: .userInitiated)

    /// Finder user tags Spotlight metadata key (indexed by mds as `kMDItemUserTags`).
    private static let userTagsAttributeKey = "kMDItemUserTags"

    /// Prefetched attributes requested directly from `mds` to avoid per-item IPC overhead.
    private static var valueAttributes: [CFString] {
        [
            kMDItemPath,
            kMDItemFSName,
            kMDItemDisplayName,
            kMDItemContentType,
            kMDItemContentTypeTree,
            kMDItemFSContentChangeDate,
            kMDItemContentModificationDate,
            kMDItemFSSize,
            userTagsAttributeKey as CFString,
        ]
    }

    private static let noiseDirNames: Set<String> = [
        "node_modules", "bower_components", "venv", "site-packages", "__pycache__",
        "DerivedData", "Pods", "Carthage", "build.noindex",
    ]

    private static let opaqueBundleExtensions: Set<String> = [
        "app", "framework", "bundle", "kext", "xpc", "appex", "plugin",
        "photoslibrary", "xcodeproj", "xcworkspace", "playground", "rtfd",
    ]

    private static let systemNoisePrefixes: [String] = [
        "/System/Library/",
        "/System/Volumes/Preboot/",
        "/System/Volumes/VM/",
        "/System/Volumes/Update/",
        "/Library/Caches/",
        "/Library/Logs/",
        "/Library/Frameworks/",
        "/Library/PrivateFrameworks/",
        "/Library/Developer/",
        "/Library/Application Support/",
        "/usr/",
        "/bin/",
        "/sbin/",
        "/var/",
        "/private/var/",
        "/private/tmp/",
        "/dev/",
        "/etc/",
    ]

    // MARK: - Async Whole-Mac Search

    /// Queries macOS Spotlight metadata asynchronously with strict timeout and Swift `Task` cancellation.
    /// Never blocks the caller or main thread.
    public static func search(
        query rawQuery: String,
        scopeKinds: Set<FileKind>? = nil,
        excludedFolders: [String] = [],
        excludedExtensions: Set<String> = [],
        limit: Int = 30,
        timeoutMs: Int = 250,
        now: Date = Date(),
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) async -> [SearchHit] {
        guard limit > 0 else { return [] }
        let parsed = QueryFilterParser.parse(rawQuery, now: now, homeDirectory: homeDirectory)
        guard let predicate = buildQueryString(for: parsed, scopeKinds: scopeKinds) else { return [] }
        let scopes = searchScopes(for: parsed, homeDirectory: homeDirectory)
        let maxRawResults = max(limit * 4, 80)

        let rawHits = await executeMDQuery(
            queryString: predicate,
            scopes: scopes,
            sortByModified: parsed.isFilterOnly,
            maxCount: maxRawResults,
            timeoutMs: max(30, timeoutMs)
        )
        guard !Task.isCancelled else { return [] }

        return filterAndScore(
            rawHits,
            parsed: parsed,
            scopeKinds: scopeKinds,
            homeDirectory: homeDirectory,
            excludedFolders: excludedFolders,
            excludedExtensions: excludedExtensions,
            limit: limit
        )
    }

    // MARK: - Predicate Generation

    /// Builds a CoreServices `MDQuery` predicate string for a parsed query and optional scope kinds.
    public static func buildQueryString(
        for parsed: ParsedSearchQuery,
        scopeKinds: Set<FileKind>? = nil
    ) -> String? {
        var clauses: [String] = []

        // 1. Exact quoted phrases
        for phrase in parsed.filters.exactPhrases {
            let escaped = escapeLiteral(phrase)
            guard !escaped.isEmpty else { continue }
            clauses.append(phraseMatchClause(escaped))
        }

        // 2. Remaining free-text terms (excluding words already covered by exactPhrases verbatim)
        let freeWords = freeTextWords(from: parsed)
        for word in freeWords {
            let escaped = escapeLiteral(word)
            guard !escaped.isEmpty else { continue }
            let isSpaceFree = MultilingualSearchNormalizer.containsSpaceFreeScript(word)
            clauses.append(wordMatchClause(escaped, spaceFree: isSpaceFree))
        }

        // 3. Negated -terms
        for excluded in parsed.filters.excludedTerms {
            let escaped = escapeLiteral(excluded)
            guard !escaped.isEmpty else { continue }
            clauses.append("((kMDItemDisplayName != \"*\(escaped)*\"cd) && (kMDItemFSName != \"*\(escaped)*\"cd))")
        }

        // 4. `kind:` filter clauses
        if !parsed.filters.kinds.isEmpty {
            let kindClauses = parsed.filters.kinds
                .sorted { $0.rawValue < $1.rawValue }
                .map(kindPredicate(for:))
            clauses.append(kindClauses.count == 1 ? kindClauses[0] : "(" + kindClauses.joined(separator: " || ") + ")")
        } else if let scopeKinds, !scopeKinds.isEmpty {
            let scopeClauses = scopeKinds
                .sorted { $0.rawValue < $1.rawValue }
                .map(scopeKindPredicate(for:))
            clauses.append(scopeClauses.count == 1 ? scopeClauses[0] : "(" + scopeClauses.joined(separator: " || ") + ")")
        }

        // 5. `ext:` filter clauses
        if !parsed.filters.extensions.isEmpty {
            let extClauses = parsed.filters.extensions.sorted().map { ext in
                "(kMDItemFSName == \"*.\(escapeLiteral(ext))\"c)"
            }
            clauses.append(extClauses.count == 1 ? extClauses[0] : "(" + extClauses.joined(separator: " || ") + ")")
        }

        // 6. `modified:` / `date:` filter clauses
        for range in parsed.filters.modified {
            if let start = range.start {
                let op = range.startInclusive ? ">=" : ">"
                clauses.append("(kMDItemFSContentChangeDate \(op) $time.iso(\(isoUTC(start))))")
            }
            if let end = range.end {
                let op = range.endInclusive ? "<=" : "<"
                clauses.append("(kMDItemFSContentChangeDate \(op) $time.iso(\(isoUTC(end))))")
            }
        }

        // 7. `size:` filter clauses
        for range in parsed.filters.sizes {
            if let minBytes = range.minBytes {
                let op = range.minInclusive ? ">=" : ">"
                clauses.append("(kMDItemFSSize \(op) \(minBytes))")
            }
            if let maxBytes = range.maxBytes {
                let op = range.maxInclusive ? "<=" : "<"
                clauses.append("(kMDItemFSSize \(op) \(maxBytes))")
            }
        }

        // 8. `tag:` filter clauses (Finder user tags)
        for tag in parsed.filters.tags {
            let escaped = escapeLiteral(tag)
            guard !escaped.isEmpty else { continue }
            clauses.append("(kMDItemUserTags == \"*\(escaped)*\"cd)")
        }

        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " && ")
    }

    private static func freeTextWords(from parsed: ParsedSearchQuery) -> [String] {
        var remaining = parsed.freeText
        for phrase in parsed.filters.exactPhrases {
            remaining = remaining.replacingOccurrences(of: phrase, with: " ")
        }
        return remaining
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func wordMatchClause(_ escaped: String, spaceFree: Bool) -> String {
        // Word-boundary prefix (`"word*"cdw`) hits Spotlight's inverted-index B-tree in ~10–30 ms
        // instead of forcing a multi-second leading-wildcard scan (`"*word*"cd`), while matching
        // words inside filenames like `Q4_Budget_2026.pdf`. Space-free scripts (CJK/Kana/Thai) keep
        // substring matching (`"*word*"cd`).
        if spaceFree {
            return "((kMDItemDisplayName == \"*\(escaped)*\"cd) || (kMDItemFSName == \"*\(escaped)*\"cd) || (kMDItemTextContent == \"*\(escaped)*\"cd))"
        }
        return "((kMDItemDisplayName == \"\(escaped)*\"cdw) || (kMDItemFSName == \"\(escaped)*\"cdw) || (kMDItemTextContent == \"\(escaped)*\"cdw))"
    }

    private static func phraseMatchClause(_ escaped: String) -> String {
        "((kMDItemDisplayName == \"*\(escaped)*\"cd) || (kMDItemFSName == \"*\(escaped)*\"cd) || (kMDItemTextContent == \"*\(escaped)*\"cd))"
    }

    private static func kindPredicate(for kind: MetadataKindFilter) -> String {
        switch kind {
        case .pdf:
            return "(kMDItemContentTypeTree == \"com.adobe.pdf\")"
        case .image:
            return "(kMDItemContentTypeTree == \"public.image\")"
        case .screenshot:
            return "((kMDItemIsScreenCapture == 1) || ((kMDItemContentTypeTree == \"public.image\") && ((kMDItemFSName == \"Screenshot*\"cd) || (kMDItemFSName == \"Screen Shot*\"cd) || (kMDItemFSName == \"CleanShot*\"cd))))"
        case .video:
            return "(kMDItemContentTypeTree == \"public.movie\")"
        case .audio:
            return "(kMDItemContentTypeTree == \"public.audio\")"
        case .doc:
            return "((kMDItemContentTypeTree == \"public.text\") || (kMDItemContentTypeTree == \"public.rtf\") || (kMDItemContentTypeTree == \"com.microsoft.word.doc\") || (kMDItemContentTypeTree == \"org.openxmlformats.wordprocessingml.document\") || (kMDItemContentTypeTree == \"com.apple.iwork.pages.sffpages\") || (kMDItemContentTypeTree == \"com.apple.iwork.pages.pages\") || (kMDItemContentTypeTree == \"org.oasis-open.opendocument.text\"))"
        case .folder:
            return "(kMDItemContentType == \"public.folder\")"
        case .app:
            return "(kMDItemContentTypeTree == \"com.apple.application-bundle\")"
        case .archive:
            return "((kMDItemContentTypeTree == \"public.archive\") || (kMDItemContentTypeTree == \"com.apple.disk-image\"))"
        case .spreadsheet:
            return "((kMDItemContentTypeTree == \"public.spreadsheet\") || (kMDItemContentTypeTree == \"org.openxmlformats.spreadsheetml.sheet\") || (kMDItemContentTypeTree == \"com.microsoft.excel.xls\") || (kMDItemContentTypeTree == \"com.apple.iwork.numbers.sffnumbers\") || (kMDItemContentTypeTree == \"com.apple.iwork.numbers.numbers\") || (kMDItemContentTypeTree == \"public.comma-separated-values-text\"))"
        case .presentation:
            return "((kMDItemContentTypeTree == \"public.presentation\") || (kMDItemContentTypeTree == \"org.openxmlformats.presentationml.presentation\") || (kMDItemContentTypeTree == \"com.microsoft.powerpoint.ppt\") || (kMDItemContentTypeTree == \"com.apple.iwork.keynote.sffkey\") || (kMDItemContentTypeTree == \"com.apple.iwork.keynote.key\"))"
        case .code:
            return "(kMDItemContentTypeTree == \"public.source-code\")"
        case .aiFolder:
            return "(kMDItemContentType == \"com.perglasses.ai-folder\")"
        }
    }

    private static func scopeKindPredicate(for kind: FileKind) -> String {
        switch kind {
        case .pdf: return kindPredicate(for: .pdf)
        case .doc: return kindPredicate(for: .doc)
        case .image: return kindPredicate(for: .image)
        case .screenshot: return kindPredicate(for: .screenshot)
        case .video: return kindPredicate(for: .video)
        case .audio: return kindPredicate(for: .audio)
        case .code: return kindPredicate(for: .code)
        }
    }

    /// Escapes special Spotlight MDQuery string characters (`\`, `"`, `*`).
    public static func escapeLiteral(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\": out.append("\\\\")
            case "\"": out.append("\\\"")
            case "*": out.append("\\*")
            case "\n", "\r", "\0": continue
            default: out.append(ch)
            }
        }
        return out
    }

    private static func isoUTC(_ timestamp: TimeInterval) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let date = Date(timeIntervalSince1970: timestamp)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// Thread-safe cache of mounted external volume paths (TTL + workspace mount/unmount invalidation)
    /// so Spotlight scope resolution never blocks per keystroke on sleeping external/SMB mounts.
    private final class MountedVolumeCache: @unchecked Sendable {
        static let shared = MountedVolumeCache()
        private let lock = NSLock()
        private var cachedVolumes: [String] = []
        private var cachedAt: Date = .distantPast
        private var observersInstalled = false

        func externalVolumes(now: Date = Date(), ttl: TimeInterval = 30.0) -> [String] {
            let cached: [String]? = lock.withLock {
                installObserversIfNeededLocked()
                if now.timeIntervalSince(cachedAt) < ttl {
                    return cachedVolumes
                }
                return nil
            }
            if let cached { return cached }

            let discovered = Self.scanExternalVolumes()
            lock.withLock {
                cachedVolumes = discovered
                cachedAt = now
            }
            return discovered
        }

        func invalidate() {
            lock.withLock {
                cachedAt = .distantPast
            }
        }

        private func installObserversIfNeededLocked() {
            guard !observersInstalled else { return }
            observersInstalled = true
            #if canImport(AppKit)
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
                center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.invalidate()
                }
            }
            #endif
        }

        private static func scanExternalVolumes() -> [String] {
            if let mounted = FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: [.volumeIsRootFileSystemKey],
                options: [.skipHiddenVolumes]
            ) {
                var out: [String] = []
                for url in mounted {
                    let isRoot = (try? url.resourceValues(forKeys: [.volumeIsRootFileSystemKey]).volumeIsRootFileSystem) ?? false
                    if !isRoot, url.path != "/" {
                        out.append(url.path)
                    }
                }
                return out
            }
            var fallback: [String] = []
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
                for name in entries where !name.hasPrefix(".") {
                    let full = "/Volumes/\(name)"
                    let resolved = URL(fileURLWithPath: full).resolvingSymlinksInPath().path
                    if resolved != "/" {
                        fallback.append(full)
                    }
                }
            }
            return fallback
        }
    }

    public static func invalidateMountedVolumeCache() {
        MountedVolumeCache.shared.invalidate()
    }

    // MARK: - Search Scopes

    /// Determines the directories to pass to `MDQuerySetSearchScope`.
    /// Uses explicit `in:` paths when specified; otherwise searches Home, Applications, and mounted external volumes
    /// so user files are returned immediately without being crowded out by `/System/Library` framework assets.
    public static func searchScopes(
        for parsed: ParsedSearchQuery,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        for folder in parsed.filters.folders {
            if let paths = folder.searchScopePaths, !paths.isEmpty {
                let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
                return existing.isEmpty ? paths : existing
            }
        }
        if parsed.filters.kinds == [.app] {
            let appDirs = ["/Applications", "/System/Applications", "\(homeDirectory)/Applications"]
                .filter { FileManager.default.fileExists(atPath: $0) }
            if !appDirs.isEmpty { return appDirs }
        }
        var scopes: [String] = [homeDirectory]
        for appDir in ["/Applications", "/System/Applications"] where FileManager.default.fileExists(atPath: appDir) {
            scopes.append(appDir)
        }
        // Include cached mounted external/data volumes (TTL + mount/unmount invalidated; zero per-keystroke disk I/O).
        scopes.append(contentsOf: MountedVolumeCache.shared.externalVolumes())
        return scopes
    }

    // MARK: - Privacy & Noise Filtering

    /// Returns true if `path` should be excluded from whole-Mac Spotlight results (caches, system internals,
    /// VCS/build directories, trashed files, secret/credential files, or user-excluded folders/extensions).
    public static func isNoisePath(
        _ path: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        excludedFolders: [String] = [],
        excludedExtensions: Set<String> = [],
        explicitFolders: [FolderFilter] = []
    ) -> Bool {
        guard !path.isEmpty else { return true }
        let stdPath = (path as NSString).standardizingPath
        let nsPath = stdPath as NSString
        let fileName = nsPath.lastPathComponent
        let ext = nsPath.pathExtension.lowercased()

        // 1. Always block credential/secret files and trash.
        if Rules.isSecret(fileName) { return true }
        if stdPath.contains("/.Trash/") || stdPath.contains("/.Trashes/") || fileName == ".Trash" { return true }

        // 2. Respect user-excluded extensions and folders.
        if !ext.isEmpty, excludedExtensions.contains(ext) { return true }
        for excluded in excludedFolders {
            let stdEx = (excluded as NSString).standardizingPath
            if stdPath == stdEx || stdPath.hasPrefix(stdEx + "/") { return true }
        }

        // Check if the user explicitly targeted this location via `in:/path` or `in:~/...`.
        let explicitlyTargeted = explicitFolders.contains { folder in
            if case .paths = folder { return folder.matches(path: stdPath) }
            return false
        }

        // 3. Skip OS internal trees unless explicitly targeted.
        if !explicitlyTargeted {
            let isCryptexSystemApp = stdPath.hasPrefix("/System/Volumes/Preboot/Cryptexes/App/System/Applications/")
            if !isCryptexSystemApp {
                for prefix in systemNoisePrefixes where stdPath.hasPrefix(prefix) {
                    return true
                }
            }
            let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
            let userLibrary = home + "/Library/"
            if stdPath.hasPrefix(userLibrary) {
                let allowedCloud = stdPath.hasPrefix(userLibrary + "Mobile Documents/")
                    || stdPath.hasPrefix(userLibrary + "CloudStorage/")
                if !allowedCloud { return true }
            }
        }

        // 4. Inspect path components for hidden dirs, developer noise, and files buried inside app/framework bundles.
        let components = stdPath.split(separator: "/")
        for (idx, part) in components.enumerated() {
            let isLast = (idx == components.count - 1)
            if part.hasPrefix(".") && !explicitlyTargeted { return true }
            if noiseDirNames.contains(String(part)) { return true }
            if !isLast {
                let compStr = String(part)
                let compExt = (compStr as NSString).pathExtension.lowercased()
                if opaqueBundleExtensions.contains(compExt) { return true }
                if compStr.hasSuffix(".noindex") { return true }
            }
        }

        return false
    }

    // MARK: - Deduplication & Merging

    /// Strips the macOS APFS data-volume firmlink prefix (`/System/Volumes/Data`) so Spotlight paths match
    /// standard user paths (`/Users/...`, `/Applications/...`) for display, folder filtering, and deduplication.
    public static func normalizeFirmlinkPath(_ path: String) -> String {
        let prefix = "/System/Volumes/Data/"
        if path.hasPrefix(prefix) {
            return "/" + path.dropFirst(prefix.count)
        }
        return path
    }

    /// Canonical resolved file path used for strict deduplication between local Perglasses index and Spotlight hits.
    public static func canonicalPath(_ path: String) -> String {
        let normalized = normalizeFirmlinkPath(path)
        return normalizeFirmlinkPath(URL(fileURLWithPath: normalized).resolvingSymlinksInPath().standardizedFileURL.path)
    }

    /// Merges local Perglasses index hits with whole-Mac Spotlight hits, deduplicating strictly by canonical path.
    ///
    /// - Local hits ALWAYS win on duplicates (preserving semantic scores, snippets, PDF page numbers, video timestamps).
    /// - Strong Spotlight hits are placed immediately after local strong hits (before any folded local weaker tail)
    ///   with calibrated scores so whole-Mac matches remain directly visible without displacing local results.
    public static func merge(local: [SearchHit], spotlight: [SearchHit], limit: Int) -> [SearchHit] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var dedupedLocal: [SearchHit] = []
        dedupedLocal.reserveCapacity(local.count)
        for hit in local {
            if seen.insert(canonicalPath(hit.path)).inserted {
                dedupedLocal.append(hit)
            }
        }

        var dedupedSpotlight: [SearchHit] = []
        for hit in spotlight {
            if seen.insert(canonicalPath(hit.path)).inserted {
                dedupedSpotlight.append(hit)
            }
        }

        if dedupedSpotlight.isEmpty {
            return Array(dedupedLocal.prefix(limit))
        }
        if dedupedLocal.isEmpty {
            return Array(dedupedSpotlight.prefix(limit))
        }

        let strongCount = Searcher.strongCount(dedupedLocal)
        let localStrong = Array(dedupedLocal.prefix(strongCount))
        let localWeaker = Array(dedupedLocal.dropFirst(strongCount))
        let topScore = localStrong.first?.score ?? dedupedLocal.first?.score ?? 2.0
        let lastStrongScore = localStrong.last?.score ?? topScore
        let strongFloor = topScore * 0.51
        let ceiling = max(strongFloor, min(lastStrongScore * 0.96, max(topScore * 0.62, strongFloor + 0.08)))

        let calibratedSpotlight: [SearchHit] = dedupedSpotlight.enumerated().map { idx, hit in
            let step = min(0.015 * Double(idx), max(0, ceiling - strongFloor))
            let calibrated = max(strongFloor, ceiling - step)
            return SearchHit(
                path: hit.path,
                kind: hit.kind,
                score: calibrated,
                z: hit.z,
                cosine: hit.cosine,
                keywordRank: hit.keywordRank,
                segment: hit.segment,
                segmentID: hit.segmentID,
                loc: hit.loc,
                locEnd: hit.locEnd,
                excerpt: hit.excerpt,
                modified: hit.modified,
                size: hit.size,
                info: hit.info,
                focus: hit.focus
            )
        }

        var merged: [SearchHit] = []
        merged.reserveCapacity(min(limit, localStrong.count + calibratedSpotlight.count + localWeaker.count))
        merged.append(contentsOf: localStrong)
        merged.append(contentsOf: calibratedSpotlight)
        merged.append(contentsOf: localWeaker)
        return Array(merged.prefix(limit))
    }

    // MARK: - Filtering & Scoring Spotlight Raw Records

    struct RawSpotlightItem: Sendable {
        let path: String
        let displayName: String?
        let contentType: String?
        let contentTypeTree: [String]
        let modified: TimeInterval
        let size: Int64
        let tags: [String]
    }

    static func filterAndScore(
        _ items: [RawSpotlightItem],
        parsed: ParsedSearchQuery,
        scopeKinds: Set<FileKind>?,
        homeDirectory: String,
        excludedFolders: [String],
        excludedExtensions: Set<String>,
        limit: Int
    ) -> [SearchHit] {
        var seen = Set<String>()
        var scored: [(hit: SearchHit, rankScore: Double)] = []
        let queryWords = freeTextWords(from: parsed).map { MultilingualSearchNormalizer.fold($0) }
        let fullNeedle = MultilingualSearchNormalizer.fold(parsed.freeText)

        for item in items {
            guard !isNoisePath(
                item.path,
                homeDirectory: homeDirectory,
                excludedFolders: excludedFolders,
                excludedExtensions: excludedExtensions,
                explicitFolders: parsed.filters.folders
            ) else { continue }

            let isDir = item.contentType == "public.folder" || item.contentTypeTree.contains("public.folder")
            let (fileKind, spotlightKindLabel) = classify(item: item, isDirectory: isDir)

            if let scopeKinds, !scopeKinds.isEmpty, !scopeKinds.contains(fileKind) {
                continue
            }

            guard parsed.filters.matches(
                path: item.path,
                fileKind: fileKind,
                modified: item.modified,
                size: item.size,
                isDirectory: isDir,
                fileTags: item.tags,
                textForExclusion: item.displayName
            ) else { continue }

            let canonical = canonicalPath(item.path)
            guard seen.insert(canonical).inserted else { continue }

            // Compute a clean rank score favoring exact/prefix filename matches and recency.
            let fileName = MultilingualSearchNormalizer.fold((item.path as NSString).lastPathComponent)
            var rank = 1.4
            if !fullNeedle.isEmpty {
                if fileName == fullNeedle {
                    rank += 1.2
                } else if fileName.hasPrefix(fullNeedle) {
                    rank += 0.9
                } else if fileName.contains(fullNeedle) {
                    rank += 0.6
                } else {
                    let hitsInName = queryWords.filter { !$0.isEmpty && fileName.contains($0) }.count
                    if !queryWords.isEmpty {
                        rank += 0.5 * (Double(hitsInName) / Double(queryWords.count))
                    }
                }
            }
            // Small recency tie-breaker (up to +0.25 for files modified within the last year).
            let ageDays = max(0, (Date().timeIntervalSince1970 - item.modified) / 86_400)
            rank += max(0, 0.25 * exp(-ageDays / 60.0))

            var info: [String: String] = ["source": "spotlight"]
            if let spotlightKindLabel {
                info["spotlight_kind"] = spotlightKindLabel
            }
            if !item.tags.isEmpty {
                info["tags"] = item.tags.joined(separator: ", ")
            }

            let hit = SearchHit(
                path: item.path,
                kind: fileKind,
                score: rank,
                z: nil,
                cosine: nil,
                keywordRank: nil,
                segment: .name,
                segmentID: 0,
                loc: nil,
                locEnd: nil,
                excerpt: nil,
                modified: item.modified,
                size: item.size,
                info: info,
                focus: nil
            )
            scored.append((hit, rank))
        }

        scored.sort { lhs, rhs in
            if parsed.isFilterOnly {
                if lhs.hit.modified != rhs.hit.modified { return lhs.hit.modified > rhs.hit.modified }
            }
            if lhs.rankScore != rhs.rankScore { return lhs.rankScore > rhs.rankScore }
            if lhs.hit.modified != rhs.hit.modified { return lhs.hit.modified > rhs.hit.modified }
            return lhs.hit.path < rhs.hit.path
        }

        return Array(scored.prefix(limit).map(\.hit))
    }

    private static func classify(item: RawSpotlightItem, isDirectory: Bool) -> (FileKind, String?) {
        let ext = (item.path as NSString).pathExtension.lowercased()
        let tree = Set(item.contentTypeTree)
        if ext == "app" || tree.contains("com.apple.application-bundle") {
            return (.doc, "Application")
        }
        if isDirectory && !tree.contains("com.apple.package") {
            return (.doc, "Folder")
        }
        if ext == "pdf" || tree.contains("com.adobe.pdf") {
            return (.pdf, nil)
        }
        if MetadataKindFilter.imageExtensions.contains(ext) || tree.contains("public.image") {
            return (Rules.isScreenshot(URL(fileURLWithPath: item.path)) ? .screenshot : .image, nil)
        }
        if MetadataKindFilter.videoExtensions.contains(ext) || tree.contains("public.movie") {
            return (.video, nil)
        }
        if MetadataKindFilter.audioExtensions.contains(ext) || tree.contains("public.audio") {
            return (.audio, nil)
        }
        if MetadataKindFilter.archiveExtensions.contains(ext) || tree.contains("public.archive") || tree.contains("com.apple.disk-image") {
            return (.doc, "Archive")
        }
        if MetadataKindFilter.spreadsheetExtensions.contains(ext) || tree.contains("public.spreadsheet") {
            return (.doc, "Spreadsheet")
        }
        if MetadataKindFilter.presentationExtensions.contains(ext) || tree.contains("public.presentation") {
            return (.doc, "Presentation")
        }
        if Rules.sourceExtensions.contains(ext) || tree.contains("public.source-code") {
            return (.code, nil)
        }
        return (.doc, nil)
    }

    // MARK: - CoreServices MDQuery Execution

    final class QueryLifecycleBox: @unchecked Sendable {
        private enum Phase {
            case idle
            case starting
            case running
            case finished
        }

        private let lock = NSLock()
        private var phase: Phase = .idle
        private var pendingCancel = false
        private var query: MDQuery?
        private var observers: [NSObjectProtocol] = []
        private var timeoutWork: DispatchWorkItem?
        private var continuation: CheckedContinuation<[RawSpotlightItem], Never>?

        func start(
            query: MDQuery,
            maxCount: Int,
            timeoutMs: Int,
            continuation: CheckedContinuation<[RawSpotlightItem], Never>,
            execute: (MDQuery) -> Bool = { MDQueryExecute($0, 0) }
        ) {
            let prepared: Bool = lock.withLock {
                if phase == .finished || pendingCancel {
                    phase = .finished
                    return false
                }
                phase = .starting
                self.query = query
                self.continuation = continuation

                MDQuerySetDispatchQueue(query, SpotlightMetadataBridge.queryQueue)

                let progressName = Notification.Name(rawValue: kMDQueryProgressNotification as String)
                let progressObs = NotificationCenter.default.addObserver(
                    forName: progressName,
                    object: query,
                    queue: nil
                ) { [weak self] _ in
                    self?.handleProgress(maxCount: maxCount)
                }
                let finishName = Notification.Name(rawValue: kMDQueryDidFinishNotification as String)
                let finishObs = NotificationCenter.default.addObserver(
                    forName: finishName,
                    object: query,
                    queue: nil
                ) { [weak self] _ in
                    self?.complete(collectResults: true)
                }
                self.observers = [progressObs, finishObs]

                let timeout = DispatchWorkItem { [weak self] in
                    self?.complete(collectResults: true)
                }
                self.timeoutWork = timeout
                return true
            }

            guard prepared else {
                // Cancelled before `start` acquired the lock: resume immediately without calling MDQueryExecute.
                continuation.resume(returning: [])
                return
            }

            // Re-check cancellation immediately before invoking MDQueryExecute so a concurrent cancel()
            // cannot tear down observers/query while execute() is about to launch an unmanaged MDQuery.
            let cancelledBeforeExecute: Bool = lock.withLock { pendingCancel || phase == .finished }
            if cancelledBeforeExecute {
                complete(collectResults: false, forceStop: false)
                return
            }

            // Release `lock` BEFORE calling `MDQueryExecute` so synchronous `NotificationCenter`
            // callbacks (`handleProgress` / `complete`) never deadlock on the non-recursive `NSLock`.
            let startedOK = execute(query)

            let postExecuteAction: (timeout: DispatchWorkItem?, shouldAbort: Bool) = lock.withLock {
                if phase == .finished {
                    return (nil, false)
                }
                if !startedOK || pendingCancel {
                    return (nil, true)
                }
                phase = .running
                return (timeoutWork, false)
            }

            if postExecuteAction.shouldAbort {
                complete(collectResults: false, forceStop: startedOK)
            } else if let timeout = postExecuteAction.timeout {
                SpotlightMetadataBridge.queryQueue.asyncAfter(
                    deadline: .now() + .milliseconds(timeoutMs),
                    execute: timeout
                )
            }
        }

        func cancel() {
            let deferToStart: Bool = lock.withLock {
                pendingCancel = true
                if phase == .idle {
                    phase = .finished
                    return true
                }
                // While `start` is between lock release and `execute(query)` return, defer teardown to `start`
                // so `MDQueryExecute` is never invoked on an already-stopped query without observers/timeout.
                return phase == .starting || phase == .finished
            }
            if !deferToStart {
                SpotlightMetadataBridge.queryQueue.async { [weak self] in
                    self?.complete(collectResults: false)
                }
            }
        }

        private func handleProgress(maxCount: Int) {
            let shouldComplete: Bool = lock.withLock {
                guard phase == .starting || phase == .running, let q = query else { return false }
                return MDQueryGetResultCount(q) >= maxCount
            }
            if shouldComplete {
                complete(collectResults: true)
            }
        }

        private func complete(collectResults: Bool, forceStop: Bool = true) {
            let state: (query: MDQuery?, observers: [NSObjectProtocol], timeout: DispatchWorkItem?, cont: CheckedContinuation<[RawSpotlightItem], Never>?)? =
                lock.withLock {
                    guard phase != .finished else { return nil }
                    phase = .finished
                    let q = query
                    let obs = observers
                    let t = timeoutWork
                    let c = continuation
                    query = nil
                    observers = []
                    timeoutWork = nil
                    continuation = nil
                    return (q, obs, t, c)
                }

            guard let state else { return }
            state.timeout?.cancel()
            for obs in state.observers {
                NotificationCenter.default.removeObserver(obs)
            }
            var collected: [RawSpotlightItem] = []
            if let q = state.query, forceStop {
                MDQueryDisableUpdates(q)
                if collectResults {
                    collected = SpotlightMetadataBridge.extractItems(from: q)
                }
                MDQueryStop(q)
            }
            state.cont?.resume(returning: collected)
        }
    }

    private static func executeMDQuery(
        queryString: String,
        scopes: [String],
        sortByModified: Bool,
        maxCount: Int,
        timeoutMs: Int
    ) async -> [RawSpotlightItem] {
        guard !Task.isCancelled else { return [] }
        let sortAttrs: CFArray? = sortByModified ? ([kMDItemFSContentChangeDate] as CFArray) : nil
        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            queryString as CFString,
            valueAttributes as CFArray,
            sortAttrs
        ) else {
            return []
        }

        if !scopes.isEmpty {
            MDQuerySetSearchScope(query, scopes as CFArray, 0)
        }
        MDQuerySetMaxCount(query, maxCount)

        let box = QueryLifecycleBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.start(query: query, maxCount: maxCount, timeoutMs: timeoutMs, continuation: continuation)
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func extractItems(from query: MDQuery) -> [RawSpotlightItem] {
        let count = MDQueryGetResultCount(query)
        guard count > 0 else { return [] }
        let attrs = valueAttributes as CFArray
        var out: [RawSpotlightItem] = []
        out.reserveCapacity(count)

        for idx in 0..<count {
            guard let rawItem = MDQueryGetResultAtIndex(query, idx) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(rawItem).takeUnretainedValue()
            let dict = (MDItemCopyAttributes(item, attrs) as? [String: Any]) ?? [:]
            guard let rawPath = (dict[kMDItemPath as String] as? String)
                ?? (MDItemCopyAttribute(item, kMDItemPath) as? String),
                  !rawPath.isEmpty else {
                continue
            }
            let path = normalizeFirmlinkPath(rawPath)
            let displayName = (dict[kMDItemDisplayName as String] as? String)
                ?? (dict[kMDItemFSName as String] as? String)
            let contentType = dict[kMDItemContentType as String] as? String
            let typeTree = (dict[kMDItemContentTypeTree as String] as? [String]) ?? []
            let modified = (dict[kMDItemFSContentChangeDate as String] as? Date)?.timeIntervalSince1970
                ?? (dict[kMDItemContentModificationDate as String] as? Date)?.timeIntervalSince1970
                ?? 0
            let size = (dict[kMDItemFSSize as String] as? NSNumber)?.int64Value ?? 0
            let tags = (dict[userTagsAttributeKey] as? [String]) ?? []
            out.append(RawSpotlightItem(
                path: path,
                displayName: displayName,
                contentType: contentType,
                contentTypeTree: typeTree,
                modified: modified,
                size: size,
                tags: tags
            ))
        }
        return out
    }
}
