import CryptoKit
import Darwin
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
    case brokerControlAction(bundleID: String, operation: String, targetLabel: String?, value: String?) // T3 broker-grant-gated OS UI action

    public var capabilityTier: CapabilityTier {
        switch self {
        case .dictionaryLookup, .searchIndex, .transformText, .notify:
            return .t0ReadOnly
        case .pasteText, .openPathOrApp, .moveOrRenameFile, .windowAction:
            return .t1ReversibleLocal
        case let .openURL(template):
            if template.contains("{{clipboard}}") || template.contains("{{selection}}") || template.contains("{{finder") {
                return .t2DestructiveOrExternal
            }
            return .t1ReversibleLocal
        case .aiVerb, .runSignedScript:
            return .t2DestructiveOrExternal
        case .brokerControlAction:
            return .t3InteractiveOSUI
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
        let computed = Self.computeTier(steps: steps, requiredContext: self.requiredContext)
        self.declaredTier = declaredTier ?? computed
        self.approvedDigest = approvedDigest
        self.lastRunAt = lastRunAt
    }

    /// Computes the true minimum capability tier required by `steps` and dataflow (`requiredContext` -> `openURL`).
    public func computedTier() -> CapabilityTier {
        Self.computeTier(steps: steps, requiredContext: requiredContext)
    }

    private static func computeTier(steps: [RecipeStep], requiredContext: [ContextRequirement]) -> CapabilityTier {
        var tier = steps.map(\.capabilityTier).max() ?? .t0ReadOnly
        let hasOpenURL = steps.contains {
            if case .openURL = $0 { return true }
            return false
        }
        if hasOpenURL && tier < .t2DestructiveOrExternal {
            let readsPrivateContext = requiredContext.contains {
                $0 == .readClipboard || $0 == .readSelection || $0 == .readFinderSelection
            }
            let stepReferencesPrivateInput = steps.contains { step in
                switch step {
                case let .transformText(_, input):
                    return input.contains("{{clipboard}}") || input.contains("{{selection}}") || input.contains("{{finder")
                case let .pasteText(template, _):
                    return template.contains("{{clipboard}}") || template.contains("{{selection}}") || template.contains("{{finder")
                case let .openURL(template):
                    return template.contains("{{clipboard}}") || template.contains("{{selection}}") || template.contains("{{finder")
                default:
                    return false
                }
            }
            if readsPrivateContext || stepReferencesPrivateInput {
                tier = .t2DestructiveOrExternal
            }
        }
        return tier
    }

    /// True if any step invokes an LLM/semantic verb (renders visible `AI` badge in System-1 results).
    public var usesAI: Bool {
        steps.contains(where: \.isAIVerb)
    }

    private struct CanonicalPayload: Encodable {
        let schemaVersion: Int
        let id: String
        let name: String
        let keyword: String?
        let hotkey: String?
        let requiredContext: [String]
        let steps: [RecipeStep]
        let computedTier: Int
    }

    /// Key-order invariant SHA-256 hex digest over the executable semantics and triggers of this recipe.
    /// Excludes `approvedDigest` and mutable metadata (`lastRunAt`).
    public func canonicalDigest() -> String {
        let payload = CanonicalPayload(
            schemaVersion: schemaVersion,
            id: id,
            name: name,
            keyword: keyword,
            hotkey: hotkey,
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
    case untrustedExecutableLocation(String)
    case unsafePath(String)
    case invalidURLTemplate(String)
    case invalidTransformMode(String)
    case tierDowngrade(declared: CapabilityTier, computed: CapabilityTier)
    case secretLikeContent(String)
    case invalidBrokerControlAction(String)

    public var errorDescription: String? {
        switch self {
        case .emptySteps:
            "Recipe must contain at least one step"
        case let .invalidSchemaVersion(v):
            "Unsupported recipe schemaVersion \(v)"
        case let .bannedShellExecutable(name):
            "Shell, interpreter, or command wrapper '\(name)' is banned in runSignedScript; invoke a deterministic CLI binary directly with typed argv"
        case let .nonAbsoluteExecutablePath(path):
            "Executable path '\(path)' must be an absolute path starting with '/'"
        case let .untrustedExecutableLocation(path):
            "Executable '\(path)' must reside inside a trusted system/Homebrew binary directory"
        case let .unsafePath(path):
            "Unsafe path '\(path)' (path traversal or NUL byte rejected)"
        case let .invalidURLTemplate(url):
            "URL template '\(url)' must be a valid http:// or https:// URL"
        case let .invalidTransformMode(mode):
            "Unsupported text transform mode '\(mode)'"
        case let .tierDowngrade(declared, computed):
            "Declared tier \(declared.badgeTitle) is lower than computed tier \(computed.badgeTitle)"
        case let .secretLikeContent(detail):
            "Recipe contains secret-like content and was rejected (\(detail))"
        case let .invalidBrokerControlAction(detail):
            "Invalid T3 brokerControlAction step (\(detail))"
        }
    }
}

/// Strict validator enforcing the shell-injection ban, canonical binary checks, path safety, URL scheme checks, and capability tier integrity.
public nonisolated enum RecipeValidator {
    /// Shells, arbitrary eval interpreters, and command-wrapper binaries permanently banned from `runSignedScript`.
    public static let bannedShellExecutables: Set<String> = [
        "sh", "bash", "zsh", "dash", "csh", "tcsh", "fish", "ksh",
        "osascript", "osacompile", "python", "python2", "python3", "ruby", "perl", "node", "deno", "bun",
        "env", "exec", "awk", "gawk", "mawk", "nawk", "php", "lua", "swift", "swiftc",
        "expect", "tclsh", "tcl", "irb", "jsc",
        "xargs", "arch", "nice", "nohup", "time", "timeout", "script", "caffeinate", "sandbox-exec",
        "sudo", "su", "login", "open", "find", "launchctl", "crontab", "at",
        "ssh", "scp", "sftp", "rsync", "curl", "wget", "nc", "ncat", "socat",
        "sqlite3", "plutil", "defaults", "security",
    ]

    /// Trusted binary root directories for `runSignedScript` executables (post symlink resolution).
    public static let trustedExecutableDirectories: [String] = [
        "/usr/bin/",
        "/bin/",
        "/usr/local/bin/",
        "/opt/homebrew/bin/",
        "/opt/homebrew/Cellar/",
        "/opt/local/bin/",
        "/usr/sbin/",
    ]

    public static let supportedTransformModes: Set<String> = [
        "uppercase", "lowercase", "titlecase", "trim", "slug", "jsonpretty", "stripmarkdown",
    ]

    /// Bounded T3 broker operations allowed in `RecipeStep.brokerControlAction`.
    public static let allowedBrokerOperations: Set<String> = [
        "focus", "scroll_to_visible", "press", "set_value", "menu_invoke",
    ]

    /// Hard-denied bundle prefixes for T3 broker recipe steps (vaults, Perglasses self, and terminal shells).
    public static let deniedBrokerBundlePrefixes: [String] = [
        "com.lixiaolai.claviger",
        "com.perglasses.app",
        "com.apple.keychainaccess",
        "com.apple.passwords",
        "com.apple.securityagent",
        "com.apple.localauthentication",
        "com.apple.coreauthui",
        "com.agilebits.onepassword",
        "com.1password.",
        "com.bitwarden.",
        "org.keepassxc.",
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.warp-stable",
        "net.kovidgoyal.kitty",
    ]

    /// Strips trailing version suffixes (e.g. `python3.12` -> `python`, `bash-5.2` -> `bash`, `node20` -> `node`).
    public static func executableStem(_ basename: String) -> String {
        let lower = basename.lowercased()
        var end = lower.endIndex
        while end > lower.startIndex {
            let prev = lower.index(before: end)
            let ch = lower[prev]
            if ch.isNumber || ch == "." || ch == "-" || ch == "_" {
                end = prev
            } else {
                break
            }
        }
        return end > lower.startIndex ? String(lower[..<end]) : lower
    }

    public static func isBannedExecutableName(_ basename: String) -> Bool {
        let lower = basename.lowercased()
        if bannedShellExecutables.contains(lower) { return true }
        let stem = executableStem(lower)
        return bannedShellExecutables.contains(stem)
    }

    /// Rejects NUL bytes and any `..` path traversal component.
    public static func validateSafePath(_ path: String) throws {
        guard !path.contains("\0") else {
            throw RecipeValidationError.unsafePath(path)
        }
        let components = path.split(separator: "/").map(String.init)
        if components.contains("..") {
            throw RecipeValidationError.unsafePath(path)
        }
    }

    /// Validates a `runSignedScript` executable path, resolving symlinks when present on disk and enforcing
    /// canonical trusted directory + interpreter/wrapper bans. Returns `(canonicalPath, binarySHA256)`.
    @discardableResult
    public static func validateExecutablePath(
        _ executablePath: String,
        requireExists: Bool = false
    ) throws -> (canonicalPath: String, binarySHA256: String?) {
        let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else {
            throw RecipeValidationError.nonAbsoluteExecutablePath(trimmed)
        }
        try validateSafePath(trimmed)

        let rawBase = (trimmed as NSString).lastPathComponent
        guard !rawBase.isEmpty, rawBase != "/" else {
            throw RecipeValidationError.nonAbsoluteExecutablePath(trimmed)
        }
        if isBannedExecutableName(rawBase) {
            throw RecipeValidationError.bannedShellExecutable(rawBase.lowercased())
        }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let fm = FileManager.default
        let canonical: String
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: standardized, isDirectory: &isDir)

        if exists {
            guard !isDir.boolValue else {
                throw RecipeValidationError.untrustedExecutableLocation(standardized)
            }
            canonical = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().standardizedFileURL.path
        } else if requireExists {
            throw RecipeValidationError.untrustedExecutableLocation(standardized)
        } else {
            // Check parent symlinks even if leaf binary isn't installed on this test host
            let parent = URL(fileURLWithPath: standardized).deletingLastPathComponent()
            if fm.fileExists(atPath: parent.path) {
                let resolvedParent = parent.resolvingSymlinksInPath().standardizedFileURL.path
                canonical = (resolvedParent as NSString).appendingPathComponent(rawBase)
            } else {
                canonical = standardized
            }
        }

        let resolvedBase = (canonical as NSString).lastPathComponent
        if isBannedExecutableName(resolvedBase) {
            throw RecipeValidationError.bannedShellExecutable(resolvedBase.lowercased())
        }

        guard trustedExecutableDirectories.contains(where: { canonical.hasPrefix($0) }) else {
            throw RecipeValidationError.untrustedExecutableLocation(canonical)
        }

        let digest = exists ? sha256OfFile(atPath: canonical) : nil
        return (canonical, digest)
    }

    /// Computes SHA-256 of a regular file via `O_RDONLY | O_NOFOLLOW` + `fstat` + `read`, failing closed (`nil`)
    /// on any symlink, non-regular file, or I/O error (never treating read errors as EOF).
    public static func sha256OfFile(atPath path: String) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, ptr.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            hasher.update(data: Data(buffer[0..<n]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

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
                _ = try validateExecutablePath(executablePath, requireExists: false)
            case let .openPathOrApp(path, _):
                try validateSafePath(path)
            case let .moveOrRenameFile(source, destination, _):
                try validateSafePath(source)
                try validateSafePath(destination)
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
                if ClipboardPrivacyFilter.isSecretLike(name: recipe.name, keyword: recipe.keyword ?? "", content: template) {
                    throw RecipeValidationError.secretLikeContent("pasteText")
                }
            case let .brokerControlAction(bundleID, operation, _, value):
                let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !trimmedBundle.isEmpty, trimmedBundle.contains(".") else {
                    throw RecipeValidationError.invalidBrokerControlAction("bundleID must be a valid bundle identifier")
                }
                if deniedBrokerBundlePrefixes.contains(where: { trimmedBundle.hasPrefix($0) }) {
                    throw RecipeValidationError.invalidBrokerControlAction("target bundle '\(bundleID)' is hard-denied")
                }
                guard allowedBrokerOperations.contains(operation.lowercased()) else {
                    throw RecipeValidationError.invalidBrokerControlAction("unsupported broker operation '\(operation)'")
                }
                if let value, ClipboardPrivacyFilter.isSecretLike(name: recipe.name, keyword: recipe.keyword ?? "", content: value) {
                    throw RecipeValidationError.secretLikeContent("brokerControlAction")
                }
            default:
                break
            }
        }
    }
}

/// Device-local trust store (`recipe-trust.json`, `0600` permissions, NEVER placed in synced folders).
/// Ensures synced `recipes/*.json` files can NEVER self-assert approval or swap an approved executable binary.
public final class LocalRecipeTrustStore: @unchecked Sendable {
    public struct TrustEntry: Codable, Equatable, Sendable {
        public let canonicalDigest: String
        public let binaryDigests: [String: String]
        public let approvedAt: Date

        public init(canonicalDigest: String, binaryDigests: [String: String] = [:], approvedAt: Date = Date()) {
            self.canonicalDigest = canonicalDigest
            self.binaryDigests = binaryDigests
            self.approvedAt = approvedAt
        }
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var entries: [String: TrustEntry] = [:]

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: TrustEntry].self, from: data) {
            entries = decoded
        }
    }

    /// Returns `true` if `directory` overlaps with `fileURL` (contains it, equals its parent, is filesystem root `/`, or sits inside it).
    public func overlaps(directory: URL) -> Bool {
        let dirPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let trustPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let trustDir = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        if dirPath == "/" || trustDir == "/" { return true }
        if dirPath == trustDir || dirPath == trustPath { return true }
        if trustPath.hasPrefix(dirPath + "/") || trustDir.hasPrefix(dirPath + "/") { return true }
        if dirPath.hasPrefix(trustDir + "/") { return true }
        return false
    }

    public func trust(_ recipe: RecipeIR) throws {
        var binaryDigests: [String: String] = [:]
        for step in recipe.steps {
            if case let .runSignedScript(exec, _, _) = step {
                // Fail closed: executable MUST exist on disk and be SHA-256 hashed at approval time.
                let (canonical, sha) = try RecipeValidator.validateExecutablePath(exec, requireExists: true)
                guard let sha, !sha.isEmpty else {
                    throw RecipeValidationError.untrustedExecutableLocation(canonical)
                }
                binaryDigests[canonical] = sha
            }
        }
        let entry = TrustEntry(canonicalDigest: recipe.canonicalDigest(), binaryDigests: binaryDigests, approvedAt: Date())
        try lock.withLock {
            var candidate = entries
            candidate[recipe.id] = entry
            try persistEntriesLocked(candidate)
            entries = candidate
        }
    }

    public func isTrusted(_ recipe: RecipeIR) -> Bool {
        let entry = lock.withLock { entries[recipe.id] }
        guard let entry,
              entry.canonicalDigest == recipe.canonicalDigest(),
              recipe.declaredTier >= recipe.computedTier() else {
            return false
        }
        // Re-resolve EVERY runSignedScript step in `recipe.steps` right now and verify exact canonical path + SHA-256 hash.
        var expectedPaths: Set<String> = []
        for step in recipe.steps {
            if case let .runSignedScript(exec, _, _) = step {
                guard let (canonical, liveSHA) = try? RecipeValidator.validateExecutablePath(exec, requireExists: true),
                      let liveSHA,
                      let approvedSHA = entry.binaryDigests[canonical],
                      approvedSHA == liveSHA else {
                    return false
                }
                expectedPaths.insert(canonical)
            }
        }
        return Set(entry.binaryDigests.keys) == expectedPaths
    }

    /// Returns the locally approved SHA-256 digest for `canonicalExecutablePath` (if any approved recipe pins it).
    public func approvedBinarySHA256(forCanonicalPath canonicalPath: String, recipeID: String? = nil) -> String? {
        lock.withLock {
            if let recipeID, let entry = entries[recipeID] {
                return entry.binaryDigests[canonicalPath]
            }
            for entry in entries.values {
                if let sha = entry.binaryDigests[canonicalPath] {
                    return sha
                }
            }
            return nil
        }
    }

    public func revoke(recipeID: String) {
        lock.withLock {
            var candidate = entries
            candidate.removeValue(forKey: recipeID)
            if (try? persistEntriesLocked(candidate)) != nil {
                entries = candidate
            }
        }
    }

    /// Computes a deterministic SHA-256 `reflexDigest` over all device-local approved recipe digests
    /// for inclusion in `ConstitutionEpoch`.
    public func reflexDigest() -> String {
        let canonical: String = lock.withLock {
            entries.keys.sorted().compactMap { id in
                guard let entry = entries[id] else { return nil }
                return "\(id):\(entry.canonicalDigest)"
            }.joined(separator: "\n")
        }
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func persistEntriesLocked(_ map: [String: TrustEntry]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(map)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

/// Manages synced `recipes/<id>.json` files inside `LauncherDataStore.syncDirectory`.
/// When `trustStore` is attached, approvals are verified strictly against device-local `recipe-trust.json`
/// (which MUST NOT overlap `syncDirectory`) so untrusted/synced JSON files can NEVER self-approve.
public final class RecipeStore: @unchecked Sendable {
    public let syncDirectory: URL
    public let recipesDirectory: URL
    public let trustStore: LocalRecipeTrustStore?
    private let lock = NSLock()
    private(set) public var recipes: [RecipeIR] = []

    public init(syncDirectory: URL, trustStore: LocalRecipeTrustStore? = nil) {
        self.syncDirectory = syncDirectory
        self.recipesDirectory = syncDirectory.appendingPathComponent("recipes", isDirectory: true)
        self.trustStore = trustStore
        try? FileManager.default.createDirectory(at: recipesDirectory, withIntermediateDirectories: true)
        reload()
    }

    public func reload() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: recipesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            lock.withLock { recipes = [] }
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Fail closed: if the sync folder overlaps the local trust store, treat ALL synced recipes as unapproved!
        let trustOverlap = trustStore?.overlaps(directory: syncDirectory) == true
        var loaded: [RecipeIR] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard rv?.isSymbolicLink != true, rv?.isRegularFile == true else { continue }
            guard let data = try? Data(contentsOf: url),
                  var recipe = try? decoder.decode(RecipeIR.self, from: data) else { continue }
            if let trustStore {
                if !trustOverlap && trustStore.isTrusted(recipe) {
                    recipe = recipe.pinningApproval()
                } else {
                    recipe = recipe.strippingApproval()
                }
            }
            loaded.append(recipe)
        }
        loaded.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        lock.withLock { recipes = loaded }
    }

    public func save(_ recipe: RecipeIR) throws {
        try RecipeValidator.validate(recipe)
        if let trustStore, trustStore.overlaps(directory: syncDirectory) {
            throw RecipeValidationError.unsafePath("Sync directory cannot overlap local recipe trust store")
        }
        try FileManager.default.createDirectory(at: recipesDirectory, withIntermediateDirectories: true)
        let url = try safeFileURL(for: recipe.id)

        // Write synced recipe JSON FIRST so a failed disk write NEVER mutates device-local trust state!
        let toWrite = (trustStore != nil) ? recipe.strippingApproval() : recipe
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(toWrite)
        try data.write(to: url, options: .atomic)

        if let trustStore {
            if recipe.isApproved {
                try trustStore.trust(recipe)
            } else {
                trustStore.revoke(recipeID: recipe.id)
            }
        }
        reload()
    }

    public func delete(id: String) throws {
        trustStore?.revoke(recipeID: id)
        let url = try safeFileURL(for: id)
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

    private func safeFileURL(for rawID: String) throws -> URL {
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RecipeValidationError.unsafePath(rawID)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = String(trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let baseName: String
        if sanitized == trimmed && !sanitized.hasPrefix(".") {
            baseName = sanitized
        } else {
            let hash = SHA256.hash(data: Data(trimmed.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            let prefix = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
            baseName = "\(prefix.isEmpty ? "recipe" : String(prefix.prefix(40)))-\(hash)"
        }
        let url = recipesDirectory.appendingPathComponent("\(baseName).json").standardizedFileURL
        guard url.deletingLastPathComponent() == recipesDirectory.standardizedFileURL else {
            throw RecipeValidationError.unsafePath(rawID)
        }
        return url
    }
}
