import Foundation
import Security

/// Supported LLM backends for ephemeral System-2 Recipe Synthesis (`⌘↵` / `? `).
public enum SynthesisProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case offline
    case legiod
    case ollama
    case openai
    case gemini

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .offline: "Offline Compiler Only"
        case .legiod: "Gravitas / Legiod (Local :8787)"
        case .ollama: "Ollama (Local)"
        case .openai: "OpenAI-Compatible"
        case .gemini: "Google Gemini"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .offline: ""
        case .legiod: "http://127.0.0.1:8787/v1"
        case .ollama: "http://127.0.0.1:11434/v1"
        case .openai: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        }
    }

    public var defaultModel: String {
        switch self {
        case .offline: "deterministic-v1"
        case .legiod: "auto"
        case .ollama: "qwen2.5:7b"
        case .openai: "gpt-4o-mini"
        case .gemini: "gemini-2.5-flash"
        }
    }

    public var requiresAPIKey: Bool {
        self == .openai || self == .gemini
    }
}

/// Non-secret configuration stored in `UserDefaults` (API keys live strictly in macOS Keychain).
public struct SynthesisConfig: Equatable, Sendable {
    public var provider: SynthesisProvider
    public var baseURL: String
    public var model: String

    public init(
        provider: SynthesisProvider = .offline,
        baseURL: String? = nil,
        model: String? = nil
    ) {
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.model = model ?? provider.defaultModel
    }

    public static func load(from defaults: UserDefaults = .standard) -> SynthesisConfig {
        let raw = defaults.string(forKey: "synthesisProvider") ?? SynthesisProvider.offline.rawValue
        let provider = SynthesisProvider(rawValue: raw) ?? .offline
        let baseURL = defaults.string(forKey: "synthesisBaseURL") ?? provider.defaultBaseURL
        let model = defaults.string(forKey: "synthesisModel") ?? provider.defaultModel
        return SynthesisConfig(provider: provider, baseURL: baseURL, model: model)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(provider.rawValue, forKey: "synthesisProvider")
        defaults.set(baseURL, forKey: "synthesisBaseURL")
        defaults.set(model, forKey: "synthesisModel")
    }
}

/// Keychain-only API key storage (`com.perglasses.app.synthesis`). Zero secrets in UserDefaults, logs, or JSON.
public nonisolated enum SynthesisKeychain {
    public static let service = "com.perglasses.app.synthesis"

    public static func saveAPIKey(_ key: String, for provider: SynthesisProvider) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteAPIKey(for: provider)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public static func loadAPIKey(for provider: SynthesisProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    public static func deleteAPIKey(for provider: SynthesisProvider) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Result of synthesizing a user intent into an unapproved, dry-run-ready `RecipeIR`.
public struct SynthesisResult: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        case llm
        case offlineCompiler
    }

    public let intent: String
    public let recipe: RecipeIR
    public let dryRunPlan: RecipeDryRunPlan
    public let source: Source
    public let note: String?

    public init(intent: String, recipe: RecipeIR, dryRunPlan: RecipeDryRunPlan, source: Source, note: String?) {
        self.intent = intent
        self.recipe = recipe
        self.dryRunPlan = dryRunPlan
        self.source = source
        self.note = note
    }
}

/// Deterministic `<5ms` zero-network intent compiler so offline usage and unit tests work out of the box.
public nonisolated enum OfflineIntentCompiler {
    public static func compile(intent rawIntent: String, context: ContextPacket) -> RecipeIR {
        let intent = rawIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = intent.lowercased()
        let stableID = "flow-\(UUID().uuidString.prefix(8).lowercased())"
        let spokenHotkey = extractSpokenHotkey(from: lower)

        // 0. Natural voice/text paste-text workflow ("option command 7 pastes alice@example.com" / "press opt+cmd+7 to paste ...")
        if let pasteText = extractPastePayload(from: intent) {
            let shortName = pasteText.count > 28 ? "Paste \(pasteText.prefix(28))…" : "Paste \(pasteText)"
            return RecipeIR(
                id: stableID,
                name: shortName,
                keyword: nil,
                hotkey: spokenHotkey,
                requiredContext: [],
                steps: [.pasteText(template: pasteText, autoPaste: true)]
            )
        }

        // 0.5. Natural web / Google AI Mode search ("search <X> on google" / "ask google ai about <X>")
        if let (name, urlTemplate) = matchWebSearchIntent(intent: intent, lower: lower) {
            return RecipeIR(
                id: stableID,
                name: name,
                keyword: nil,
                hotkey: spokenHotkey,
                requiredContext: [],
                steps: [.openURL(template: urlTemplate)]
            )
        }

        // 1. Window management intents
        if let winAction = matchWindowAction(lower) {
            return RecipeIR(
                id: stableID,
                name: winAction.title,
                keyword: nil,
                hotkey: spokenHotkey,
                requiredContext: [.readFrontmostApp],
                steps: [.windowAction(action: winAction)]
            )
        }

        // 2. Text transform intents (+ auto-paste)
        if let (mode, label) = matchTextTransform(lower) {
            let useClipboard = lower.contains("clipboard") || (context.selectionHandle == nil && context.clipboardHandle != nil)
            let req: ContextRequirement = useClipboard ? .readClipboard : .readSelection
            let inputTemplate = useClipboard ? "{{clipboard}}" : "{{selection}}"
            return RecipeIR(
                id: stableID,
                name: label,
                keyword: nil,
                hotkey: nil,
                requiredContext: [req],
                steps: [
                    .transformText(mode: mode, input: inputTemplate),
                    .pasteText(template: "{{last}}", autoPaste: true),
                ]
            )
        }

        // 3. File move intents ("move ... to ~/Desktop" / "~/Downloads" / "~/Documents/...")
        if (lower.hasPrefix("move ") || lower.contains(" move ")) && lower.contains(" to ") {
            if let range = lower.range(of: " to ", options: .backwards) {
                let destRaw = String(intent[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let dest = normalizeDestination(destRaw)
                return RecipeIR(
                    id: stableID,
                    name: "Move Selection to \((dest as NSString).lastPathComponent)",
                    keyword: nil,
                    hotkey: nil,
                    requiredContext: [.readFinderSelection],
                    steps: [.moveOrRenameFile(source: "{{finder.first}}", destination: dest, createParents: true)]
                )
            }
        }

        // 4. Open URL or App/Path intents
        if lower.hasPrefix("open ") {
            let target = String(intent.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
                return RecipeIR(
                    id: stableID,
                    name: "Open \(URL(string: target)?.host ?? target)",
                    requiredContext: [],
                    steps: [.openURL(template: target)]
                )
            }
            if target.hasPrefix("~/") || target.hasPrefix("/") {
                return RecipeIR(
                    id: stableID,
                    name: "Open \((target as NSString).lastPathComponent)",
                    requiredContext: [],
                    steps: [.openPathOrApp(path: target, revealInFinder: false)]
                )
            }
            let appPath = "/Applications/\(target).app"
            return RecipeIR(
                id: stableID,
                name: "Open \(target)",
                requiredContext: [],
                steps: [.openPathOrApp(path: appPath, revealInFinder: false)]
            )
        }

        // 5. Dictionary lookup intents
        if lower.hasPrefix("define ") {
            let word = String(intent.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            return RecipeIR(
                id: stableID,
                name: "Define \(word.isEmpty ? "Selection" : word)",
                requiredContext: word.isEmpty ? [.readSelection] : [],
                steps: [.dictionaryLookup(query: word.isEmpty ? "{{selection}}" : word)]
            )
        }

        // 6. Local index search intents
        if lower.hasPrefix("search ") || lower.hasPrefix("find ") {
            let prefixLen = lower.hasPrefix("search ") ? 7 : 5
            let query = String(intent.dropFirst(prefixLen)).trimmingCharacters(in: .whitespacesAndNewlines)
            return RecipeIR(
                id: stableID,
                name: "Search “\(query)”",
                requiredContext: [],
                steps: [.searchIndex(query: query, kind: nil)]
            )
        }

        // 7. Semantic AI verb intents (shorter, rewrite, translate, summarize, polish, explain) — T2, visibly badged AI
        let aiKeywords = ["shorter", "shorten", "rewrite", "translate", "summarize", "summary", "polish", "explain", "fix grammar", "tone"]
        if aiKeywords.contains(where: { lower.contains($0) }) {
            let useClipboard = lower.contains("clipboard") || (context.selectionHandle == nil && context.clipboardHandle != nil)
            let req: ContextRequirement = useClipboard ? .readClipboard : .readSelection
            let inputTemplate = useClipboard ? "{{clipboard}}" : "{{selection}}"
            let title = intent.prefix(44)
            return RecipeIR(
                id: stableID,
                name: String(title),
                requiredContext: [req],
                steps: [.aiVerb(instruction: intent, inputTemplate: inputTemplate, outputTarget: "paste")]
            )
        }

        // Default: safe T0 local search fallback
        return RecipeIR(
            id: stableID,
            name: intent.isEmpty ? "Quick Search" : "Search “\(String(intent.prefix(40)))”",
            requiredContext: [],
            steps: [.searchIndex(query: intent, kind: nil)]
        )
    }

    private static func matchWindowAction(_ lower: String) -> WindowAction? {
        let pairs: [(WindowAction, [String])] = [
            (.leftHalf, ["left half", "snap left", "tile left", "window left"]),
            (.rightHalf, ["right half", "snap right", "tile right", "window right"]),
            (.topHalf, ["top half", "snap top"]),
            (.bottomHalf, ["bottom half", "snap bottom"]),
            (.topLeft, ["top left"]),
            (.topRight, ["top right"]),
            (.bottomLeft, ["bottom left"]),
            (.bottomRight, ["bottom right"]),
            (.firstThird, ["first third", "left third"]),
            (.centerThird, ["center third", "middle third"]),
            (.lastThird, ["last third", "right third"]),
            (.firstTwoThirds, ["first two thirds"]),
            (.lastTwoThirds, ["last two thirds"]),
            (.almostMaximize, ["almost maximize"]),
            (.maximize, ["maximize", "full screen window", "expand window"]),
            (.center, ["center window", "snap center", "center"]),
            (.nextDisplay, ["next display", "next monitor", "next screen"]),
            (.previousDisplay, ["previous display", "prev display", "previous monitor"]),
            (.restore, ["restore window", "undo window"]),
        ]
        for (action, phrases) in pairs {
            if phrases.contains(where: { lower.contains($0) }) {
                return action
            }
        }
        return nil
    }

    private static func matchTextTransform(_ lower: String) -> (String, String)? {
        if lower.contains("uppercase") || lower.contains("all caps") { return ("uppercase", "Uppercase Text") }
        if lower.contains("lowercase") { return ("lowercase", "Lowercase Text") }
        if lower.contains("titlecase") || lower.contains("title case") { return ("titlecase", "Title Case Text") }
        if lower.contains("trim") { return ("trim", "Trim Whitespace") }
        if lower.contains("slug") { return ("slug", "Slugify Text") }
        if lower.contains("pretty json") || lower.contains("format json") { return ("jsonPretty", "Format JSON") }
        if lower.contains("strip markdown") || lower.contains("plain text") { return ("stripMarkdown", "Strip Markdown") }
        return nil
    }

    /// Extracts a canonical hotkey spec from spoken or typed phrases like
    /// "option command 7", "press ctrl+opt+left", or "shift command space".
    public static func extractSpokenHotkey(from lower: String) -> String? {
        let normalized = lower
            .replacingOccurrences(of: "+", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let rawTokens = normalized.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "." })
            .map(String.init)
        let modMap: [String: String] = [
            "ctrl": "ctrl", "control": "ctrl", "ctl": "ctrl",
            "opt": "opt", "option": "opt", "alt": "opt",
            "shift": "shift",
            "cmd": "cmd", "command": "cmd", "meta": "cmd",
        ]
        let keyAlias: [String: String] = [
            "space": "space", "return": "return", "enter": "return", "tab": "tab",
            "left": "left", "right": "right", "up": "up", "down": "down",
            "backslash": "backslash", "slash": "slash", "delete": "delete",
            "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4",
            "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
        ]
        var idx = 0
        while idx < rawTokens.count {
            var mods: [String] = []
            var j = idx
            while j < rawTokens.count, let m = modMap[rawTokens[j]] {
                if !mods.contains(m) { mods.append(m) }
                j += 1
            }
            if !mods.isEmpty, j < rawTokens.count {
                let candidate = rawTokens[j]
                let key: String?
                if let mapped = keyAlias[candidate] {
                    key = mapped
                } else if candidate.count == 1, let ch = candidate.first, ch.isASCII && (ch.isLetter || ch.isNumber) {
                    key = candidate
                } else {
                    key = nil
                }
                if let key {
                    let ordered = ["ctrl", "opt", "shift", "cmd"].filter { mods.contains($0) }
                    return (ordered + [key]).joined(separator: "+")
                }
            }
            idx += 1
        }
        return nil
    }

    private static func extractPastePayload(from intent: String) -> String? {
        let lower = intent.lowercased()
        let markers = ["to paste ", "pastes ", "paste ", "types ", "type ", "insert "]
        for marker in markers {
            if let range = lower.range(of: marker) {
                var payload = String(intent[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if (payload.hasPrefix("\"") && payload.hasSuffix("\""))
                    || (payload.hasPrefix("'") && payload.hasSuffix("'")) {
                    payload = String(payload.dropFirst().dropLast())
                }
                if !payload.isEmpty { return payload }
            }
        }
        return nil
    }

    private static func matchWebSearchIntent(intent: String, lower: String) -> (String, String)? {
        if lower.contains("google ai") || lower.contains("ai mode") {
            let cleaned = intent
                .replacingOccurrences(of: "ask google ai about ", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "ask google ai ", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "on google ai mode", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "with google ai", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let q = cleaned.isEmpty ? "{query}" : cleaned
            let encoded = q == "{query}" ? "{query}" : (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)
            return ("Ask Google AI: \(q == "{query}" ? "Query" : String(q.prefix(32)))",
                    "https://www.google.com/search?q=\(encoded)&udm=50")
        }
        if lower.contains(" on google") || lower.hasPrefix("google ") {
            let cleaned = intent
                .replacingOccurrences(of: "search ", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: " on google", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "google ", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let q = cleaned.isEmpty ? "{query}" : cleaned
            let encoded = q == "{query}" ? "{query}" : (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)
            return ("Search Google: \(q == "{query}" ? "Query" : String(q.prefix(32)))",
                    "https://www.google.com/search?q=\(encoded)")
        }
        return nil
    }

    private static func normalizeDestination(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if cleaned.hasPrefix("~/") || cleaned.hasPrefix("/") { return cleaned }
        switch cleaned.lowercased() {
        case "desktop": return "~/Desktop"
        case "downloads": return "~/Downloads"
        case "documents": return "~/Documents"
        default: return "~/\(cleaned)"
        }
    }
}

/// Provider-agnostic System-2 Recipe Synthesis Engine with deterministic offline fallback.
public final class SynthesisEngine: Sendable {
    public init() {}

    /// Synthesizes an unapproved `RecipeIR` and computes its pre-run `RecipeDryRunPlan`.
    /// Falls back cleanly to `OfflineIntentCompiler` when configured offline, missing API key, or network unavailable.
    public func synthesize(
        intent: String,
        context: ContextPacket,
        config: SynthesisConfig,
        executor: RecipeExecutor
    ) async -> SynthesisResult {
        if config.provider != .offline {
            if let llmRecipe = try? await synthesizeViaLLM(intent: intent, context: context, config: config) {
                let sanitized = llmRecipe.strippingApproval()
                let plan = await executor.dryRun(recipe: sanitized, context: context)
                return SynthesisResult(
                    intent: intent,
                    recipe: sanitized,
                    dryRunPlan: plan,
                    source: .llm,
                    note: "Synthesized via \(config.provider.title) (\(config.model))"
                )
            }
        }

        let compiled = OfflineIntentCompiler.compile(intent: intent, context: context).strippingApproval()
        let plan = await executor.dryRun(recipe: compiled, context: context)
        let note = config.provider == .offline
            ? "Compiled locally (<5ms offline)"
            : "Compiled locally (fallback from \(config.provider.title))"
        return SynthesisResult(
            intent: intent,
            recipe: compiled,
            dryRunPlan: plan,
            source: .offlineCompiler,
            note: note
        )
    }

    /// Executes an `.aiVerb` step using the configured provider (or deterministic local fallback if offline).
    public func executeAIVerb(instruction: String, input: String, config: SynthesisConfig) async throws -> String {
        guard config.provider != .offline else {
            return input.isEmpty ? instruction : input
        }
        let systemPrompt = "Follow the user's editing instruction on the provided text. Return ONLY the resulting text with no commentary."
        let userPrompt = "Instruction: \(instruction)\n\nText:\n\(input)"
        if let reply = try await callTextCompletion(system: systemPrompt, user: userPrompt, config: config) {
            return reply.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return input
    }

    /// Validates an LLM endpoint URL before attaching any credentials or request body.
    /// Enforces `https://` for all remote providers (`openai`, `gemini`, remote `ollama`) and permits
    /// plaintext `http://` EXCLUSIVELY for exact loopback Ollama hosts (`127.0.0.1`, `localhost`, `::1`).
    public static func validatedEndpointURL(
        baseURL: String,
        pathSuffix: String,
        provider: SynthesisProvider
    ) -> URL? {
        guard provider != .offline else { return nil }
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty,
              let components = URLComponents(string: trimmedBase),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host, !rawHost.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            return nil
        }

        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        let isExactLoopback = host == "127.0.0.1" || host == "localhost" || host == "::1"
        switch provider {
        case .offline:
            return nil
        case .ollama, .legiod:
            guard scheme == "https" || (scheme == "http" && isExactLoopback) else { return nil }
        case .openai, .gemini:
            guard scheme == "https" else { return nil }
        }

        var full = components
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let suffix = pathSuffix.hasPrefix("/") ? String(pathSuffix.dropFirst()) : pathSuffix
        full.path = basePath.isEmpty ? "/\(suffix)" : "/\(basePath)/\(suffix)"
        guard let url = full.url,
              let urlHost = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased(),
              urlHost == host,
              url.scheme?.lowercased() == scheme else {
            return nil
        }
        return url
    }

    /// Validates and sanitizes an LLM-synthesized recipe against the strict synthesis allowlist:
    /// - Rejects `.runSignedScript` completely (synthesis must never emit arbitrary CLI execution).
    /// - Runs `RecipeValidator.validate` (path traversal, URL schemes, transform modes, secrets).
    /// - Strips `approvedDigest`, `lastRunAt`, and normalizes `declaredTier` to `computedTier()`.
    /// - Strips `.readClipboard` when `context.clipboardConcealed` is true.
    public static func validateSynthesizedRecipe(_ raw: RecipeIR, context: ContextPacket) throws -> RecipeIR {
        for step in raw.steps {
            if case .runSignedScript = step {
                throw RecipeValidationError.bannedShellExecutable("runSignedScript-disallowed-in-synthesis")
            }
            if case .brokerControlAction = step {
                throw RecipeValidationError.invalidBrokerControlAction("brokerControlAction-disallowed-in-synthesis")
            }
        }
        var cleaned = RecipeIR(
            schemaVersion: raw.schemaVersion,
            id: "synth-\(UUID().uuidString.prefix(8).lowercased())",
            name: raw.name,
            keyword: raw.keyword,
            hotkey: raw.hotkey,
            requiredContext: Set(raw.requiredContext),
            steps: raw.steps,
            declaredTier: raw.computedTier(),
            approvedDigest: nil,
            lastRunAt: nil
        )
        if context.clipboardConcealed {
            cleaned.requiredContext.removeAll { $0 == .readClipboard }
        }
        try RecipeValidator.validate(cleaned)
        return cleaned
    }

    // MARK: - Provider HTTP Calls (OpenAI-Compatible / Ollama / Gemini)

    private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Never forward API credentials or prompts across HTTP redirects (prevents HTTPS->HTTP downgrade & SSRF).
            completionHandler(nil)
        }
    }

    private static let noRedirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 25
        return URLSession(configuration: cfg, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }()

    private func synthesizeViaLLM(intent: String, context: ContextPacket, config: SynthesisConfig) async throws -> RecipeIR? {
        let contextSummary = context.pillSummaries.joined(separator: ", ")
        let systemPrompt = """
        You compile a user's desktop intent into a single valid JSON object matching Perglasses RecipeIR v1.
        Return ONLY raw JSON (no markdown fences). Allowed steps:
        pasteText(template,autoPaste), openPathOrApp(path,revealInFinder), openURL(template),
        moveOrRenameFile(source,destination,createParents), windowAction(action), dictionaryLookup(query),
        searchIndex(query,kind), transformText(mode,input), notify(title,body), aiVerb(instruction,inputTemplate,outputTarget).
        NEVER emit runSignedScript or shells (sh/bash/zsh/osascript/python). Set schemaVersion=1, approvedDigest=null.
        """
        let userPrompt = "Intent: \(intent)\nContext pills: \(contextSummary)"
        guard let raw = try await callTextCompletion(system: systemPrompt, user: userPrompt, config: config) else {
            return nil
        }
        let cleaned = Self.stripCodeFences(raw)
        guard let data = cleaned.data(using: .utf8),
              let recipe = try? JSONDecoder().decode(RecipeIR.self, from: data) else {
            return nil
        }
        return try Self.validateSynthesizedRecipe(recipe, context: context)
    }

    private func callTextCompletion(system: String, user: String, config: SynthesisConfig) async throws -> String? {
        let apiKey = SynthesisKeychain.loadAPIKey(for: config.provider)
        if config.provider.requiresAPIKey, (apiKey == nil || apiKey?.isEmpty == true) {
            return nil
        }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }

        switch config.provider {
        case .offline:
            return nil
        case .legiod, .ollama, .openai:
            guard let url = Self.validatedEndpointURL(
                baseURL: config.baseURL,
                pathSuffix: "chat/completions",
                provider: config.provider
            ) else { return nil }
            let timeout: TimeInterval = (config.provider == .legiod) ? 8 : 20
            var req = URLRequest(url: url, timeoutInterval: timeout)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let apiKey, !apiKey.isEmpty {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            let body: [String: Any] = [
                "model": model,
                "temperature": 0.1,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await Self.noRedirectSession.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { return nil }
            return content
        case .gemini:
            // Reject path-control characters in model identifier before constructing Gemini endpoint path.
            guard !model.contains("/"), !model.contains("?"), !model.contains("#"), !model.contains(".."),
                  let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let apiKey,
                  let url = Self.validatedEndpointURL(
                      baseURL: config.baseURL,
                      pathSuffix: "models/\(encodedModel):generateContent",
                      provider: .gemini
                  ) else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["parts": [["text": user]]]],
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await Self.noRedirectSession.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = obj["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let text = parts.first?["text"] as? String else { return nil }
            return text
        }
    }

    private static func stripCodeFences(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
