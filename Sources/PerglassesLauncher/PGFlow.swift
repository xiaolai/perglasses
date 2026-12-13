import CryptoKit
import Darwin
import Foundation
import PerglassesCore

// MARK: - Canonical `.pgflow` (`pgflow/1`) Schema

/// Trigger declaration for a `.pgflow` workflow (global hotkey, Quick Search keyword/alias, or fallback web row).
public struct PGFlowTrigger: Codable, Equatable, Sendable {
    public var hotkey: String?
    public var keyword: String?
    public var alias: String?
    public var fallback: Bool?

    public init(hotkey: String? = nil, keyword: String? = nil, alias: String? = nil, fallback: Bool? = nil) {
        let hk = hotkey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hotkey = (hk?.isEmpty == false) ? hk : nil
        let kw = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyword = (kw?.isEmpty == false) ? kw : nil
        let al = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alias = (al?.isEmpty == false) ? al : nil
        self.fallback = fallback
    }

    /// Normalized 2–4 character lowercase alphanumeric Quick Key when `alias` is configured.
    public var normalizedQuickKey: String? {
        QuickKeyNormalizer.normalize(alias)
    }
}

/// A matched `.pgflow` workflow entry carrying any inline parameter text and Quick Key promotion metadata.
public struct PGFlowMatch: Equatable, Sendable {
    public let flow: PGFlowDocument
    /// Inline parameter text typed after the Quick Key or keyword (e.g. `"sm hello"` -> `"hello"`).
    public let argument: String
    /// Non-nil when matched via an exact 2–4 char Quick Key alias (`PGFlowTrigger.alias`), promoting to Rank #1.
    public let matchedQuickKey: String?
    public let score: Double

    public init(flow: PGFlowDocument, argument: String = "", matchedQuickKey: String? = nil, score: Double) {
        self.flow = flow
        self.argument = argument
        self.matchedQuickKey = matchedQuickKey
        self.score = score
    }

    public var isExactQuickKeyMatch: Bool { matchedQuickKey != nil }
}

/// Canonical `.pgflow` (`pgflow/1`) workflow document — plain UTF-8 JSON, sync-safe (never stores approval digests).
public struct PGFlowDocument: Identifiable, Codable, Equatable, Sendable {
    public static let schemaIdentifier = "pgflow/1"

    public let schema: String
    public let id: String
    public var name: String
    public var prompt: String?
    public var enabled: Bool
    public var pack: String?
    public var trigger: PGFlowTrigger
    public var context: [ContextRequirement]
    public var steps: [RecipeStep]

    public init(
        schema: String = PGFlowDocument.schemaIdentifier,
        id: String = UUID().uuidString,
        name: String,
        prompt: String? = nil,
        enabled: Bool = true,
        pack: String? = nil,
        trigger: PGFlowTrigger = PGFlowTrigger(),
        context: [ContextRequirement] = [],
        steps: [RecipeStep]
    ) {
        self.schema = schema
        self.id = id
        self.name = name
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prompt = (p?.isEmpty == false) ? p : nil
        self.enabled = enabled
        self.pack = pack
        self.trigger = trigger
        self.context = Array(Set(context)).sorted { $0.rawValue < $1.rawValue }
        self.steps = steps
    }

    public var computedTier: CapabilityTier {
        steps.map(\.capabilityTier).max() ?? .t0ReadOnly
    }

    public var usesAI: Bool {
        steps.contains(where: \.isAIVerb)
    }

    /// True if this workflow is a 1-step `pasteText` snippet (surfaced in Clipboard & Snippets `All Snippets ↩`).
    public var isSingleStepPasteSnippet: Bool {
        if steps.count == 1, case .pasteText = steps[0] { return true }
        return false
    }

    /// Converts to `RecipeIR` for SHA-256 canonical digesting, dry-run planning, and execution.
    public func toRecipeIR(approvedDigest: String? = nil) -> RecipeIR {
        RecipeIR(
            id: id,
            name: name,
            keyword: trigger.keyword,
            hotkey: trigger.hotkey,
            requiredContext: Set(context),
            steps: steps,
            declaredTier: computedTier,
            approvedDigest: approvedDigest
        )
    }

    public static func fromRecipeIR(
        _ recipe: RecipeIR,
        prompt: String? = nil,
        enabled: Bool = true,
        pack: String? = nil,
        alias: String? = nil,
        fallback: Bool? = nil
    ) -> PGFlowDocument {
        PGFlowDocument(
            id: recipe.id,
            name: recipe.name,
            prompt: prompt,
            enabled: enabled,
            pack: pack,
            trigger: PGFlowTrigger(
                hotkey: recipe.hotkey,
                keyword: recipe.keyword,
                alias: alias,
                fallback: fallback
            ),
            context: recipe.requiredContext,
            steps: recipe.steps
        )
    }

    /// Key-order invariant SHA-256 digest over executable semantics and triggers (delegates to `RecipeIR.canonicalDigest`).
    public func canonicalDigest() -> String {
        toRecipeIR().canonicalDigest()
    }

    /// Safe ASCII slug filename `<slug>.pgflow`.
    public func slugFilename() -> String {
        let base = name.lowercased()
            .map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "-" }
        let collapsed = String(base)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        let prefix = collapsed.isEmpty ? "workflow" : String(collapsed.prefix(40))
        let shortID = String(id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
        return shortID.isEmpty ? "\(prefix).pgflow" : "\(prefix)-\(shortID).pgflow"
    }

    public func encodeCanonicalJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> PGFlowDocument {
        let doc = try JSONDecoder().decode(PGFlowDocument.self, from: data)
        guard doc.schema == Self.schemaIdentifier else {
            throw PGFlowError.unsupportedSchema(doc.schema)
        }
        do {
            try RecipeValidator.validate(doc.toRecipeIR())
        } catch {
            throw PGFlowError.validationFailed(error.localizedDescription)
        }
        return doc
    }
}

public enum PGFlowError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchema(String)
    case validationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(s): "Unsupported .pgflow schema: \(s)"
        case let .validationFailed(msg): msg
        }
    }
}

// MARK: - Bundled Toggleable Plugin Packs

public enum PluginPackID: String, CaseIterable, Identifiable, Codable, Sendable {
    case windowTiling = "window-tiling"
    case webSearch = "web-search"
    case clipboard = "clipboard"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windowTiling: "Window Tiling"
        case .webSearch: "Web & AI Search"
        case .clipboard: "Clipboard & Snippets"
        }
    }

    public var subtitle: String {
        switch self {
        case .windowTiling: "Snap and tile windows with keyboard shortcuts, gaps, and edge drag."
        case .webSearch: "Search Google (⌃↩), Google AI Mode (⌥↩), direct URLs, and custom keywords."
        case .clipboard: "Clipboard history (⌘\\), automatic password filtering, and quick paste snippets."
        }
    }

    public var symbol: String {
        switch self {
        case .windowTiling: "macwindow.on.rectangle"
        case .webSearch: "globe"
        case .clipboard: "doc.on.clipboard"
        }
    }
}

public struct PluginPackState: Codable, Equatable, Sendable {
    public var enabled: [String: Bool]

    public init(enabled: [String: Bool] = [
        PluginPackID.windowTiling.rawValue: true,
        PluginPackID.webSearch.rawValue: true,
        PluginPackID.clipboard.rawValue: true,
    ]) {
        self.enabled = enabled
    }

    public func isEnabled(_ pack: PluginPackID) -> Bool {
        enabled[pack.rawValue] ?? true
    }

    public mutating func setEnabled(_ pack: PluginPackID, _ value: Bool) {
        enabled[pack.rawValue] = value
    }
}

// MARK: - PluginPackStore (`.pgflow` Directory + FSEvents Hot-Reload + Legacy Auto-Migration)

public final class PluginPackStore: @unchecked Sendable {
    public let syncDirectory: URL
    public let workflowsDirectory: URL
    public let stateURL: URL
    private let trustURL: URL
    private let lock = NSLock()
    private var dirMonitorFD: Int32 = -1
    private var dirMonitorSource: DispatchSourceFileSystemObject?

    private(set) public var packState = PluginPackState()
    private(set) public var workflows: [PGFlowDocument] = []
    private var localTrust: [String: String] = [:]

    /// Fired on main queue whenever `workflows/` changes on disk (hot-reload into `HotkeyCenter` & Quick Search).
    public var onHotReload: (@Sendable () -> Void)?

    public init(syncDirectory: URL, localTrustDirectory: URL? = nil) {
        self.syncDirectory = syncDirectory
        self.workflowsDirectory = syncDirectory.appendingPathComponent("workflows", isDirectory: true)
        self.stateURL = syncDirectory.appendingPathComponent("plugins-state.json")
        let trustDir = localTrustDirectory ?? Self.defaultLocalTrustDirectory()
        self.trustURL = trustDir.appendingPathComponent("pgflow-trust.json")
        try? FileManager.default.createDirectory(at: workflowsDirectory, withIntermediateDirectories: true)
        reload()
    }

    deinit {
        stopWatching()
    }

    public static func defaultLocalTrustDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Perglasses/.local-trust", isDirectory: true)
    }

    // MARK: Pack Toggles

    public func isPackEnabled(_ pack: PluginPackID) -> Bool {
        lock.withLock { packState.isEnabled(pack) }
    }

    public func setPackEnabled(_ pack: PluginPackID, _ enabled: Bool) throws {
        let updated: PluginPackState = lock.withLock {
            packState.setEnabled(pack, enabled)
            return packState
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(updated)
        try data.write(to: stateURL, options: .atomic)
    }

    // MARK: Bundled Pack Flows

    public func bundledWindowFlows(shortcuts: [String: String]) -> [PGFlowDocument] {
        guard isPackEnabled(.windowTiling) else { return [] }
        return WindowAction.allCases.map { action in
            PGFlowDocument(
                id: "pack.window.\(action.rawValue)",
                name: action.title,
                enabled: true,
                pack: PluginPackID.windowTiling.rawValue,
                trigger: PGFlowTrigger(
                    hotkey: shortcuts[action.rawValue],
                    keyword: action.keywords.first
                ),
                context: [],
                steps: [.windowAction(action: action)]
            )
        }
    }

    public func bundledWebFlows(templates: [WebSearchTemplate]) -> [PGFlowDocument] {
        guard isPackEnabled(.webSearch) else { return [] }
        return templates.map { t in
            PGFlowDocument(
                id: "pack.web.\(t.id)",
                name: t.name,
                enabled: true,
                pack: PluginPackID.webSearch.rawValue,
                trigger: PGFlowTrigger(
                    keyword: t.keyword,
                    alias: t.aliases.first,
                    fallback: t.isFallback
                ),
                context: [],
                steps: [.openURL(template: t.urlTemplate)]
            )
        }
    }

    // MARK: Personal `.pgflow` CRUD & Local Trust Pinning

    public func reload() {
        let loadedState: PluginPackState = {
            guard let data = try? Data(contentsOf: stateURL),
                  let decoded = try? JSONDecoder().decode(PluginPackState.self, from: data) else {
                return PluginPackState()
            }
            return decoded
        }()
        let trust = loadLocalTrust()

        var loadedFlows: [PGFlowDocument] = []
        if let files = try? FileManager.default.contentsOfDirectory(
            at: workflowsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in files where url.pathExtension.lowercased() == "pgflow" {
                guard let data = try? Data(contentsOf: url),
                      let doc = try? PGFlowDocument.decode(from: data) else { continue }
                loadedFlows.append(doc)
            }
        }
        loadedFlows.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        lock.withLock {
            packState = loadedState
            localTrust = trust
            workflows = loadedFlows
        }
    }

    public func isTrusted(_ flow: PGFlowDocument) -> Bool {
        let pinned = lock.withLock { localTrust[flow.id] }
        return pinned == flow.canonicalDigest()
    }

    public func approvedRecipeIR(for flow: PGFlowDocument) -> RecipeIR {
        let pinned = lock.withLock { localTrust[flow.id] }
        return flow.toRecipeIR(approvedDigest: pinned)
    }

    public func pinLocalTrust(for flow: PGFlowDocument) throws {
        var trust = lock.withLock { localTrust }
        trust[flow.id] = flow.canonicalDigest()
        try saveLocalTrust(trust)
        lock.withLock { localTrust = trust }
    }

    /// Saves a personal `.pgflow` to `workflows/<slug>.pgflow` (sync-safe: never writes approval digest into `.pgflow`)
    /// and optionally pins its SHA-256 digest in device-local `0600` `.local-trust/pgflow-trust.json`.
    @discardableResult
    public func save(_ flow: PGFlowDocument, pinTrust: Bool = true) throws -> URL {
        do {
            try RecipeValidator.validate(flow.toRecipeIR())
        } catch {
            throw PGFlowError.validationFailed(error.localizedDescription)
        }
        try FileManager.default.createDirectory(at: workflowsDirectory, withIntermediateDirectories: true)
        // Remove any prior filename for the same flow ID (e.g. if renamed)
        if let existing = fileURL(forID: flow.id) {
            try? FileManager.default.removeItem(at: existing)
        }
        let target = workflowsDirectory.appendingPathComponent(flow.slugFilename())
        let data = try flow.encodeCanonicalJSON()
        try data.write(to: target, options: .atomic)
        if pinTrust {
            try pinLocalTrust(for: flow)
        }
        reload()
        return target
    }

    public func setWorkflowEnabled(id: String, enabled: Bool) throws {
        guard var flow = lock.withLock({ workflows.first(where: { $0.id == id }) }) else { return }
        let wasTrusted = isTrusted(flow)
        flow.enabled = enabled
        try save(flow, pinTrust: wasTrusted)
    }

    /// Updates or clears a workflow's 2–4 character Quick Key alias (`PGFlowTrigger.alias`), preserving local trust.
    @discardableResult
    public func setWorkflowAlias(id: String, alias rawAlias: String?) throws -> String? {
        guard var flow = lock.withLock({ workflows.first(where: { $0.id == id }) }) else { return nil }
        let trimmed = rawAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized: String?
        if trimmed.isEmpty {
            normalized = nil
        } else {
            guard let valid = QuickKeyNormalizer.normalize(trimmed) else {
                throw PGFlowError.validationFailed("Quick Key must be 2–4 letters or digits (e.g. em, cp, sm).")
            }
            normalized = valid
        }
        let wasTrusted = isTrusted(flow)
        flow.trigger.alias = normalized
        try save(flow, pinTrust: wasTrusted)
        return normalized
    }

    /// Returns a human-readable conflict message if `alias` is already assigned to another workflow or Apple Shortcut.
    public func quickKeyConflict(
        for rawAlias: String,
        excludingWorkflowID: String? = nil,
        shortcutQuickKeys: [String: String] = [:],
        excludingShortcutName: String? = nil
    ) -> String? {
        guard let normalized = QuickKeyNormalizer.normalize(rawAlias) else { return nil }
        let list = lock.withLock { workflows }
        if let owner = list.first(where: { $0.id != excludingWorkflowID && $0.trigger.normalizedQuickKey == normalized }) {
            return "Quick Key “\(normalized)” is already assigned to workflow “\(owner.name)”."
        }
        if let shortcutOwner = shortcutQuickKeys.first(where: { $0.key != excludingShortcutName && QuickKeyNormalizer.normalize($0.value) == normalized }) {
            return "Quick Key “\(normalized)” is already assigned to shortcut “\(shortcutOwner.key)”."
        }
        return nil
    }

    public func delete(id: String) throws {
        if let url = fileURL(forID: id) {
            try? FileManager.default.removeItem(at: url)
        }
        var trust = lock.withLock { localTrust }
        if trust.removeValue(forKey: id) != nil {
            try? saveLocalTrust(trust)
            lock.withLock { localTrust = trust }
        }
        reload()
    }

    public func fileURL(forID id: String) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: workflowsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for url in files where url.pathExtension.lowercased() == "pgflow" {
            if let data = try? Data(contentsOf: url),
               let doc = try? JSONDecoder().decode(PGFlowDocument.self, from: data),
               doc.id == id {
                return url
            }
        }
        return nil
    }

    public func matchWorkflows(_ rawQuery: String, limit: Int = 6) -> [PGFlowDocument] {
        matchWorkflowsDetailed(rawQuery, limit: limit).map(\.flow)
    }

    /// Matches enabled `.pgflow` workflows with exact 2–4 char Quick Key (`PGFlowTrigger.alias`) #1 promotion,
    /// inline parameter capture (`"sm hello"` -> `alias = "sm"`, `argument = "hello"`), and `G1` multilingual matching.
    public func matchWorkflowsDetailed(_ rawQuery: String, limit: Int = 6) -> [PGFlowMatch] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let list = lock.withLock { workflows }
        guard !list.isEmpty else { return [] }

        let (firstWord, trailingArg) = QuickKeyNormalizer.splitFirstToken(trimmed)
        let prepared = MultilingualSearchNormalizer.prepareQuery(trimmed)
        guard !prepared.folded.isEmpty else { return [] }

        var scored: [PGFlowMatch] = []
        scored.reserveCapacity(min(list.count, 16))

        for flow in list where flow.enabled {
            // 1. Exact 2–4 char Quick Key alias match promotes straight to #1 (with inline argument capture).
            if let qk = flow.trigger.normalizedQuickKey, qk == firstWord {
                scored.append(PGFlowMatch(
                    flow: flow,
                    argument: trailingArg,
                    matchedQuickKey: qk,
                    score: ShortcutsCatalog.exactQuickKeyScore
                ))
                continue
            }

            // 2. Fallback exact raw alias match (for legacy 1-char or non-alphanumeric aliases).
            if let rawAlias = flow.trigger.alias?.lowercased(), rawAlias == firstWord {
                scored.append(PGFlowMatch(
                    flow: flow,
                    argument: trailingArg,
                    matchedQuickKey: rawAlias,
                    score: ShortcutsCatalog.exactQuickKeyScore - 1.0
                ))
                continue
            }

            // 3. Keyword match (exact or prefix, capturing trailing argument on exact keyword match).
            if let kw = flow.trigger.keyword?.lowercased() {
                if kw == firstWord {
                    scored.append(PGFlowMatch(
                        flow: flow,
                        argument: trailingArg,
                        matchedQuickKey: nil,
                        score: 140.0
                    ))
                    continue
                } else if trailingArg.isEmpty && firstWord.count >= 2 && kw.hasPrefix(firstWord) {
                    scored.append(PGFlowMatch(
                        flow: flow,
                        argument: "",
                        matchedQuickKey: nil,
                        score: 112.0
                    ))
                    continue
                }
            }

            // 4. Multilingual name / transliteration match via G1 MultilingualSearchNormalizer.
            let keys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: flow.name)
            let q = prepared.folded
            let qc = prepared.compact
            var best: Double?
            func consider(_ value: Double) {
                if best == nil || value > best! { best = value }
            }
            for folded in keys.foldedNames {
                if folded == q { consider(120) }
                else if folded.hasPrefix(q) { consider(100) }
                else if folded.contains(" " + q) { consider(86) }
                else if q.count >= 2 && folded.contains(q) { consider(76) }
            }
            if prepared.isASCIIAlphaNumeric && qc.count >= 2 {
                for latin in keys.latinCompact {
                    if latin == qc { consider(102) }
                    else if latin.hasPrefix(qc) { consider(88) }
                }
                for initStr in keys.initials where initStr.hasPrefix(qc) {
                    consider(82)
                }
            }
            if prepared.isChoseongOnly && !prepared.choseong.isEmpty {
                for cho in keys.hangulChoseongs where cho.hasPrefix(prepared.choseong) {
                    consider(92)
                }
            }
            if let best {
                scored.append(PGFlowMatch(
                    flow: flow,
                    argument: "",
                    matchedQuickKey: nil,
                    score: best
                ))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.flow.name.localizedCaseInsensitiveCompare(rhs.flow.name) == .orderedAscending
        }

        return Array(scored.prefix(limit))
    }

    // MARK: Directory Hot-Reload (`DispatchSourceFileSystemObject`)

    public func startWatching() {
        stopWatching()
        try? FileManager.default.createDirectory(at: workflowsDirectory, withIntermediateDirectories: true)
        let fd = Darwin.open(workflowsDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirMonitorFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.reload()
            let cb = self.onHotReload
            DispatchQueue.main.async { cb?() }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        dirMonitorSource = source
        source.resume()
    }

    public func stopWatching() {
        if let src = dirMonitorSource {
            dirMonitorSource = nil
            dirMonitorFD = -1
            src.cancel()
        }
    }

    // MARK: Zero-Data-Loss Legacy Auto-Migration

    /// Transparently migrates existing `actions.json`, hotkey `snippets.json`, and `recipes/*.json`
    /// into `workflows/*.pgflow` on first launch, backing up legacy JSONs to `.migrated-backup/`.
    /// Strictly idempotent and never deletes or overwrites user shortcuts (`⌥⌘7`, Rectangle thirds, etc.).
    @discardableResult
    public func migrateLegacyFilesIfNeeded(dataStore: LauncherDataStore, recipeStore: RecipeStore) -> Int {
        let marker = workflowsDirectory.appendingPathComponent(".migrated-v1")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return 0 }

        let backupDir = syncDirectory.appendingPathComponent(".migrated-backup", isDirectory: true)
        let legacyNames = ["actions.json", "snippets.json", "websearches.json", "window_shortcuts.json"]
        var backedUpAny = false
        for name in legacyNames {
            let src = syncDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: src.path) {
                if !backedUpAny {
                    try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
                    backedUpAny = true
                }
                let dst = backupDir.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.copyItem(at: src, to: dst)
                }
            }
        }

        var migratedCount = 0
        let existingIDs = Set(lock.withLock { workflows.map(\.id) })

        // 1. Migrate legacy `actions.json` entries (only if user actually has actions.json on disk)
        let actionsFile = syncDirectory.appendingPathComponent("actions.json")
        if FileManager.default.fileExists(atPath: actionsFile.path) {
            for action in dataStore.actions where !existingIDs.contains("mig-act-\(action.id)") {
                let step: RecipeStep?
                switch action.action {
                case .pasteSnippet:
                    step = .pasteText(template: action.target, autoPaste: action.autoPaste)
                case .openPathOrApp:
                    step = .openPathOrApp(path: action.target, revealInFinder: false)
                case .openURL:
                    step = WebSearchTemplate.isValidURLTemplate(action.target) ? .openURL(template: action.target) : nil
                case .dictionaryLookup:
                    step = .dictionaryLookup(query: action.target.isEmpty ? "{{selection}}" : action.target)
                case .runScript, .openPicker:
                    step = nil
                }
                guard let step else { continue }
                let flow = PGFlowDocument(
                    id: "mig-act-\(action.id)",
                    name: action.title,
                    enabled: action.enabled,
                    trigger: PGFlowTrigger(hotkey: action.hotkey, keyword: action.keyword),
                    context: [],
                    steps: [step]
                )
                if (try? save(flow, pinTrust: flow.computedTier <= .t1ReversibleLocal)) != nil {
                    migratedCount += 1
                }
            }
        }

        // 2. Migrate legacy hotkey-bound `snippets.json` entries
        let snippetsFile = syncDirectory.appendingPathComponent("snippets.json")
        if FileManager.default.fileExists(atPath: snippetsFile.path) {
            for snip in dataStore.snippets where snip.hotkey != nil && !existingIDs.contains("mig-snip-\(snip.id)") {
                let flow = PGFlowDocument(
                    id: "mig-snip-\(snip.id)",
                    name: snip.name,
                    enabled: true,
                    trigger: PGFlowTrigger(hotkey: snip.hotkey, keyword: snip.keyword),
                    context: [],
                    steps: [.pasteText(template: snip.content, autoPaste: snip.autoPaste)]
                )
                if (try? save(flow, pinTrust: true)) != nil {
                    migratedCount += 1
                }
            }
        }

        // 3. Migrate legacy `recipes/*.json` into `workflows/*.pgflow`
        for recipe in recipeStore.recipes where !existingIDs.contains(recipe.id) {
            let flow = PGFlowDocument.fromRecipeIR(recipe)
            if (try? save(flow, pinTrust: recipe.isApproved)) != nil {
                migratedCount += 1
            }
        }

        try? Data("migrated=\(migratedCount)\n".utf8).write(to: marker, options: .atomic)
        return migratedCount
    }

    // MARK: Private `0600` Local Trust Persistence

    private func loadLocalTrust() -> [String: String] {
        guard let data = try? Data(contentsOf: trustURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveLocalTrust(_ map: [String: String]) throws {
        let dir = trustURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = chmod(dir.path, 0o700)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(map)
        try data.write(to: trustURL, options: .atomic)
        _ = chmod(trustURL.path, 0o600)
    }
}
