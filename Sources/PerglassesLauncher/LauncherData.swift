import Foundation

// MARK: - Synced JSON Models (Snippets, IPA/Unicode Symbols, Web Searches, 15-line Human Script Manifest)

public struct SnippetItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let keyword: String
    public let content: String
    public let category: String

    public init(id: String = UUID().uuidString, name: String, keyword: String, content: String, category: String = "General") {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.content = content
        self.category = category
    }
}

public struct SymbolItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let glyph: String
    public let name: String
    public let keywords: [String]
    public let category: String   // "IPA", "Arrows", "Unicode", "HTML"

    public init(id: String? = nil, glyph: String, name: String, keywords: [String], category: String) {
        self.id = id ?? "\(category):\(glyph):\(name)"
        self.glyph = glyph
        self.name = name
        self.keywords = keywords
        self.category = category
    }
}

public struct WebSearchTemplate: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let keyword: String
    public let urlTemplate: String   // contains "{query}", strictly validated http:// or https://

    public init?(id: String = UUID().uuidString, name: String, keyword: String, urlTemplate: String) {
        guard Self.isValidURLTemplate(urlTemplate) else { return nil }
        self.id = id
        self.name = name
        self.keyword = keyword
        self.urlTemplate = urlTemplate
    }

    /// Strict http/https scheme validation (rejects javascript:, file:, data:, etc.).
    public static func isValidURLTemplate(_ template: String) -> Bool {
        let probe = template.replacingOccurrences(of: "{query}", with: "test")
        guard let url = URL(string: probe),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?/")
        return allowed
    }()

    public func resolvedURL(for query: String) -> URL? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? query
        let raw = urlTemplate.replacingOccurrences(of: "{query}", with: encoded)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

/// 15-line human-only script manifest entry (NEVER callable by MCP).
public struct ScriptManifestEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let keyword: String
    public let title: String
    public let argv: [String]
    public let timeout_ms: Int

    public init(id: String? = nil, keyword: String, title: String, argv: [String], timeout_ms: Int = 5000) {
        self.id = id ?? keyword
        self.keyword = keyword
        self.title = title
        self.argv = argv
        self.timeout_ms = max(500, min(timeout_ms, 30_000))
    }
}

/// Manages synced JSON files in a selectable sync folder (`snippets.json`, `symbols.json`, `websearches.json`, `manifest.json`).
public final class LauncherDataStore: @unchecked Sendable {
    public let syncDirectory: URL
    private let lock = NSLock()
    private(set) public var snippets: [SnippetItem] = []
    private(set) public var symbols: [SymbolItem] = []
    private(set) public var webSearches: [WebSearchTemplate] = []
    private(set) public var scripts: [ScriptManifestEntry] = []

    public init(syncDirectory: URL) {
        self.syncDirectory = syncDirectory
        try? FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let loadedSnippets = Self.loadJSON([SnippetItem].self, at: syncDirectory.appendingPathComponent("snippets.json"))
            ?? Self.defaultSnippets
        let loadedSymbols = Self.loadJSON([SymbolItem].self, at: syncDirectory.appendingPathComponent("symbols.json"))
            ?? Self.defaultSymbols
        let rawWeb = Self.loadJSON([WebSearchTemplate].self, at: syncDirectory.appendingPathComponent("websearches.json"))
            ?? Self.defaultWebSearches
        let validWeb = rawWeb.filter { WebSearchTemplate.isValidURLTemplate($0.urlTemplate) }
        let loadedScripts = Self.loadJSON([ScriptManifestEntry].self, at: syncDirectory.appendingPathComponent("manifest.json"))
            ?? []

        lock.withLock {
            snippets = loadedSnippets
            symbols = loadedSymbols
            webSearches = validWeb
            scripts = loadedScripts
        }
    }

    public func saveSnippets(_ items: [SnippetItem]) throws {
        try Self.writeJSON(items, to: syncDirectory.appendingPathComponent("snippets.json"))
        lock.withLock { snippets = items }
    }

    public func saveWebSearches(_ items: [WebSearchTemplate]) throws {
        let valid = items.filter { WebSearchTemplate.isValidURLTemplate($0.urlTemplate) }
        try Self.writeJSON(valid, to: syncDirectory.appendingPathComponent("websearches.json"))
        lock.withLock { webSearches = valid }
    }

    public func matchSnippets(_ query: String, limit: Int = 8) -> [SnippetItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = lock.withLock { snippets }
        if q.isEmpty { return Array(list.prefix(limit)) }
        return Array(list.filter {
            $0.keyword.lowercased().contains(q) || $0.name.lowercased().contains(q)
                || $0.content.lowercased().contains(q) || $0.category.lowercased().contains(q)
        }.prefix(limit))
    }

    public func matchSymbols(_ query: String, limit: Int = 12) -> [SymbolItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = lock.withLock { symbols }
        if q.isEmpty { return Array(list.prefix(limit)) }
        return Array(list.filter { item in
            item.glyph.lowercased().contains(q)
                || item.name.lowercased().contains(q)
                || item.category.lowercased().contains(q)
                || item.keywords.contains(where: { $0.lowercased().contains(q) })
        }.prefix(limit))
    }

    public func matchWebSearch(_ rawQuery: String) -> (template: WebSearchTemplate, argument: String, url: URL)? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let keyword = String(trimmed[..<space]).lowercased()
        let arg = String(trimmed[trimmed.index(after: space)...]).trimmingCharacters(in: .whitespaces)
        guard !arg.isEmpty else { return nil }
        let list = lock.withLock { webSearches }
        guard let template = list.first(where: { $0.keyword.lowercased() == keyword }),
              let url = template.resolvedURL(for: arg) else { return nil }
        return (template, arg, url)
    }

    public func matchScripts(_ rawQuery: String) -> [(entry: ScriptManifestEntry, argument: String)] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        let kw = parts[0].lowercased()
        let arg = parts.count > 1 ? parts[1] : ""
        let list = lock.withLock { scripts }
        return list.filter { $0.keyword.lowercased() == kw || $0.keyword.lowercased().hasPrefix(kw) }
            .map { ($0, arg) }
    }

    private static func loadJSON<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    // MARK: Built-in Defaults

    public static let defaultSnippets: [SnippetItem] = [
        SnippetItem(id: "date-iso", name: "ISO Date", keyword: ";date", content: "2026-12-12", category: "Dates"),
        SnippetItem(id: "shrug", name: "Shrug", keyword: ";shrug", content: "¯\\_(ツ)_/¯", category: "Text"),
        SnippetItem(id: "emdash", name: "Em Dash", keyword: ";em", content: "—", category: "Punctuation"),
    ]

    public static let defaultWebSearches: [WebSearchTemplate] = [
        WebSearchTemplate(id: "google", name: "Google", keyword: "g", urlTemplate: "https://www.google.com/search?q={query}"),
        WebSearchTemplate(id: "github", name: "GitHub", keyword: "gh", urlTemplate: "https://github.com/search?q={query}"),
        WebSearchTemplate(id: "wikipedia", name: "Wikipedia", keyword: "wiki", urlTemplate: "https://en.wikipedia.org/wiki/Special:Search?search={query}"),
        WebSearchTemplate(id: "youtube", name: "YouTube", keyword: "yt", urlTemplate: "https://www.youtube.com/results?search_query={query}"),
        WebSearchTemplate(id: "mdn", name: "MDN Web Docs", keyword: "mdn", urlTemplate: "https://developer.mozilla.org/en-US/search?q={query}"),
        WebSearchTemplate(id: "duckduckgo", name: "DuckDuckGo", keyword: "ddg", urlTemplate: "https://duckduckgo.com/?q={query}"),
    ].compactMap { $0 }

    public static let defaultSymbols: [SymbolItem] = [
        // IPA Vowels & Consonants
        SymbolItem(glyph: "ə", name: "Schwa (IPA)", keywords: ["ipa", "schwa", "vowel", "e"], category: "IPA"),
        SymbolItem(glyph: "æ", name: "Near-open front unrounded (IPA)", keywords: ["ipa", "ash", "ae", "cat"], category: "IPA"),
        SymbolItem(glyph: "ɪ", name: "Near-close near-front unrounded (IPA)", keywords: ["ipa", "kit", "i"], category: "IPA"),
        SymbolItem(glyph: "ɛ", name: "Open-mid front unrounded (IPA)", keywords: ["ipa", "dress", "epsilon"], category: "IPA"),
        SymbolItem(glyph: "ɑ", name: "Open back unrounded (IPA)", keywords: ["ipa", "palm", "alpha"], category: "IPA"),
        SymbolItem(glyph: "ɔ", name: "Open-mid back rounded (IPA)", keywords: ["ipa", "thought", "open o"], category: "IPA"),
        SymbolItem(glyph: "ʊ", name: "Near-close near-back rounded (IPA)", keywords: ["ipa", "foot", "upsilon"], category: "IPA"),
        SymbolItem(glyph: "ʌ", name: "Open-mid back unrounded (IPA)", keywords: ["ipa", "strut", "caret"], category: "IPA"),
        SymbolItem(glyph: "θ", name: "Voiceless dental fricative (IPA)", keywords: ["ipa", "theta", "th", "think"], category: "IPA"),
        SymbolItem(glyph: "ð", name: "Voiced dental fricative (IPA)", keywords: ["ipa", "eth", "th", "this"], category: "IPA"),
        SymbolItem(glyph: "ʃ", name: "Voiceless postalveolar fricative (IPA)", keywords: ["ipa", "esh", "sh"], category: "IPA"),
        SymbolItem(glyph: "ʒ", name: "Voiced postalveolar fricative (IPA)", keywords: ["ipa", "ezh", "zh", "measure"], category: "IPA"),
        SymbolItem(glyph: "ŋ", name: "Velar nasal (IPA)", keywords: ["ipa", "eng", "ng", "sing"], category: "IPA"),
        SymbolItem(glyph: "ˈ", name: "Primary stress (IPA)", keywords: ["ipa", "stress", "primary"], category: "IPA"),
        SymbolItem(glyph: "ˌ", name: "Secondary stress (IPA)", keywords: ["ipa", "stress", "secondary"], category: "IPA"),
        SymbolItem(glyph: "ː", name: "Long vowel mark (IPA)", keywords: ["ipa", "long", "length"], category: "IPA"),
        // Arrows & Mac Keycaps
        SymbolItem(glyph: "→", name: "Rightwards Arrow", keywords: ["arrow", "right", "->"], category: "Arrows"),
        SymbolItem(glyph: "←", name: "Leftwards Arrow", keywords: ["arrow", "left", "<-"], category: "Arrows"),
        SymbolItem(glyph: "↑", name: "Upwards Arrow", keywords: ["arrow", "up"], category: "Arrows"),
        SymbolItem(glyph: "↓", name: "Downwards Arrow", keywords: ["arrow", "down"], category: "Arrows"),
        SymbolItem(glyph: "⇒", name: "Rightwards Double Arrow", keywords: ["arrow", "implies", "=>"], category: "Arrows"),
        SymbolItem(glyph: "⇄", name: "Rightwards Arrow Over Leftwards", keywords: ["arrow", "swap", "exchange"], category: "Arrows"),
        SymbolItem(glyph: "⌘", name: "Command Key", keywords: ["cmd", "command", "mac", "apple"], category: "Unicode"),
        SymbolItem(glyph: "⌥", name: "Option Key", keywords: ["opt", "option", "alt", "mac"], category: "Unicode"),
        SymbolItem(glyph: "⇧", name: "Shift Key", keywords: ["shift", "mac"], category: "Unicode"),
        SymbolItem(glyph: "⌃", name: "Control Key", keywords: ["ctrl", "control", "mac"], category: "Unicode"),
        SymbolItem(glyph: "↩", name: "Return Key", keywords: ["return", "enter"], category: "Unicode"),
        SymbolItem(glyph: "—", name: "Em Dash", keywords: ["dash", "em", "punctuation"], category: "Unicode"),
        SymbolItem(glyph: "…", name: "Horizontal Ellipsis", keywords: ["ellipsis", "dots"], category: "Unicode"),
        SymbolItem(glyph: "×", name: "Multiplication Sign", keywords: ["times", "multiply", "x"], category: "Unicode"),
        SymbolItem(glyph: "≠", name: "Not Equal To", keywords: ["not equal", "neq", "math"], category: "Unicode"),
        SymbolItem(glyph: "≤", name: "Less-Than or Equal To", keywords: ["lte", "math"], category: "Unicode"),
        SymbolItem(glyph: "≥", name: "Greater-Than or Equal To", keywords: ["gte", "math"], category: "Unicode"),
        // HTML Entities
        SymbolItem(glyph: "&mdash;", name: "HTML Em Dash Entity", keywords: ["html", "mdash", "dash"], category: "HTML"),
        SymbolItem(glyph: "&nbsp;", name: "HTML Non-Breaking Space", keywords: ["html", "nbsp", "space"], category: "HTML"),
        SymbolItem(glyph: "&copy;", name: "HTML Copyright Entity", keywords: ["html", "copy", "copyright"], category: "HTML"),
    ]
}

// MARK: - Non-Secret Alfred Importer

public nonisolated enum AlfredImporter {
    private static let secretPatterns = [
        "sudo_password", "password", "passwd", "secret", "api_key", "apikey",
        "access_token", "private_key", "bearer ", "sk-", "ghp_",
    ]

    /// Returns `true` if a snippet looks like a secret/credential (e.g. `SUDO_PASSWORD`) and MUST be skipped.
    public static func isSecretLike(name: String, keyword: String, content: String) -> Bool {
        let combined = "\(name) \(keyword) \(content)".lowercased()
        return secretPatterns.contains { combined.contains($0) }
    }

    /// Imports non-secret snippets from `Alfred.alfredpreferences/snippets/` JSON files.
    /// NEVER reads Alfred's clipboard DB or secret/password snippets.
    public static func importSnippets(from alfredPreferencesURL: URL) -> (imported: [SnippetItem], skippedSecrets: Int) {
        let snippetsDir = alfredPreferencesURL.appendingPathComponent("snippets")
        guard let enumerator = FileManager.default.enumerator(
            at: snippetsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], 0)
        }
        var out: [SnippetItem] = []
        var skipped = 0
        for case let fileURL as URL in enumerator where fileURL.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: fileURL),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let snip = obj["alfredsnippet"] as? [String: Any],
                  let name = snip["name"] as? String,
                  let content = snip["snippet"] as? String else { continue }
            let keyword = snip["keyword"] as? String ?? ""
            let uid = snip["uid"] as? String ?? UUID().uuidString
            let category = fileURL.deletingLastPathComponent().lastPathComponent
            if isSecretLike(name: name, keyword: keyword, content: content) {
                skipped += 1
                continue
            }
            out.append(SnippetItem(id: uid, name: name, keyword: keyword, content: content, category: category))
        }
        return (out, skipped)
    }
}

// MARK: - Path Navigator (`~/` or `/`)

public struct PathEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public let isDirectory: Bool

    public init(url: URL, isDirectory: Bool) {
        self.id = url.path
        self.name = url.lastPathComponent
        self.url = url
        self.isDirectory = isDirectory
    }
}

public nonisolated enum PathNavigator {
    public static func isPathQuery(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        return t == "~" || t.hasPrefix("~/") || t.hasPrefix("/")
    }

    public static func list(for rawQuery: String, limit: Int = 20) -> [PathEntry] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespaces)
        guard isPathQuery(trimmed) else { return [] }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let fm = FileManager.default

        let dirPath: String
        let filterPrefix: String
        var isDir: ObjCBool = false
        if trimmed.hasSuffix("/") || (fm.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue && trimmed == "~") {
            dirPath = expanded
            filterPrefix = ""
        } else {
            dirPath = (expanded as NSString).deletingLastPathComponent
            filterPrefix = (expanded as NSString).lastPathComponent.lowercased()
        }

        let showHidden = filterPrefix.hasPrefix(".")
        let dirURL = URL(fileURLWithPath: dirPath)
        guard let urls = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: showHidden ? [] : [.skipsHiddenFiles]
        ) else { return [] }

        var entries: [PathEntry] = []
        for url in urls {
            let name = url.lastPathComponent
            if !filterPrefix.isEmpty && !name.lowercased().hasPrefix(filterPrefix) { continue }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            entries.append(PathEntry(url: url, isDirectory: isDirectory))
        }
        entries.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return Array(entries.prefix(limit))
    }
}

// MARK: - Text Transforms (Base64 / URL / JSON)

public struct TextTransformResult: Equatable, Sendable {
    public let title: String
    public let input: String
    public let output: String
}

public nonisolated enum TextTransformer {
    public static func evaluate(_ raw: String) -> TextTransformResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let cmd = String(trimmed[..<space]).lowercased()
        let arg = String(trimmed[trimmed.index(after: space)...])
        guard !arg.isEmpty else { return nil }

        switch cmd {
        case "b64", "base64":
            let out = Data(arg.utf8).base64EncodedString()
            return TextTransformResult(title: "Base64 Encode", input: arg, output: out)
        case "b64d", "base64d":
            guard let data = Data(base64Encoded: arg.trimmingCharacters(in: .whitespaces)),
                  let out = String(data: data, encoding: .utf8) else { return nil }
            return TextTransformResult(title: "Base64 Decode", input: arg, output: out)
        case "url", "urlencode":
            guard let out = arg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
            return TextTransformResult(title: "URL Encode", input: arg, output: out)
        case "urld", "urldecode":
            guard let out = arg.removingPercentEncoding else { return nil }
            return TextTransformResult(title: "URL Decode", input: arg, output: out)
        case "json":
            guard let data = arg.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                  let out = String(data: pretty, encoding: .utf8) else { return nil }
            return TextTransformResult(title: "Format JSON", input: arg, output: out)
        default:
            return nil
        }
    }
}
