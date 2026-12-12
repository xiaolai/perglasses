import CryptoKit
import Foundation

/// Risk and reversibility classification for `RecipeIR` steps.
public enum CapabilityTier: Int, Codable, Comparable, CaseIterable, Sendable {
    case t0ReadOnly = 0               // searchIndex, dictionaryLookup, transformText, notify
    case t1ReversibleLocal = 1        // pasteText, openPathOrApp, openURL, moveOrRenameFile, windowAction
    case t2DestructiveOrExternal = 2  // runSignedScript (sealed argv), aiVerb (external network)
    case t3InteractiveOSUI = 3        // broker-gated AX UI interaction (explicit ControlClient per-app grant)

    public static func < (lhs: CapabilityTier, rhs: CapabilityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var badgeTitle: String {
        switch self {
        case .t0ReadOnly: "T0 Safe"
        case .t1ReversibleLocal: "T1 Undoable"
        case .t2DestructiveOrExternal: "T2 Confirm"
        case .t3InteractiveOSUI: "T3 OS Grant"
        }
    }
}

/// Declarative, typed step primitives for compiled Perglasses Recipes (human-only, NEVER exposed to MCP).
public enum RecipeStep: Codable, Equatable, Sendable {
    case pasteText(template: String, autoPaste: Bool)
    case openPathOrApp(path: String, revealInFinder: Bool)
    case openURL(template: String) // http/https only via WebSearchTemplate.isValidURLTemplate
    case moveOrRenameFile(source: String, destination: String, createParents: Bool)
    case windowAction(action: WindowAction)
    case dictionaryLookup(query: String)
    case searchIndex(query: String, kind: String?)
    case transformText(mode: String, input: String) // uppercase, lowercase, titlecase, trim, slug, jsonPretty, stripMarkdown
    case notify(title: String, body: String)
    case aiVerb(instruction: String, inputTemplate: String, outputTarget: String) // "paste" | "clipboard" | "preview"
    case runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) // T2 sealed argv escape hatch

    public var capabilityTier: CapabilityTier {
        switch self {
        case .dictionaryLookup, .searchIndex, .transformText, .notify:
            return .t0ReadOnly
        case .pasteText, .openPathOrApp, .openURL, .moveOrRenameFile, .windowAction:
            return .t1ReversibleLocal
        case .aiVerb, .runSignedScript:
            return .t2DestructiveOrExternal
        }
    }

    public var isAIVerb: Bool {
        if case .aiVerb = self { return true }
        return false
    }

    public var isUndoableT1: Bool {
        switch self {
        case .moveOrRenameFile, .windowAction, .pasteText:
            return true
        default:
            return false
        }
    }
}

/// Compile-once, SHA-256-pinned declarative Reflex Recipe.
public struct RecipeIR: Identifiable, Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public var name: String
    public var keyword: String?
    public var hotkey: String?
    public var requiredContext: [ContextRequirement]
    public var steps: [RecipeStep]
    public var declaredTier: CapabilityTier
    public var approvedDigest: String?
    public var lastRunAt: Date?

    public init(
        schemaVersion: Int = RecipeIR.currentSchemaVersion,
        id: String = UUID().uuidString,
        name: String,
        keyword: String? = nil,
        hotkey: String? = nil,
        requiredContext: Set<ContextRequirement> = [],
        steps: [RecipeStep],
        declaredTier: CapabilityTier? = nil,
        approvedDigest: String? = nil,
        lastRunAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        let kw = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyword = (kw?.isEmpty == false) ? kw : nil
        let hk = hotkey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hotkey = (hk?.isEmpty == false) ? hk : nil
        self.requiredContext = requiredContext.sorted { $0.rawValue < $1.rawValue }
        self.steps = steps
        let computed = steps.map(\.capabilityTier).max() ?? .t0ReadOnly
        self.declaredTier = declaredTier ?? computed
        self.approvedDigest = approvedDigest
        self.lastRunAt = lastRunAt
    }

    /// Computes the true minimum capability tier required by `steps`.
    public func computedTier() -> CapabilityTier {
        steps.map(\.capabilityTier).max() ?? .t0ReadOnly
    }

    /// True if any step invokes an LLM/semantic verb (renders visible `AI` badge in System-1 results).
    public var usesAI: Bool {
        steps.contains(where: \.isAIVerb)
    }

    private struct CanonicalPayload: Encodable {
        let schemaVersion: Int
        let id: String
        let name: String
        let requiredContext: [String]
        let steps: [RecipeStep]
        let computedTier: Int
    }

    /// Key-order invariant SHA-256 hex digest over the executable semantics of this recipe.
    /// Excludes `approvedDigest` and mutable metadata (`lastRunAt`).
    public func canonicalDigest() -> String {
        let payload = CanonicalPayload(
            schemaVersion: schemaVersion,
            id: id,
            name: name,
            requiredContext: Set(requiredContext).map(\.rawValue).sorted(),
            steps: steps,
            computedTier: computedTier().rawValue
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(payload)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// `true` iff `approvedDigest` matches `canonicalDigest()` AND `declaredTier >= computedTier()`.
    /// Any edit or tampering on disk immediately flips `isApproved` to `false`.
    public var isApproved: Bool {
        guard let approvedDigest else { return false }
        return approvedDigest == canonicalDigest() && declaredTier >= computedTier()
    }

    /// Returns a copy with `declaredTier` normalized to at least `computedTier()` and `approvedDigest` pinned.
    public func pinningApproval() -> RecipeIR {
        var copy = self
        copy.declaredTier = max(copy.declaredTier, copy.computedTier())
        copy.approvedDigest = copy.canonicalDigest()
        return copy
    }

    /// Returns a copy with `approvedDigest` stripped (e.g., on import or edit).
    public func strippingApproval() -> RecipeIR {
        var copy = self
        copy.approvedDigest = nil
        return copy
    }
}

/// Validation errors for `RecipeIR`.
public enum RecipeValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptySteps
    case invalidSchemaVersion(Int)
    case bannedShellExecutable(String)
    case nonAbsoluteExecutablePath(String)
    case invalidURLTemplate(String)
    case invalidTransformMode(String)
    case tierDowngrade(declared: CapabilityTier, computed: CapabilityTier)
    case secretLikeContent(String)

    public var errorDescription: String? {
        switch self {
        case .emptySteps:
            "Recipe must contain at least one step"
        case let .invalidSchemaVersion(v):
            "Unsupported recipe schemaVersion \(v)"
        case let .bannedShellExecutable(name):
            "Shell or eval interpreter '\(name)' is banned in runSignedScript; invoke a deterministic CLI binary directly with typed argv"
        case let .nonAbsoluteExecutablePath(path):
            "Executable path '\(path)' must be an absolute path starting with '/'"
        case let .invalidURLTemplate(url):
            "URL template '\(url)' must be a valid http:// or https:// URL"
        case let .invalidTransformMode(mode):
            "Unsupported text transform mode '\(mode)'"
        case let .tierDowngrade(declared, computed):
            "Declared tier \(declared.badgeTitle) is lower than computed tier \(computed.badgeTitle)"
        case let .secretLikeContent(detail):
            "Recipe contains secret-like content and was rejected (\(detail))"
        }
    }
}

/// Strict validator enforcing the shell-injection ban, URL scheme checks, and capability tier integrity.
public nonisolated enum RecipeValidator {
    /// Shells and arbitrary eval interpreters permanently banned from `runSignedScript`.
    public static let bannedShellExecutables: Set<String> = [
        "sh", "bash", "zsh", "dash", "csh", "tcsh", "fish", "ksh",
        "osascript", "python", "python3", "ruby", "perl", "node", "env",
        "awk", "php", "lua", "swift",
    ]

    public static let supportedTransformModes: Set<String> = [
        "uppercase", "lowercase", "titlecase", "trim", "slug", "jsonpretty", "stripmarkdown",
    ]

    public static func validate(_ recipe: RecipeIR) throws {
        guard recipe.schemaVersion == RecipeIR.currentSchemaVersion else {
            throw RecipeValidationError.invalidSchemaVersion(recipe.schemaVersion)
        }
        guard !recipe.steps.isEmpty else {
            throw RecipeValidationError.emptySteps
        }
        let computed = recipe.computedTier()
        if recipe.declaredTier < computed {
            throw RecipeValidationError.tierDowngrade(declared: recipe.declaredTier, computed: computed)
        }

        for step in recipe.steps {
            switch step {
            case let .runSignedScript(executablePath, _, _):
                let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("/") else {
                    throw RecipeValidationError.nonAbsoluteExecutablePath(trimmed)
                }
                let base = (trimmed as NSString).lastPathComponent.lowercased()
                if bannedShellExecutables.contains(base) {
                    throw RecipeValidationError.bannedShellExecutable(base)
                }
            case let .openURL(template):
                let probe = template.replacingOccurrences(of: "{{query}}", with: "test")
                    .replacingOccurrences(of: "{{selection}}", with: "test")
                    .replacingOccurrences(of: "{{clipboard}}", with: "test")
                guard WebSearchTemplate.isValidURLTemplate(probe) else {
                    throw RecipeValidationError.invalidURLTemplate(template)
                }
            case let .transformText(mode, _):
                guard supportedTransformModes.contains(mode.lowercased()) else {
                    throw RecipeValidationError.invalidTransformMode(mode)
                }
            case let .pasteText(template, _):
                if AlfredImporter.isSecretLike(name: recipe.name, keyword: recipe.keyword ?? "", content: template) {
                    throw RecipeValidationError.secretLikeContent("pasteText")
                }
            default:
                break
            }
        }
    }
}

/// Manages synced `recipes/<id>.json` files inside `LauncherDataStore.syncDirectory`.
public final class RecipeStore: @unchecked Sendable {
    public let recipesDirectory: URL
    private let lock = NSLock()
    private(set) public var recipes: [RecipeIR] = []

    public init(syncDirectory: URL) {
        self.recipesDirectory = syncDirectory.appendingPathComponent("recipes", isDirectory: true)
        try? FileManager.default.createDirectory(at: recipesDirectory, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: recipesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            lock.withLock { recipes = [] }
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [RecipeIR] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let recipe = try? decoder.decode(RecipeIR.self, from: data) {
                loaded.append(recipe)
            }
        }
        loaded.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        lock.withLock { recipes = loaded }
    }

    public func save(_ recipe: RecipeIR) throws {
        try RecipeValidator.validate(recipe)
        try FileManager.default.createDirectory(at: recipesDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(recipe)
        let safeID = recipe.id.replacingOccurrences(of: "/", with: "_")
        let url = recipesDirectory.appendingPathComponent("\(safeID).json")
        try data.write(to: url, options: .atomic)
        reload()
    }

    public func delete(id: String) throws {
        let safeID = id.replacingOccurrences(of: "/", with: "_")
        let url = recipesDirectory.appendingPathComponent("\(safeID).json")
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        reload()
    }

    public func match(_ rawQuery: String, limit: Int = 6) -> [RecipeIR] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = lock.withLock { recipes }
        if q.isEmpty { return Array(list.prefix(limit)) }
        return Array(list.filter { item in
            if let kw = item.keyword?.lowercased(), !kw.isEmpty, kw == q || kw.hasPrefix(q) {
                return true
            }
            return item.name.lowercased().contains(q)
        }.prefix(limit))
    }
}
