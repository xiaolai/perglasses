import CoreGraphics
import Darwin
import Foundation

/// Single-use, 5-second-TTL human gesture token minted EXCLUSIVELY by `PerglassesApp` UI event handlers.
/// `PerglassesCLI` / `MCPServer` cannot import `PerglassesLauncher` (compile-time wall) and cannot hold a
/// `HumanGestureIssuer` (runtime wall).
public struct HumanGestureToken: Sendable, Equatable {
    public let id: UUID
    public let recipeID: String
    public let issuedAt: Date
    public let expiresAt: Date
    public let confirmedT2: Bool
    fileprivate let secretNonce: UUID

    fileprivate init(
        id: UUID = UUID(),
        recipeID: String,
        issuedAt: Date,
        ttlSeconds: TimeInterval,
        confirmedT2: Bool,
        secretNonce: UUID
    ) {
        self.id = id
        self.recipeID = recipeID
        self.issuedAt = issuedAt
        let clampedTTL = max(0.1, min(ttlSeconds, 30.0))
        self.expiresAt = issuedAt.addingTimeInterval(clampedTTL)
        self.confirmedT2 = confirmedT2
        self.secretNonce = secretNonce
    }
}

/// Exclusive issuer for `HumanGestureToken` (instantiated inside `PerglassesApp` and injected into `RecipeExecutor`).
public final class HumanGestureIssuer: @unchecked Sendable {
    public static let defaultTTLSeconds: TimeInterval = 5.0
    fileprivate let secretNonce = UUID()

    public init() {}

    public func issue(
        forRecipeID recipeID: String,
        confirmedT2: Bool = false,
        now: Date = Date(),
        ttlSeconds: TimeInterval = defaultTTLSeconds
    ) -> HumanGestureToken {
        HumanGestureToken(
            recipeID: recipeID,
            issuedAt: now,
            ttlSeconds: ttlSeconds,
            confirmedT2: confirmedT2,
            secretNonce: secretNonce
        )
    }
}

/// Errors thrown by `RecipeExecutor`.
public enum RecipeExecutionError: Error, Equatable, Sendable, LocalizedError {
    case missingOrForgedGestureToken
    case expiredGestureToken
    case replayedGestureToken
    case tokenRecipeMismatch
    case t2ConfirmationRequired(String)
    case t3GrantRequired(String)
    case unapprovedRecipe(String)
    case validationFailed(String)
    case stepFailed(String)
    case nothingToUndo
    case undoAbortedInterveningEdit(String)

    public var errorDescription: String? {
        switch self {
        case .missingOrForgedGestureToken: "Human gesture confirmation is required to run recipes"
        case .expiredGestureToken: "Human gesture token expired; press Return again to run"
        case .replayedGestureToken: "Human gesture token was already consumed"
        case .tokenRecipeMismatch: "Human gesture token does not match the target recipe"
        case let .t2ConfirmationRequired(name): "Tier-2 recipe '\(name)' requires explicit dry-run confirmation before each run"
        case let .t3GrantRequired(bundleID): "Tier-3 OS UI recipe step requires an active human-minted broker grant for '\(bundleID)'"
        case let .unapprovedRecipe(name): "Recipe '\(name)' is unapproved or modified on disk; dry-run confirmation required"
        case let .validationFailed(msg): "Recipe validation failed: \(msg)"
        case let .stepFailed(msg): "Recipe step failed: \(msg)"
        case .nothingToUndo: "No recent undoable recipe run found"
        case let .undoAbortedInterveningEdit(msg): "Undo aborted to protect intervening changes: \(msg)"
        }
    }
}

/// Side-effect-free pre-run plan shown in the Synthesis Card or Dry-Run confirmation sheet.
public struct RecipeDryRunPlan: Equatable, Sendable {
    public struct ResolvedStep: Identifiable, Equatable, Sendable {
        public let id: Int
        public let title: String
        public let detail: String
        public let tier: CapabilityTier
        public let isUndoable: Bool
    }

    public let recipeID: String
    public let steps: [ResolvedStep]
    public let effectiveTier: CapabilityTier
    public let requiresApproval: Bool
    public let undoableStepsCount: Int
    public let warnings: [String]
}

/// Outcome of executing a `RecipeIR` (metadata-only summary — never embeds clipboard/selection secrets).
public struct RecipeExecutionReport: Equatable, Sendable {
    public let recipeID: String
    public let recipeName: String
    public let stepsExecuted: Int
    public let summary: String
    public let canUndo: Bool
}

/// Outcome of `undoLastRecipe()`.
public struct UndoReport: Equatable, Sendable {
    public let recipeName: String
    public let undoneCount: Int
    public let summary: String
}

/// Record returned when a host applies a window layout action so undo targets the exact mutated window.
public struct WindowMutationRecord: Codable, Equatable, Sendable {
    public let title: String
    public let windowKey: String?
    public let previousFrame: CGRect?
    public let appliedFrame: CGRect?

    public init(title: String, windowKey: String? = nil, previousFrame: CGRect? = nil, appliedFrame: CGRect? = nil) {
        self.title = title
        self.windowKey = windowKey
        self.previousFrame = previousFrame
        self.appliedFrame = appliedFrame
    }
}

/// Atomic paste outcome returning previous text and the exact pasteboard generation written.
public struct PasteWriteOutcome: Equatable, Sendable {
    public let previousText: String?
    public let writtenChangeCount: Int?

    public init(previousText: String?, writtenChangeCount: Int?) {
        self.previousText = previousText
        self.writtenChangeCount = writtenChangeCount
    }
}

/// Host execution bridge implemented by `PerglassesApp` (`RecipeHostBridge.swift`) or a mock in unit tests.
public protocol RecipeHostDelegate: Sendable {
    func pasteText(_ text: String, autoPaste: Bool) async throws -> String?
    func openPathOrApp(_ path: String, revealInFinder: Bool) async throws
    func openURL(_ url: URL) async throws
    func performWindowAction(_ action: WindowAction) async throws -> String
    func undoLastWindowLayout() async throws
    func lookupDictionary(_ query: String) async -> String?
    func searchIndex(_ query: String, kind: String?) async -> String
    func notify(title: String, body: String) async
    func runAIVerb(instruction: String, input: String) async throws -> String
    func runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) async throws -> String

    // Optional generation-bound / window-bound / hash-pinned extensions with backward-compatible defaults.
    func pasteTextWithRecord(_ text: String, autoPaste: Bool) async throws -> PasteWriteOutcome
    func restoreClipboardText(_ text: String, expectedChangeCount: Int?) async throws -> (restored: Bool, newChangeCount: Int?)
    func performWindowActionWithRecord(_ action: WindowAction) async throws -> WindowMutationRecord
    func undoWindowLayout(windowKey: String?, previousFrame: CGRect?, appliedFrame: CGRect?) async throws -> Bool
    func runSignedScript(executablePath: String, expectedBinarySHA256: String?, argv: [String], timeoutMs: Int) async throws -> String
    func performBrokerControlAction(bundleID: String, operation: String, targetLabel: String?, value: String?) async throws -> String
}

public extension RecipeHostDelegate {
    func pasteTextWithRecord(_ text: String, autoPaste: Bool) async throws -> PasteWriteOutcome {
        let prev = try await pasteText(text, autoPaste: autoPaste)
        return PasteWriteOutcome(previousText: prev, writtenChangeCount: nil)
    }

    func restoreClipboardText(_ text: String, expectedChangeCount: Int?) async throws -> (restored: Bool, newChangeCount: Int?) {
        _ = try await pasteText(text, autoPaste: false)
        return (true, nil)
    }

    func performWindowActionWithRecord(_ action: WindowAction) async throws -> WindowMutationRecord {
        let title = try await performWindowAction(action)
        return WindowMutationRecord(title: title)
    }

    func undoWindowLayout(windowKey: String?, previousFrame: CGRect?, appliedFrame: CGRect?) async throws -> Bool {
        try await undoLastWindowLayout()
        return true
    }

    func runSignedScript(executablePath: String, expectedBinarySHA256: String?, argv: [String], timeoutMs: Int) async throws -> String {
        try await runSignedScript(executablePath: executablePath, argv: argv, timeoutMs: timeoutMs)
    }

    /// Fails closed unless the host explicitly binds T3 steps to an active human-minted broker grant.
    func performBrokerControlAction(bundleID: String, operation: String, targetLabel: String?, value: String?) async throws -> String {
        throw RecipeExecutionError.t3GrantRequired(bundleID)
    }
}

/// Persisted T1 inverse-operation journal (`recipe-undo.json`, 0600 perms, last 20 runs).
public final class RecipeUndoJournal: @unchecked Sendable {
    public enum InverseOp: Codable, Equatable, Sendable {
        case moveFileBack(
            currentPath: String,
            originalPath: String,
            expectedMtime: Double,
            expectedMtimeSec: Int64? = nil,
            expectedMtimeNsec: Int64? = nil,
            expectedSize: UInt64? = nil,
            expectedInode: UInt64? = nil,
            expectedDev: Int32? = nil,
            expectedCurrentParent: String? = nil,
            expectedOriginalParent: String? = nil
        )
        case undoWindowLayout(
            windowKey: String? = nil,
            previousFrame: CGRect? = nil,
            appliedFrame: CGRect? = nil
        )
        case restoreClipboardText(String, expectedChangeCount: Int? = nil)
    }

    public struct Record: Codable, Equatable, Sendable {
        public let id: UUID
        public let recipeID: String
        public let recipeName: String
        public let recordedAt: Date
        public var ops: [InverseOp]
    }

    private let fileURL: URL?
    private let lock = NSLock()
    private var records: [Record] = []

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Record].self, from: data) {
            records = decoded
        }
    }

    public var count: Int { lock.withLock { records.count } }

    public func push(_ record: Record) throws {
        guard !record.ops.isEmpty else { return }
        try lock.withLock {
            var candidate = records
            candidate.append(record)
            if candidate.count > 20 { candidate.removeFirst(candidate.count - 20) }
            try persistRecordsLocked(candidate)
            records = candidate
        }
    }

    public func peekLatest() -> Record? {
        lock.withLock { records.last }
    }

    public func replaceLatest(_ record: Record) throws {
        try lock.withLock {
            guard let idx = records.lastIndex(where: { $0.id == record.id }) else { return }
            var candidate = records
            candidate[idx] = record
            try persistRecordsLocked(candidate)
            records = candidate
        }
    }

    public func removeRecord(id: UUID) throws {
        try lock.withLock {
            var candidate = records
            candidate.removeAll { $0.id == id }
            try persistRecordsLocked(candidate)
            records = candidate
        }
    }

    public func popLatest() -> Record? {
        lock.withLock {
            guard !records.isEmpty else { return nil }
            var candidate = records
            let last = candidate.removeLast()
            if (try? persistRecordsLocked(candidate)) != nil {
                records = candidate
            }
            return last
        }
    }

    private func persistRecordsLocked(_ list: [Record]) throws {
        guard let fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(list)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

/// Deterministic, human-gesture-gated execution engine for `RecipeIR` with dry-run planning and T1 undo journal.
public final class RecipeExecutor: @unchecked Sendable {
    private static let urlQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?/")
        return allowed
    }()

    private let issuer: HumanGestureIssuer
    private let contextResolver: ContextResolver?
    private let host: RecipeHostDelegate
    private let trustStore: LocalRecipeTrustStore?
    public let undoJournal: RecipeUndoJournal
    private let lock = NSLock()
    /// Replay cache keyed by token UUID -> expiry date; expired entries are pruned on every verification.
    private var consumedTokens: [UUID: Date] = [:]

    public init(
        issuer: HumanGestureIssuer,
        contextResolver: ContextResolver?,
        host: RecipeHostDelegate,
        undoJournal: RecipeUndoJournal = RecipeUndoJournal(),
        trustStore: LocalRecipeTrustStore? = nil
    ) {
        self.issuer = issuer
        self.contextResolver = contextResolver
        self.host = host
        self.undoJournal = undoJournal
        self.trustStore = trustStore
    }

    // MARK: - Dry-Run Planner (Zero Side Effects)

    public func dryRun(recipe: RecipeIR, context: ContextPacket, queryArgument: String = "") async -> RecipeDryRunPlan {
        var warnings: [String] = []
        do {
            try RecipeValidator.validate(recipe)
        } catch {
            warnings.append(error.localizedDescription)
        }
        if !recipe.isApproved {
            warnings.append("Not yet pinned (SHA-256 digest approval required)")
        }
        if context.clipboardConcealed && recipe.requiredContext.contains(.readClipboard) {
            warnings.append("Clipboard is concealed/protected; {{clipboard}} will remain empty")
        }

        let resolvedCtx = await resolveTemplateVariables(for: recipe, context: context, queryArgument: queryArgument)
        warnings.append(contentsOf: resolvedCtx.warnings)

        var resolvedSteps: [RecipeDryRunPlan.ResolvedStep] = []
        for (idx, step) in recipe.steps.enumerated() {
            let (title, detail) = describeStep(step, vars: resolvedCtx.vars)
            resolvedSteps.append(RecipeDryRunPlan.ResolvedStep(
                id: idx,
                title: title,
                detail: detail,
                tier: step.capabilityTier,
                isUndoable: step.isUndoableT1
            ))
        }
        let tier = recipe.computedTier()
        let requiresApproval = !recipe.isApproved || tier >= .t2DestructiveOrExternal
        let undoCount = resolvedSteps.filter(\.isUndoable).count
        return RecipeDryRunPlan(
            recipeID: recipe.id,
            steps: resolvedSteps,
            effectiveTier: tier,
            requiresApproval: requiresApproval,
            undoableStepsCount: undoCount,
            warnings: warnings
        )
    }

    // MARK: - Execute (Strictly Requires Unforgeable Single-Use HumanGestureToken)

    public func execute(
        recipe: RecipeIR,
        context: ContextPacket,
        token: HumanGestureToken?,
        allowUnapprovedOnce: Bool = false,
        queryArgument: String = "",
        now: Date = Date()
    ) async throws -> RecipeExecutionReport {
        try verifyAndConsume(token: token, expectedRecipeID: recipe.id, now: now)

        do {
            try RecipeValidator.validate(recipe)
        } catch {
            throw RecipeExecutionError.validationFailed(error.localizedDescription)
        }

        if !allowUnapprovedOnce && !recipe.isApproved {
            throw RecipeExecutionError.unapprovedRecipe(recipe.name)
        }

        // Enforce explicit per-run T2 confirmation bound to dry-run review.
        if recipe.computedTier() >= .t2DestructiveOrExternal, token?.confirmedT2 != true {
            throw RecipeExecutionError.t2ConfirmationRequired(recipe.name)
        }

        let resolvedCtx = await resolveTemplateVariables(for: recipe, context: context, queryArgument: queryArgument)
        var vars = resolvedCtx.vars
        let unavailableKeys = resolvedCtx.unavailableKeys
        var inverseOps: [RecipeUndoJournal.InverseOp] = []
        var lastOutput = ""

        var didPersistInverse = false
        func persistInverseOpsIfNeeded() throws {
            guard !didPersistInverse, !inverseOps.isEmpty else { return }
            try undoJournal.push(RecipeUndoJournal.Record(
                id: UUID(),
                recipeID: recipe.id,
                recipeName: recipe.name,
                recordedAt: now,
                ops: inverseOps
            ))
            didPersistInverse = true
            inverseOps.removeAll()
        }

        do {
            for step in recipe.steps {
                switch step {
                case let .transformText(mode, input):
                    try ensureReferencedContextAvailable(in: input, unavailableKeys: unavailableKeys)
                    let resolved = expand(input, vars: vars, lastOutput: lastOutput)
                    lastOutput = Self.applyTransform(mode: mode, text: resolved)
                    vars["last"] = lastOutput

                case let .pasteText(template, autoPaste):
                    try ensureReferencedContextAvailable(in: template, unavailableKeys: unavailableKeys)
                    let resolved = expand(template, vars: vars, lastOutput: lastOutput)
                    let writeOutcome = try await host.pasteTextWithRecord(resolved, autoPaste: autoPaste)
                    if let previousClip = writeOutcome.previousText, !context.clipboardConcealed {
                        inverseOps.append(.restoreClipboardText(previousClip, expectedChangeCount: writeOutcome.writtenChangeCount))
                    }
                    lastOutput = resolved

                case let .openPathOrApp(path, reveal):
                    try ensureReferencedContextAvailable(in: path, unavailableKeys: unavailableKeys)
                    let raw = expand(path, vars: vars, lastOutput: lastOutput)
                    try RecipeValidator.validateSafePath(raw)
                    let resolved = (raw as NSString).expandingTildeInPath
                    try Self.validateRuntimePathContainment(resolved, allowApps: true)
                    try await host.openPathOrApp(resolved, revealInFinder: reveal)

                case let .openURL(template):
                    try ensureReferencedContextAvailable(in: template, unavailableKeys: unavailableKeys)
                    guard let url = resolveSafeURL(template: template, vars: vars, lastOutput: lastOutput) else {
                        throw RecipeExecutionError.stepFailed("Invalid http/https URL")
                    }
                    try await host.openURL(url)

                case let .moveOrRenameFile(source, destination, createParents):
                    try ensureReferencedContextAvailable(in: source, unavailableKeys: unavailableKeys)
                    try ensureReferencedContextAvailable(in: destination, unavailableKeys: unavailableKeys)
                    let rawSrc = expand(source, vars: vars, lastOutput: lastOutput)
                    let rawDst = expand(destination, vars: vars, lastOutput: lastOutput)
                    try RecipeValidator.validateSafePath(rawSrc)
                    try RecipeValidator.validateSafePath(rawDst)
                    let dstHasTrailingSlash = rawDst.hasSuffix("/")
                    let src = (rawSrc as NSString).expandingTildeInPath
                    let dst = (rawDst as NSString).expandingTildeInPath
                    guard !src.isEmpty, !dst.isEmpty else {
                        throw RecipeExecutionError.stepFailed("Source or destination path is empty")
                    }
                    try Self.validateRuntimePathContainment(src, allowApps: false)
                    try Self.validateRuntimePathContainment(dst, allowApps: false)
                    let fm = FileManager.default
                    guard Self.lstatEntry(atPath: src) != nil else {
                        throw RecipeExecutionError.stepFailed("Source path not found")
                    }
                    let srcURL = URL(fileURLWithPath: src)
                    let origParent = srcURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                    var dstURL = URL(fileURLWithPath: dst)
                    var isDir: ObjCBool = false
                    let dstExists = fm.fileExists(atPath: dst, isDirectory: &isDir)
                    // Treat destination as directory ONLY when it is an existing directory or explicitly ends with '/'.
                    let treatAsDirectory = (dstExists && isDir.boolValue) || dstHasTrailingSlash
                    if treatAsDirectory {
                        if createParents && !dstExists {
                            try fm.createDirectory(at: dstURL, withIntermediateDirectories: true)
                        }
                        dstURL = dstURL.appendingPathComponent(srcURL.lastPathComponent)
                    } else if createParents {
                        try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    }
                    try fm.moveItem(at: srcURL, to: dstURL)
                    let currParent = dstURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                    guard let postStat = Self.lstatEntry(atPath: dstURL.path) else {
                        // Roll back the move immediately if we cannot verify metadata for the undo journal.
                        try? fm.moveItem(at: dstURL, to: srcURL)
                        throw RecipeExecutionError.stepFailed("Moved file metadata could not be verified")
                    }
                    inverseOps.append(.moveFileBack(
                        currentPath: dstURL.path,
                        originalPath: srcURL.path,
                        expectedMtime: postStat.mtime,
                        expectedMtimeSec: postStat.mtimeSec,
                        expectedMtimeNsec: postStat.mtimeNsec,
                        expectedSize: postStat.size,
                        expectedInode: postStat.inode,
                        expectedDev: postStat.dev,
                        expectedCurrentParent: currParent,
                        expectedOriginalParent: origParent
                    ))
                    lastOutput = dstURL.path
                    vars["last"] = lastOutput

                case let .windowAction(action):
                    let record = try await host.performWindowActionWithRecord(action)
                    lastOutput = record.title
                    inverseOps.append(.undoWindowLayout(
                        windowKey: record.windowKey,
                        previousFrame: record.previousFrame,
                        appliedFrame: record.appliedFrame
                    ))

                case let .dictionaryLookup(query):
                    try ensureReferencedContextAvailable(in: query, unavailableKeys: unavailableKeys)
                    let resolved = expand(query, vars: vars, lastOutput: lastOutput)
                    lastOutput = await host.lookupDictionary(resolved) ?? "No definition found"
                    vars["last"] = lastOutput

                case let .searchIndex(query, kind):
                    try ensureReferencedContextAvailable(in: query, unavailableKeys: unavailableKeys)
                    let resolved = expand(query, vars: vars, lastOutput: lastOutput)
                    lastOutput = await host.searchIndex(resolved, kind: kind)
                    vars["last"] = lastOutput

                case let .notify(title, body):
                    try ensureReferencedContextAvailable(in: title, unavailableKeys: unavailableKeys)
                    try ensureReferencedContextAvailable(in: body, unavailableKeys: unavailableKeys)
                    let t = expand(title, vars: vars, lastOutput: lastOutput)
                    let b = expand(body, vars: vars, lastOutput: lastOutput)
                    await host.notify(title: t, body: b)

                case let .aiVerb(instruction, inputTemplate, outputTarget):
                    try ensureReferencedContextAvailable(in: inputTemplate, unavailableKeys: unavailableKeys)
                    let resolvedInput = expand(inputTemplate, vars: vars, lastOutput: lastOutput)
                    let output = try await host.runAIVerb(instruction: instruction, input: resolvedInput)
                    lastOutput = output
                    vars["last"] = output
                    if outputTarget == "paste" || outputTarget == "clipboard" {
                        let writeOutcome = try await host.pasteTextWithRecord(output, autoPaste: outputTarget == "paste")
                        if let prev = writeOutcome.previousText, !context.clipboardConcealed {
                            inverseOps.append(.restoreClipboardText(prev, expectedChangeCount: writeOutcome.writtenChangeCount))
                        }
                    }

                case let .runSignedScript(executablePath, argv, timeoutMs):
                    for arg in argv {
                        try ensureReferencedContextAvailable(in: arg, unavailableKeys: unavailableKeys)
                    }
                    let (canonicalExec, liveSHA) = try RecipeValidator.validateExecutablePath(executablePath, requireExists: true)
                    let expectedSHA: String?
                    if let trustStore {
                        // Bind execution strictly to the locally approved SHA-256 binary digest!
                        guard let pinnedSHA = trustStore.approvedBinarySHA256(forCanonicalPath: canonicalExec, recipeID: recipe.id),
                              let liveSHA, pinnedSHA == liveSHA else {
                            throw RecipeExecutionError.stepFailed("Executable binary does not match locally approved SHA-256 digest")
                        }
                        expectedSHA = pinnedSHA
                    } else {
                        expectedSHA = liveSHA
                    }
                    let expandedArgv = argv.map { expand($0, vars: vars, lastOutput: lastOutput) }
                    lastOutput = try await host.runSignedScript(
                        executablePath: canonicalExec,
                        expectedBinarySHA256: expectedSHA,
                        argv: expandedArgv,
                        timeoutMs: timeoutMs
                    )
                    vars["last"] = lastOutput

                case let .brokerControlAction(bundleID, operation, targetLabel, value):
                    if let value {
                        try ensureReferencedContextAvailable(in: value, unavailableKeys: unavailableKeys)
                    }
                    let expandedValue = value.map { expand($0, vars: vars, lastOutput: lastOutput) }
                    lastOutput = try await host.performBrokerControlAction(
                        bundleID: bundleID,
                        operation: operation,
                        targetLabel: targetLabel,
                        value: expandedValue
                    )
                    vars["last"] = lastOutput
                }
            }

            try persistInverseOpsIfNeeded()
        } catch {
            // Preserve undo records for any already-committed steps before propagating the step error!
            try? persistInverseOpsIfNeeded()
            throw error
        }

        let canUndo = undoJournal.peekLatest()?.recipeID == recipe.id
        return RecipeExecutionReport(
            recipeID: recipe.id,
            recipeName: recipe.name,
            stepsExecuted: recipe.steps.count,
            summary: "Ran \(recipe.name) (\(recipe.steps.count) step\(recipe.steps.count == 1 ? "" : "s"))",
            canUndo: canUndo
        )
    }

    // MARK: - T1 Undo Journal (Retains Record Until Success, Fail-Closed No-Follow File Checks)

    public func undoLastRecipe(token: HumanGestureToken?, now: Date = Date()) async throws -> UndoReport {
        try verifyAndConsume(token: token, expectedRecipeID: "undo.last", now: now)
        guard var record = undoJournal.peekLatest() else {
            throw RecipeExecutionError.nothingToUndo
        }
        var undone = 0
        var activeClipGenOverride: Int?
        while let op = record.ops.last {
            switch op {
            case let .moveFileBack(
                currentPath, originalPath, expectedMtime, expectedMtimeSec, expectedMtimeNsec,
                expectedSize, expectedInode, expectedDev, expectedCurrentParent, expectedOriginalParent
            ):
                // Fail-closed no-follow lstat + parent identity + exact nanosecond timestamp verification.
                guard let expectedInode, let expectedDev, let expectedSize else {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Legacy undo record lacks file identity metadata")
                }
                if let expectedCurrentParent {
                    let liveCurrParent = URL(fileURLWithPath: currentPath).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                    guard liveCurrParent == expectedCurrentParent else {
                        throw RecipeExecutionError.undoAbortedInterveningEdit("Current parent directory changed")
                    }
                }
                if let expectedOriginalParent {
                    let liveOrigParent = URL(fileURLWithPath: originalPath).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                    guard liveOrigParent == expectedOriginalParent else {
                        throw RecipeExecutionError.undoAbortedInterveningEdit("Original parent directory changed")
                    }
                }
                guard let currentStat = Self.lstatEntry(atPath: currentPath) else {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Moved file no longer exists")
                }
                if currentStat.isSymlink {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Moved path is now a symlink")
                }
                if Self.lstatEntry(atPath: originalPath) != nil {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Original path is already occupied")
                }
                guard currentStat.inode == expectedInode,
                      currentStat.dev == expectedDev,
                      currentStat.size == expectedSize else {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("File identity or size changed after move")
                }
                if let expectedMtimeSec, let expectedMtimeNsec {
                    guard currentStat.mtimeSec == expectedMtimeSec && currentStat.mtimeNsec == expectedMtimeNsec else {
                        throw RecipeExecutionError.undoAbortedInterveningEdit("File modification timestamp changed after move")
                    }
                } else if expectedMtime <= 0 || currentStat.mtime != expectedMtime {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("File modification timestamp changed after move")
                }
                try FileManager.default.moveItem(atPath: currentPath, toPath: originalPath)
                undone += 1

            case let .undoWindowLayout(windowKey, previousFrame, appliedFrame):
                let restored = try await host.undoWindowLayout(
                    windowKey: windowKey,
                    previousFrame: previousFrame,
                    appliedFrame: appliedFrame
                )
                if !restored {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Target window changed or closed since layout")
                }
                undone += 1

            case let .restoreClipboardText(prev, expectedChangeCount):
                let expected = activeClipGenOverride ?? expectedChangeCount
                let result = try await host.restoreClipboardText(prev, expectedChangeCount: expected)
                if !result.restored {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Clipboard changed since recipe ran")
                }
                activeClipGenOverride = result.newChangeCount
                undone += 1
            }

            // Durably acknowledge each completed inverse op before proceeding to the next.
            record.ops.removeLast()
            if record.ops.isEmpty {
                try undoJournal.removeRecord(id: record.id)
            } else {
                try undoJournal.replaceLatest(record)
            }
        }
        return UndoReport(
            recipeName: record.recipeName,
            undoneCount: undone,
            summary: "Undid \(record.recipeName) (\(undone) step\(undone == 1 ? "" : "s"))"
        )
    }

    // MARK: - Internal Helpers

    private struct FileStatInfo {
        let inode: UInt64
        let dev: Int32
        let size: UInt64
        let mtime: Double
        let mtimeSec: Int64
        let mtimeNsec: Int64
        let isSymlink: Bool
    }

    private static func lstatEntry(atPath path: String) -> FileStatInfo? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        let sec = Int64(st.st_mtimespec.tv_sec)
        let nsec = Int64(st.st_mtimespec.tv_nsec)
        let mtime = Double(sec) + Double(nsec) / 1_000_000_000.0
        let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK
        return FileStatInfo(
            inode: st.st_ino,
            dev: st.st_dev,
            size: UInt64(max(0, st.st_size)),
            mtime: mtime,
            mtimeSec: sec,
            mtimeNsec: nsec,
            isSymlink: isSymlink
        )
    }

    /// Enforces runtime path containment (post template expansion and symlink resolution) so expanded
    /// templates or late symlink changes cannot escape user home, temp dir, or standard app folders.
    private static func validateRuntimePathContainment(_ expandedPath: String, allowApps: Bool) throws {
        guard expandedPath.hasPrefix("/") else {
            throw RecipeExecutionError.stepFailed("Path must be absolute")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        var roots = [home, tmp, "/private/tmp", "/tmp"]
        if allowApps {
            roots.append(contentsOf: ["/Applications", "/System/Applications"])
        }
        let canonicalRoots = roots.map {
            FileManager.default.fileExists(atPath: $0)
                ? URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
                : URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        let fm = FileManager.default
        var probe = URL(fileURLWithPath: expandedPath).standardizedFileURL
        while !fm.fileExists(atPath: probe.path) && probe.path != "/" {
            probe.deleteLastPathComponent()
        }
        let resolved = fm.fileExists(atPath: probe.path)
            ? probe.resolvingSymlinksInPath().standardizedFileURL.path
            : URL(fileURLWithPath: expandedPath).standardizedFileURL.path
        guard canonicalRoots.contains(where: { resolved == $0 || resolved.hasPrefix($0 + "/") }) else {
            throw RecipeExecutionError.stepFailed("Path escapes allowed local filesystem roots")
        }
    }

    private func verifyAndConsume(token: HumanGestureToken?, expectedRecipeID: String, now: Date) throws {
        guard let token else { throw RecipeExecutionError.missingOrForgedGestureToken }
        guard token.secretNonce == issuer.secretNonce else { throw RecipeExecutionError.missingOrForgedGestureToken }
        guard token.recipeID == expectedRecipeID else { throw RecipeExecutionError.tokenRecipeMismatch }
        guard now <= token.expiresAt else { throw RecipeExecutionError.expiredGestureToken }
        let inserted: Bool = lock.withLock {
            // Prune expired token IDs so the replay cache stays strictly bounded over app lifetime.
            consumedTokens = consumedTokens.filter { $0.value >= now }
            if consumedTokens[token.id] != nil {
                return false
            }
            consumedTokens[token.id] = token.expiresAt
            return true
        }
        guard inserted else { throw RecipeExecutionError.replayedGestureToken }
    }

    private struct ResolvedContext {
        var vars: [String: String]
        var unavailableKeys: Set<String>
        var warnings: [String]
    }

    private func resolveTemplateVariables(
        for recipe: RecipeIR,
        context: ContextPacket,
        queryArgument: String
    ) async -> ResolvedContext {
        var vars: [String: String] = [
            "query": queryArgument,
            "frontmost.app": context.frontmostAppName ?? "",
            "frontmost.bundle": context.frontmostBundleID ?? "",
            "date": Self.isoDateString(),
        ]
        var unavailable: Set<String> = []
        var warnings: [String] = []
        let reqs = Set(recipe.requiredContext)

        if reqs.contains(.readSelection) {
            if let resolver = contextResolver, let h = context.selectionHandle {
                do {
                    if let text = try await resolver.resolveSelection(h), !text.isEmpty {
                        vars["selection"] = text
                    } else {
                        vars["selection"] = ""
                        unavailable.insert("selection")
                    }
                } catch {
                    vars["selection"] = ""
                    unavailable.insert("selection")
                    warnings.append(error.localizedDescription)
                }
            } else {
                vars["selection"] = ""
                unavailable.insert("selection")
            }
        }

        if reqs.contains(.readFinderSelection) {
            if let resolver = contextResolver, let h = context.finderHandles {
                do {
                    let paths = try await resolver.resolveFinderPaths(h)
                    if let first = paths.first, !first.isEmpty {
                        vars["finder.first"] = first
                        vars["finder.all"] = paths.joined(separator: "\n")
                    } else {
                        vars["finder.first"] = ""
                        vars["finder.all"] = ""
                        unavailable.insert("finder.first")
                        unavailable.insert("finder.all")
                    }
                } catch {
                    vars["finder.first"] = ""
                    vars["finder.all"] = ""
                    unavailable.insert("finder.first")
                    unavailable.insert("finder.all")
                    warnings.append(error.localizedDescription)
                }
            } else {
                vars["finder.first"] = ""
                vars["finder.all"] = ""
                unavailable.insert("finder.first")
                unavailable.insert("finder.all")
            }
        }

        if reqs.contains(.readClipboard) {
            if context.clipboardConcealed {
                vars["clipboard"] = ""
                unavailable.insert("clipboard")
            } else if let resolver = contextResolver, let h = context.clipboardHandle {
                do {
                    if let text = try await resolver.resolveClipboardText(h), !text.isEmpty {
                        vars["clipboard"] = text
                    } else {
                        vars["clipboard"] = ""
                        unavailable.insert("clipboard")
                    }
                } catch {
                    vars["clipboard"] = ""
                    unavailable.insert("clipboard")
                    warnings.append(error.localizedDescription)
                }
            } else {
                vars["clipboard"] = ""
                unavailable.insert("clipboard")
            }
        }

        // Mark ANY known context placeholder unavailable if it was not explicitly resolved (even if undeclared in requiredContext).
        for knownKey in ["selection", "finder.first", "finder.all", "clipboard"] {
            if vars[knownKey] == nil || vars[knownKey]?.isEmpty == true {
                vars[knownKey] = ""
                unavailable.insert(knownKey)
            }
        }

        return ResolvedContext(vars: vars, unavailableKeys: unavailable, warnings: warnings)
    }

    private func ensureReferencedContextAvailable(in template: String, unavailableKeys: Set<String>) throws {
        for key in unavailableKeys where template.contains("{{\(key)}}") {
            throw RecipeExecutionError.stepFailed("Required context '\(key)' is concealed, stale, or unavailable")
        }
    }

    /// Single-pass placeholder substitution: scans `template` once left-to-right so substituted values
    /// (clipboard, selection, last output) are NEVER re-parsed for nested `{{...}}` placeholders.
    public func expand(_ template: String, vars: [String: String], lastOutput: String) -> String {
        var lookup = vars
        lookup["last"] = lastOutput
        return Self.singlePassExpand(template, lookup: lookup, transformValue: { $0 })
    }

    private func resolveSafeURL(template: String, vars: [String: String], lastOutput: String) -> URL? {
        var lookup = vars
        lookup["last"] = lastOutput
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{{"), trimmed.hasSuffix("}}"),
           trimmed.range(of: "}}")?.upperBound == trimmed.endIndex {
            // Whole template is a single variable holding a URL
            let resolved = Self.singlePassExpand(trimmed, lookup: lookup, transformValue: { $0 })
            guard let url = URL(string: resolved),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        // Fixed-authority URL template: reject any placeholder inside scheme/authority/host/port!
        guard let schemeRange = trimmed.range(of: "://") else { return nil }
        let afterScheme = trimmed[schemeRange.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authorityPart = String(afterScheme[..<authorityEnd])
        guard !authorityPart.contains("{{"), !authorityPart.contains("}}"),
              let probeURL = URL(string: String(trimmed[..<authorityEnd])),
              let fixedScheme = probeURL.scheme?.lowercased(),
              (fixedScheme == "http" || fixedScheme == "https"),
              let fixedHost = probeURL.host?.lowercased(), !fixedHost.isEmpty else {
            return nil
        }

        let resolved = Self.singlePassExpand(trimmed, lookup: lookup) { value in
            value.addingPercentEncoding(withAllowedCharacters: Self.urlQueryValueAllowed) ?? value
        }
        guard let url = URL(string: resolved),
              url.scheme?.lowercased() == fixedScheme,
              url.host?.lowercased() == fixedHost,
              url.port == probeURL.port else {
            return nil
        }
        return url
    }

    private static func singlePassExpand(
        _ template: String,
        lookup: [String: String],
        transformValue: (String) -> String
    ) -> String {
        var result = ""
        result.reserveCapacity(template.count)
        var cursor = template.startIndex
        while cursor < template.endIndex {
            guard let open = template.range(of: "{{", range: cursor..<template.endIndex) else {
                result.append(contentsOf: template[cursor...])
                break
            }
            result.append(contentsOf: template[cursor..<open.lowerBound])
            guard let close = template.range(of: "}}", range: open.upperBound..<template.endIndex) else {
                result.append(contentsOf: template[open.lowerBound...])
                break
            }
            let key = String(template[open.upperBound..<close.lowerBound])
            if let value = lookup[key] {
                result.append(transformValue(value))
            } else {
                result.append(contentsOf: template[open.lowerBound..<close.upperBound])
            }
            cursor = close.upperBound
        }
        return result
    }

    private func describeStep(_ step: RecipeStep, vars: [String: String]) -> (String, String) {
        switch step {
        case let .pasteText(template, autoPaste):
            let resolved = expand(template, vars: vars, lastOutput: "{{last}}")
            return (autoPaste ? "Paste Text" : "Copy Text", String(resolved.prefix(80)))
        case let .openPathOrApp(path, reveal):
            let resolved = expand(path, vars: vars, lastOutput: "")
            return (reveal ? "Reveal in Finder" : "Open Path / App", resolved)
        case let .openURL(template):
            let resolved = resolveSafeURL(template: template, vars: vars, lastOutput: "")?.absoluteString
                ?? expand(template, vars: vars, lastOutput: "")
            return ("Open URL", resolved)
        case let .moveOrRenameFile(src, dst, _):
            return ("Move / Rename File", "\(expand(src, vars: vars, lastOutput: "")) → \(expand(dst, vars: vars, lastOutput: ""))")
        case let .windowAction(action):
            return ("Window Layout", action.title)
        case let .dictionaryLookup(query):
            return ("Dictionary Lookup", expand(query, vars: vars, lastOutput: ""))
        case let .searchIndex(query, kind):
            let suffix = kind.map { " (\($0))" } ?? ""
            return ("Search Local Index", expand(query, vars: vars, lastOutput: "") + suffix)
        case let .transformText(mode, input):
            return ("Transform (\(mode))", expand(input, vars: vars, lastOutput: ""))
        case let .notify(title, body):
            return ("Notify: \(expand(title, vars: vars, lastOutput: ""))", expand(body, vars: vars, lastOutput: ""))
        case let .aiVerb(instruction, _, target):
            return ("AI Verb → \(target)", instruction)
        case let .runSignedScript(exec, argv, _):
            return ("Run CLI Tool", ([exec] + argv).joined(separator: " "))
        case let .brokerControlAction(bundleID, operation, targetLabel, _):
            let target = targetLabel.map { " '\($0)'" } ?? ""
            return ("T3 OS Action (\(operation))", "\(bundleID)\(target) [requires broker grant]")
        }
    }

    public static func applyTransform(mode: String, text: String) -> String {
        switch mode.lowercased() {
        case "uppercase":
            return text.uppercased()
        case "lowercase":
            return text.lowercased()
        case "titlecase":
            return text.capitalized
        case "trim":
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "slug":
            let lowered = text.lowercased()
            let allowed = lowered.map { ch -> Character in
                (ch.isLetter || ch.isNumber) ? ch : "-"
            }
            return String(allowed).split(separator: "-").joined(separator: "-")
        case "jsonpretty":
            if let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: pretty, encoding: .utf8) {
                return str
            }
            return text
        case "stripmarkdown":
            return text
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "# ", with: "")
        default:
            return text
        }
    }

    private static func isoDateString() -> String {
        CachedFormatters.formatDate(
            Date(),
            format: "yyyy-MM-dd",
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .current,
            gregorian: true
        )
    }
}
