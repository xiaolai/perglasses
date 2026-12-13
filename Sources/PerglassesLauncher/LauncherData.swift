import Darwin
import Foundation

// MARK: - Synced JSON Models (Snippets, IPA/Unicode Symbols, Web Searches, 15-line Human Script Manifest)

public struct SnippetItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let keyword: String
    public let content: String
    public let category: String
    public let hotkey: String?
    public let autoPaste: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        keyword: String,
        content: String,
        category: String = "General",
        hotkey: String? = nil,
        autoPaste: Bool = true
    ) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.content = content
        self.category = category
        let trimmedHotkey = hotkey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hotkey = (trimmedHotkey?.isEmpty == false) ? trimmedHotkey : nil
        self.autoPaste = autoPaste
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, keyword, content, category, hotkey, autoPaste
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword) ?? ""
        content = try c.decode(String.self, forKey: .content)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "General"
        let rawHotkey = try c.decodeIfPresent(String.self, forKey: .hotkey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        hotkey = (rawHotkey?.isEmpty == false) ? rawHotkey : nil
        autoPaste = try c.decodeIfPresent(Bool.self, forKey: .autoPaste) ?? true
    }
}

/// Input source for declarative human-only hotkey/keyword actions (`actions.json`).
public enum ActionInputKind: String, Codable, CaseIterable, Equatable, Sendable {
    case none
    case query
    case selection
    case clipboard

    public var title: String {
        switch self {
        case .none: "None"
        case .query: "Query"
        case .selection: "Selection"
        case .clipboard: "Clipboard"
        }
    }
}

/// Declarative action kind for `actions.json` (strictly human-only — NEVER exposed to MCP).
public enum ActionKind: String, Codable, CaseIterable, Equatable, Sendable {
    case pasteSnippet
    case openPathOrApp
    case openURL
    case runScript
    case dictionaryLookup
    case openPicker

    public var title: String {
        switch self {
        case .pasteSnippet: "Paste Snippet"
        case .openPathOrApp: "Open Path / App"
        case .openURL: "Open URL"
        case .runScript: "Run Script"
        case .dictionaryLookup: "Dictionary Lookup"
        case .openPicker: "Open Picker"
        }
    }

    public var symbol: String {
        switch self {
        case .pasteSnippet: "doc.on.clipboard"
        case .openPathOrApp: "arrow.up.forward.app"
        case .openURL: "globe"
        case .runScript: "terminal"
        case .dictionaryLookup: "book.closed.fill"
        case .openPicker: "square.grid.2x2"
        }
    }
}

/// Synced declarative hotkey/keyword action stored in `actions.json` (human-only, NEVER exposed to MCP).
public struct LauncherAction: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let enabled: Bool
    public let hotkey: String?
    public let keyword: String?
    public let input: ActionInputKind
    public let action: ActionKind
    public let target: String
    public let autoPaste: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        enabled: Bool = true,
        hotkey: String? = nil,
        keyword: String? = nil,
        input: ActionInputKind = .none,
        action: ActionKind,
        target: String,
        autoPaste: Bool = true
    ) {
        self.id = id
        self.title = title
        self.enabled = enabled
        let trimmedHotkey = hotkey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hotkey = (trimmedHotkey?.isEmpty == false) ? trimmedHotkey : nil
        let trimmedKeyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyword = (trimmedKeyword?.isEmpty == false) ? trimmedKeyword : nil
        self.input = input
        self.action = action
        self.target = target
        self.autoPaste = autoPaste
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, enabled, hotkey, keyword, input, action, target, autoPaste
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let rawHotkey = try c.decodeIfPresent(String.self, forKey: .hotkey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        hotkey = (rawHotkey?.isEmpty == false) ? rawHotkey : nil
        let rawKeyword = try c.decodeIfPresent(String.self, forKey: .keyword)?.trimmingCharacters(in: .whitespacesAndNewlines)
        keyword = (rawKeyword?.isEmpty == false) ? rawKeyword : nil
        input = try c.decodeIfPresent(ActionInputKind.self, forKey: .input) ?? .none
        action = try c.decode(ActionKind.self, forKey: .action)
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        autoPaste = try c.decodeIfPresent(Bool.self, forKey: .autoPaste) ?? true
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
    public let aliases: [String]
    public let urlTemplate: String   // contains "{query}", strictly validated http:// or https://
    public let isFallback: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, keyword, aliases, urlTemplate, isFallback
    }

    public init?(
        id: String = UUID().uuidString,
        name: String,
        keyword: String,
        aliases: [String] = [],
        urlTemplate: String,
        isFallback: Bool = false
    ) {
        guard Self.isValidURLTemplate(urlTemplate) else { return nil }
        self.id = id
        self.name = name
        self.keyword = keyword
        self.aliases = aliases
        self.urlTemplate = urlTemplate
        self.isFallback = isFallback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        keyword = try c.decode(String.self, forKey: .keyword)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        urlTemplate = try c.decode(String.self, forKey: .urlTemplate)
        if let explicitFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) {
            isFallback = explicitFallback
        } else {
            // Legacy websearches.json migration: default Google / Google AI Mode to fallback enabled.
            isFallback = (id == "google" || id == "google-ai" || urlTemplate.contains("udm=50"))
        }
    }

    public var isGoogleAIMode: Bool {
        id == "google-ai" || urlTemplate.lowercased().contains("udm=50")
    }

    public func matchesKeyword(_ word: String) -> Bool {
        let lower = word.lowercased()
        if keyword.lowercased() == lower { return true }
        return aliases.contains { $0.lowercased() == lower }
    }

    /// Detects a direct http/https URL or bare domain (e.g. `claviger.pro`, `docs.swift.org/swift-book`).
    /// Strictly rejects non-http/https schemes (`javascript:`, `file:`, `data:`) and local paths.
    public static func directURL(from rawQuery: String) -> URL? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.hasPrefix(".") else {
            return nil
        }
        if trimmed.contains("://") {
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else {
                return nil
            }
            return url
        }
        // Reject other schemes like `javascript:alert(1)` or `mailto:foo@bar.com`
        if trimmed.contains(":") { return nil }
        let hostPart = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        let labels = hostPart.split(separator: ".")
        guard labels.count >= 2,
              !hostPart.hasPrefix("."), !hostPart.hasSuffix("."),
              let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ch in ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-") } }) else {
            return nil
        }
        guard let url = URL(string: "https://\(trimmed)"),
              let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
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

/// Manages synced JSON files in a selectable sync folder (`snippets.json`, `actions.json`, `symbols.json`, `websearches.json`, `manifest.json`).
public final class LauncherDataStore: @unchecked Sendable {
    public let syncDirectory: URL
    private let lock = NSLock()
    private(set) public var snippets: [SnippetItem] = []
    private(set) public var actions: [LauncherAction] = []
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
        let rawActions = Self.loadJSON([LauncherAction].self, at: syncDirectory.appendingPathComponent("actions.json"))
            ?? []
        let (loadedActions, healedActionIDs) = Self.deduplicateActionIDs(rawActions)
        if healedActionIDs {
            try? Self.writeJSON(loadedActions, to: syncDirectory.appendingPathComponent("actions.json"))
        }
        let loadedSymbols = Self.loadJSON([SymbolItem].self, at: syncDirectory.appendingPathComponent("symbols.json"))
            ?? Self.defaultSymbols
        let webURL = syncDirectory.appendingPathComponent("websearches.json")
        let loadedFromDisk = Self.loadJSON([WebSearchTemplate].self, at: webURL)
        let rawWeb = loadedFromDisk ?? Self.defaultWebSearches
        var validWeb = rawWeb.filter { WebSearchTemplate.isValidURLTemplate($0.urlTemplate) }
        if loadedFromDisk != nil, Self.backfillGoogleAIMode(&validWeb) {
            try? Self.writeJSON(validWeb, to: webURL)
        }
        let loadedScripts = Self.loadJSON([ScriptManifestEntry].self, at: syncDirectory.appendingPathComponent("manifest.json"))
            ?? []

        lock.withLock {
            snippets = loadedSnippets
            actions = loadedActions
            symbols = loadedSymbols
            webSearches = validWeb
            scripts = loadedScripts
        }
    }

    public func saveSnippets(_ items: [SnippetItem]) throws {
        try Self.writeJSON(items, to: syncDirectory.appendingPathComponent("snippets.json"))
        lock.withLock { snippets = items }
    }

    public func saveActions(_ items: [LauncherAction]) throws {
        let (deduped, _) = Self.deduplicateActionIDs(items)
        try Self.writeJSON(deduped, to: syncDirectory.appendingPathComponent("actions.json"))
        lock.withLock { actions = deduped }
    }

    /// Ensures every `LauncherAction` has a unique `id` so duplicated Alfred workflows never overwrite each other's hotkeys.
    public static func deduplicateActionIDs(_ items: [LauncherAction]) -> ([LauncherAction], Bool) {
        var reserved = Set(items.map(\.id))
        var emitted: Set<String> = []
        var changed = false
        var out: [LauncherAction] = []
        out.reserveCapacity(items.count)
        for item in items {
            if emitted.insert(item.id).inserted {
                out.append(item)
            } else {
                changed = true
                var suffix = 2
                var candidate = "\(item.id)-\(suffix)"
                while reserved.contains(candidate) || emitted.contains(candidate) {
                    suffix += 1
                    candidate = "\(item.id)-\(suffix)"
                }
                reserved.insert(candidate)
                emitted.insert(candidate)
                out.append(LauncherAction(
                    id: candidate,
                    title: item.title,
                    enabled: item.enabled,
                    hotkey: item.hotkey,
                    keyword: item.keyword,
                    input: item.input,
                    action: item.action,
                    target: item.target,
                    autoPaste: item.autoPaste
                ))
            }
        }
        return (out, changed)
    }

    public func matchActions(_ rawQuery: String, limit: Int = 8) -> [(action: LauncherAction, argument: String)] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        let firstWord = parts[0].lowercased()
        let arg = parts.count > 1 ? parts[1] : ""
        let lower = trimmed.lowercased()
        let list = lock.withLock { actions }
        var matched: [(LauncherAction, String)] = []
        for item in list where item.enabled {
            if let kw = item.keyword?.lowercased(), !kw.isEmpty {
                if kw == firstWord || kw.hasPrefix(firstWord) {
                    matched.append((item, arg))
                    continue
                }
            }
            if item.title.lowercased().contains(lower) {
                matched.append((item, ""))
            }
        }
        return Array(matched.prefix(limit))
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
        guard let template = list.first(where: { $0.matchesKeyword(keyword) }),
              let url = template.resolvedURL(for: arg) else { return nil }
        return (template, arg, url)
    }

    /// Enabled fallback web searches resolved for `rawQuery` (e.g. Google + Google AI Mode).
    public func fallbackWebSearches(for rawQuery: String) -> [(template: WebSearchTemplate, argument: String, url: URL)] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let list = lock.withLock { webSearches }
        return list.filter(\.isFallback).compactMap { template in
            guard let url = template.resolvedURL(for: trimmed) else { return nil }
            return (template, trimmed, url)
        }
    }

    /// Resolves instant `⌃↩` (Google) or `⌥↩` (Google AI Mode) URL for any non-empty query.
    public func quickWebSearchURL(for rawQuery: String, aiMode: Bool) -> (template: WebSearchTemplate, url: URL)? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let list = lock.withLock { webSearches }
        let preferred: WebSearchTemplate?
        if aiMode {
            preferred = list.first(where: \.isGoogleAIMode)
                ?? Self.defaultWebSearches.first(where: \.isGoogleAIMode)
        } else {
            preferred = list.first(where: { $0.id == "google" || $0.keyword.lowercased() == "g" })
                ?? Self.defaultWebSearches.first(where: { $0.id == "google" })
        }
        guard let template = preferred, let url = template.resolvedURL(for: trimmed) else { return nil }
        return (template, url)
    }

    /// Non-destructively backfills Google AI Mode (`ai`, `udm=50`) into existing user `websearches.json` files.
    @discardableResult
    public static func backfillGoogleAIMode(_ items: inout [WebSearchTemplate]) -> Bool {
        let alreadyPresent = items.contains {
            $0.isGoogleAIMode || $0.matchesKeyword("ai")
        }
        guard !alreadyPresent,
              let aiDefault = defaultWebSearches.first(where: \.isGoogleAIMode) else {
            return false
        }
        if let googleIdx = items.firstIndex(where: { $0.id == "google" || $0.keyword.lowercased() == "g" }) {
            items.insert(aiDefault, at: googleIdx + 1)
        } else {
            items.insert(aiDefault, at: 0)
        }
        return true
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
        WebSearchTemplate(id: "google", name: "Google", keyword: "g", urlTemplate: "https://www.google.com/search?q={query}", isFallback: true),
        WebSearchTemplate(id: "google-ai", name: "Google AI Mode", keyword: "ai", aliases: ["gai"], urlTemplate: "https://www.google.com/search?q={query}&udm=50", isFallback: true),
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
    private static let maxImportFileBytes: Int64 = 2 * 1024 * 1024

    private static let secretPatterns = [
        "sudo_password", "password", "passwd", "passphrase", "secret", "credential",
        "api_key", "apikey", "api-key", "access_token", "auth_token", "private_key",
        "private key", "bearer ", "sk-", "ghp_", "gho_", "github_pat_",
        "1password", "claviger", "keychain", "vault",
    ]

    /// Returns `true` if a snippet or workflow looks like a secret/credential (e.g. `SUDO_PASSWORD` or in a `Passwords` collection) and MUST be skipped.
    public static func isSecretLike(name: String, keyword: String, content: String, category: String = "") -> Bool {
        let combined = "\(category) \(name) \(keyword) \(content)".lowercased()
        return secretPatterns.contains { combined.contains($0) }
    }

    /// Reads a regular file safely using `O_RDONLY | O_NOFOLLOW` + `fstat` (eliminating lstat->open TOCTOU).
    private static func readNoFollowRegularFile(_ url: URL, containedIn canonicalRoot: String) -> Data? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard canonical.hasPrefix(canonicalRoot + "/") else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0 && Int64(st.st_size) <= maxImportFileBytes else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        return try? handle.read(upToCount: Int(maxImportFileBytes))
    }

    private static func isNoFollowDirectory(_ url: URL, containedIn canonicalRoot: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        let mode = st.st_mode & S_IFMT
        guard mode == S_IFDIR else { return false }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        return canonical == canonicalRoot || canonical.hasPrefix(canonicalRoot + "/")
    }

    /// Imports non-secret snippets from `Alfred.alfredpreferences/snippets/` JSON files.
    /// Rejects symlinks / out-of-tree files via `O_NOFOLLOW` + `fstat` and NEVER reads Alfred's clipboard DB or secret/password snippets or collections.
    public static func importSnippets(from alfredPreferencesURL: URL) -> (imported: [SnippetItem], skippedSecrets: Int) {
        let canonicalRoot = alfredPreferencesURL.resolvingSymlinksInPath().standardizedFileURL.path
        let snippetsDir = alfredPreferencesURL.appendingPathComponent("snippets")
        let canonicalSnippets = snippetsDir.resolvingSymlinksInPath().standardizedFileURL.path
        guard isNoFollowDirectory(snippetsDir, containedIn: canonicalRoot),
              let enumerator = FileManager.default.enumerator(
                  at: snippetsDir,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return ([], 0)
        }
        var out: [SnippetItem] = []
        var skipped = 0
        for case let fileURL as URL in enumerator {
            // Do not descend into symbolic-link subdirectories
            var dirStat = stat()
            if Darwin.lstat(fileURL.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFLNK {
                enumerator.skipDescendants()
                continue
            }
            guard fileURL.pathExtension.lowercased() == "json",
                  let data = readNoFollowRegularFile(fileURL, containedIn: canonicalRoot),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let snip = obj["alfredsnippet"] as? [String: Any],
                  let name = snip["name"] as? String,
                  let content = snip["snippet"] as? String else { continue }
            let keyword = snip["keyword"] as? String ?? ""
            let uid = snip["uid"] as? String ?? UUID().uuidString
            let category = fileURL.deletingLastPathComponent().lastPathComponent
            // Filter against the ENTIRE relative path under snippets/ so nested Passwords/... folders are always caught.
            let relPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                .replacingOccurrences(of: canonicalSnippets + "/", with: "")
            if isSecretLike(name: name, keyword: keyword, content: content, category: "\(category) \(relPath)") {
                skipped += 1
                continue
            }
            out.append(SnippetItem(id: uid, name: name, keyword: keyword, content: content, category: category))
        }
        return (out, skipped)
    }

    /// Imports safe, non-secret Alfred workflows from `Alfred.alfredpreferences/workflows/*/info.plist`.
    /// Rejects symlinks / out-of-tree plists via `O_NOFOLLOW` + `fstat`, rejects unsafe inline `{query}` shell interpolation scripts,
    /// and strictly skips any workflow whose title, category, description, keyword, or payload matches `isSecretLike`.
    public static func importWorkflows(
        from alfredPreferencesURL: URL
    ) -> (actions: [LauncherAction], skippedSecrets: Int, skippedUnsupported: Int) {
        let canonicalRoot = alfredPreferencesURL.resolvingSymlinksInPath().standardizedFileURL.path
        let workflowsDir = alfredPreferencesURL.appendingPathComponent("workflows")
        guard isNoFollowDirectory(workflowsDir, containedIn: canonicalRoot),
              let children = try? FileManager.default.contentsOfDirectory(
                  at: workflowsDir,
                  includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return ([], 0, 0)
        }

        var actions: [LauncherAction] = []
        var skippedSecrets = 0
        var skippedUnsupported = 0

        for dir in children {
            guard isNoFollowDirectory(dir, containedIn: canonicalRoot) else { continue }
            let plistURL = dir.appendingPathComponent("info.plist")
            guard let data = readNoFollowRegularFile(plistURL, containedIn: canonicalRoot),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            let workflowName = (plist["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? dir.lastPathComponent
            let workflowDesc = (plist["description"] as? String) ?? ""
            let workflowBundle = (plist["bundleid"] as? String) ?? ""
            let workflowCategory = (plist["category"] as? String) ?? ""
            let disabled = (plist["disabled"] as? Bool) ?? false
            guard let objects = plist["objects"] as? [[String: Any]] else {
                skippedUnsupported += 1
                continue
            }
            let connections = plist["connections"] as? [String: [[String: Any]]] ?? [:]
            var objectsByUID: [String: [String: Any]] = [:]
            for obj in objects {
                if let uid = obj["uid"] as? String { objectsByUID[uid] = obj }
            }

            var foundInWorkflow = false
            for obj in objects {
                guard let type = obj["type"] as? String,
                      let uid = obj["uid"] as? String,
                      let config = obj["config"] as? [String: Any] else { continue }

                let hotkeySpec: String?
                let keyword: String?
                let inputKind: ActionInputKind

                if type == "alfred.workflow.trigger.hotkey" {
                    let code = config["hotkey"] as? Int ?? -1
                    let mod = config["hotmod"] as? Int ?? 0
                    hotkeySpec = keySpec(keyCode: code, cocoaModifiers: mod)
                    keyword = nil
                    let argumentMode = config["argument"] as? Int ?? 0
                    inputKind = argumentMode == 1 ? .selection : (argumentMode == 2 ? .clipboard : .none)
                } else if type == "alfred.workflow.input.keyword" {
                    hotkeySpec = nil
                    keyword = (config["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let argType = config["argumenttype"] as? Int ?? 2
                    inputKind = argType == 2 ? .none : .query
                } else {
                    continue
                }

                let triggerMeta = "\(config["title"] as? String ?? "") \(config["subtext"] as? String ?? "")"
                let downstreamEdges = connections[uid] ?? []
                for edge in downstreamEdges {
                    guard let destUID = edge["destinationuid"] as? String,
                          let dest = objectsByUID[destUID],
                          let destType = dest["type"] as? String,
                          let destConfig = dest["config"] as? [String: Any] else { continue }

                    let mapped: (kind: ActionKind, target: String, autoPaste: Bool)?
                    switch destType {
                    case "alfred.workflow.output.clipboard":
                        let text = destConfig["clipboardtext"] as? String ?? ""
                        let autopaste = destConfig["autopaste"] as? Bool ?? true
                        mapped = text.isEmpty ? nil : (.pasteSnippet, text, autopaste)
                    case "alfred.workflow.action.launchfiles", "alfred.workflow.action.openfile":
                        let paths = (destConfig["paths"] as? [String])?.first
                            ?? (destConfig["sourcefile"] as? String) ?? ""
                        mapped = paths.isEmpty ? nil : (.openPathOrApp, paths, false)
                    case "alfred.workflow.action.openurl":
                        let urlStr = destConfig["url"] as? String ?? ""
                        mapped = WebSearchTemplate.isValidURLTemplate(urlStr) ? (.openURL, urlStr, false) : nil
                    case "alfred.workflow.action.script":
                        let script = (destConfig["script"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        // Alfred scriptargtype: 1 == argv ($1), 0 == inline {query} interpolation (unsafe for shell injection).
                        let argType = destConfig["scriptargtype"] as? Int ?? 0
                        let usesUnsafeInlineQuery = (argType == 0) && (inputKind != .none || script.contains("{query}"))
                        mapped = (script.isEmpty || usesUnsafeInlineQuery) ? nil : (.runScript, script, false)
                    default:
                        mapped = nil
                    }

                    guard let mapped else { continue }
                    let destMeta = "\(destConfig["title"] as? String ?? "") \(destConfig["subtext"] as? String ?? "")"
                    let meta = "\(workflowCategory) \(workflowDesc) \(workflowBundle) \(triggerMeta) \(destMeta)"
                    if isSecretLike(name: workflowName, keyword: keyword ?? "", content: mapped.target, category: meta) {
                        skippedSecrets += 1
                        foundInWorkflow = true
                        continue
                    }
                    let workflowDirID = dir.lastPathComponent
                    let actionID = "alfred-\(workflowDirID)-\(uid)-\(destUID)"
                    actions.append(LauncherAction(
                        id: actionID,
                        title: workflowName,
                        enabled: !disabled,
                        hotkey: hotkeySpec,
                        keyword: keyword,
                        input: inputKind,
                        action: mapped.kind,
                        target: mapped.target,
                        autoPaste: mapped.autoPaste
                    ))
                    foundInWorkflow = true
                }
            }
            if !foundInWorkflow {
                skippedUnsupported += 1
            }
        }

        return (actions, skippedSecrets, skippedUnsupported)
    }

    /// Maps an Apple virtual keyCode + Cocoa modifier mask (as used by Alfred & Rectangle plists) to a canonical KeyCombo spec.
    public static func keySpec(keyCode: Int, cocoaModifiers: Int) -> String? {
        guard let keyName = virtualKeyNames[keyCode] else { return nil }
        var parts: [String] = []
        if cocoaModifiers & (1 << 18) != 0 { parts.append("ctrl") }
        if cocoaModifiers & (1 << 19) != 0 { parts.append("opt") }
        if cocoaModifiers & (1 << 17) != 0 { parts.append("shift") }
        if cocoaModifiers & (1 << 20) != 0 { parts.append("cmd") }
        let isFunctionKey = keyName.hasPrefix("f") && keyName.count >= 2 && Int(keyName.dropFirst()) != nil
        guard !parts.isEmpty || isFunctionKey else { return nil }
        parts.append(keyName)
        return parts.joined(separator: "+")
    }

    private static let virtualKeyNames: [Int: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "equal", 25: "9", 26: "7", 27: "minus",
        28: "8", 29: "0", 30: "bracketright", 31: "o", 32: "u", 33: "bracketleft", 34: "i",
        35: "p", 36: "return", 37: "l", 38: "j", 39: "quote", 40: "k", 41: "semicolon",
        42: "backslash", 43: "comma", 44: "slash", 45: "n", 46: "m", 47: "period", 48: "tab",
        49: "space", 50: "grave", 51: "delete", 53: "escape", 76: "return",
        96: "f5", 97: "f6", 98: "f7", 99: "f3", 100: "f8", 101: "f9", 103: "f11",
        109: "f10", 111: "f12", 117: "forwarddelete", 118: "f4", 120: "f2", 122: "f1",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]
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
