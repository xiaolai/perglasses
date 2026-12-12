import Foundation

/// Single-use, 5-second-TTL human gesture token minted EXCLUSIVELY by `PerglassesApp` UI event handlers.
/// `PerglassesCLI` / `MCPServer` cannot import `PerglassesLauncher` (compile-time wall) and cannot hold a
/// `HumanGestureIssuer` (runtime wall).
public struct HumanGestureToken: Sendable, Equatable {
    public let id: UUID
    public let recipeID: String
    public let issuedAt: Date
    public let expiresAt: Date
    fileprivate let secretNonce: UUID

    fileprivate init(id: UUID = UUID(), recipeID: String, issuedAt: Date, ttlSeconds: TimeInterval, secretNonce: UUID) {
        self.id = id
        self.recipeID = recipeID
        self.issuedAt = issuedAt
        self.expiresAt = issuedAt.addingTimeInterval(ttlSeconds)
        self.secretNonce = secretNonce
    }
}

/// Exclusive issuer for `HumanGestureToken` (instantiated inside `PerglassesApp` and injected into `RecipeExecutor`).
public final class HumanGestureIssuer: @unchecked Sendable {
    public static let defaultTTLSeconds: TimeInterval = 5.0
    fileprivate let secretNonce = UUID()

    public init() {}

    public func issue(forRecipeID recipeID: String, now: Date = Date(), ttlSeconds: TimeInterval = defaultTTLSeconds) -> HumanGestureToken {
        HumanGestureToken(recipeID: recipeID, issuedAt: now, ttlSeconds: ttlSeconds, secretNonce: secretNonce)
    }
}

/// Errors thrown by `RecipeExecutor`.
public enum RecipeExecutionError: Error, Equatable, Sendable, LocalizedError {
    case missingOrForgedGestureToken
    case expiredGestureToken
    case replayedGestureToken
    case tokenRecipeMismatch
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

/// Outcome of executing a `RecipeIR`.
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
}

/// Persisted T1 inverse-operation journal (`recipe-undo.json`, 0600 perms, last 20 runs).
public final class RecipeUndoJournal: @unchecked Sendable {
    public enum InverseOp: Codable, Equatable, Sendable {
        case moveFileBack(currentPath: String, originalPath: String, expectedMtime: Double)
        case undoWindowLayout
        case restoreClipboardText(String)
    }

    public struct Record: Codable, Equatable, Sendable {
        public let id: UUID
        public let recipeID: String
        public let recipeName: String
        public let recordedAt: Date
        public let ops: [InverseOp]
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

    public func push(_ record: Record) {
        guard !record.ops.isEmpty else { return }
        lock.withLock {
            records.append(record)
            if records.count > 20 { records.removeFirst(records.count - 20) }
            persistLocked()
        }
    }

    public func popLatest() -> Record? {
        lock.withLock {
            guard !records.isEmpty else { return nil }
            let last = records.removeLast()
            persistLocked()
            return last
        }
    }

    private func persistLocked() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

/// Deterministic, human-gesture-gated execution engine for `RecipeIR` with dry-run planning and T1 undo journal.
public final class RecipeExecutor: @unchecked Sendable {
    private let issuer: HumanGestureIssuer
    private let contextResolver: ContextResolver?
    private let host: RecipeHostDelegate
    public let undoJournal: RecipeUndoJournal
    private let lock = NSLock()
    private var consumedTokens: Set<UUID> = []

    public init(
        issuer: HumanGestureIssuer,
        contextResolver: ContextResolver?,
        host: RecipeHostDelegate,
        undoJournal: RecipeUndoJournal = RecipeUndoJournal()
    ) {
        self.issuer = issuer
        self.contextResolver = contextResolver
        self.host = host
        self.undoJournal = undoJournal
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

        let vars = await resolveTemplateVariables(for: recipe, context: context, queryArgument: queryArgument)
        var resolvedSteps: [RecipeDryRunPlan.ResolvedStep] = []
        for (idx, step) in recipe.steps.enumerated() {
            let (title, detail) = describeStep(step, vars: vars)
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

        var vars = await resolveTemplateVariables(for: recipe, context: context, queryArgument: queryArgument)
        var inverseOps: [RecipeUndoJournal.InverseOp] = []
        var lastOutput = ""

        for step in recipe.steps {
            switch step {
            case let .transformText(mode, input):
                let resolved = expand(input, vars: vars, lastOutput: lastOutput)
                lastOutput = Self.applyTransform(mode: mode, text: resolved)
                vars["last"] = lastOutput

            case let .pasteText(template, autoPaste):
                let resolved = expand(template, vars: vars, lastOutput: lastOutput)
                let previousClip = try await host.pasteText(resolved, autoPaste: autoPaste)
                if let previousClip, !context.clipboardConcealed {
                    inverseOps.append(.restoreClipboardText(previousClip))
                }
                lastOutput = resolved

            case let .openPathOrApp(path, reveal):
                let resolved = (expand(path, vars: vars, lastOutput: lastOutput) as NSString).expandingTildeInPath
                try await host.openPathOrApp(resolved, revealInFinder: reveal)

            case let .openURL(template):
                let resolved = expand(template, vars: vars, lastOutput: lastOutput)
                guard let url = URL(string: resolved),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    throw RecipeExecutionError.stepFailed("Invalid URL: \(resolved)")
                }
                try await host.openURL(url)

            case let .moveOrRenameFile(source, destination, createParents):
                let src = (expand(source, vars: vars, lastOutput: lastOutput) as NSString).expandingTildeInPath
                let dst = (expand(destination, vars: vars, lastOutput: lastOutput) as NSString).expandingTildeInPath
                let fm = FileManager.default
                guard fm.fileExists(atPath: src) else {
                    throw RecipeExecutionError.stepFailed("Source path not found: \(src)")
                }
                let srcURL = URL(fileURLWithPath: src)
                var dstURL = URL(fileURLWithPath: dst)
                var isDir: ObjCBool = false
                let dstExists = fm.fileExists(atPath: dst, isDirectory: &isDir)
                let treatAsDirectory = (dstExists && isDir.boolValue)
                    || dst.hasSuffix("/")
                    || (!dstExists && dstURL.pathExtension.isEmpty && !srcURL.pathExtension.isEmpty)
                if treatAsDirectory {
                    if createParents && !dstExists {
                        try fm.createDirectory(at: dstURL, withIntermediateDirectories: true)
                    }
                    dstURL = dstURL.appendingPathComponent(srcURL.lastPathComponent)
                } else if createParents {
                    try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                try fm.moveItem(at: srcURL, to: dstURL)
                let attrs = try? fm.attributesOfItem(atPath: dstURL.path)
                let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                inverseOps.append(.moveFileBack(currentPath: dstURL.path, originalPath: srcURL.path, expectedMtime: mtime))
                lastOutput = dstURL.path
                vars["last"] = lastOutput

            case let .windowAction(action):
                lastOutput = try await host.performWindowAction(action)
                inverseOps.append(.undoWindowLayout)

            case let .dictionaryLookup(query):
                let resolved = expand(query, vars: vars, lastOutput: lastOutput)
                lastOutput = await host.lookupDictionary(resolved) ?? "No definition found for '\(resolved)'"
                vars["last"] = lastOutput

            case let .searchIndex(query, kind):
                let resolved = expand(query, vars: vars, lastOutput: lastOutput)
                lastOutput = await host.searchIndex(resolved, kind: kind)
                vars["last"] = lastOutput

            case let .notify(title, body):
                let t = expand(title, vars: vars, lastOutput: lastOutput)
                let b = expand(body, vars: vars, lastOutput: lastOutput)
                await host.notify(title: t, body: b)

            case let .aiVerb(instruction, inputTemplate, outputTarget):
                let resolvedInput = expand(inputTemplate, vars: vars, lastOutput: lastOutput)
                let output = try await host.runAIVerb(instruction: instruction, input: resolvedInput)
                lastOutput = output
                vars["last"] = output
                if outputTarget == "paste" || outputTarget == "clipboard" {
                    let prev = try await host.pasteText(output, autoPaste: outputTarget == "paste")
                    if let prev, !context.clipboardConcealed {
                        inverseOps.append(.restoreClipboardText(prev))
                    }
                }

            case let .runSignedScript(executablePath, argv, timeoutMs):
                let expandedArgv = argv.map { expand($0, vars: vars, lastOutput: lastOutput) }
                lastOutput = try await host.runSignedScript(
                    executablePath: executablePath,
                    argv: expandedArgv,
                    timeoutMs: timeoutMs
                )
                vars["last"] = lastOutput
            }
        }

        if !inverseOps.isEmpty {
            undoJournal.push(RecipeUndoJournal.Record(
                id: UUID(),
                recipeID: recipe.id,
                recipeName: recipe.name,
                recordedAt: now,
                ops: inverseOps
            ))
        }

        return RecipeExecutionReport(
            recipeID: recipe.id,
            recipeName: recipe.name,
            stepsExecuted: recipe.steps.count,
            summary: lastOutput.isEmpty ? "Ran \(recipe.name)" : String(lastOutput.prefix(160)),
            canUndo: !inverseOps.isEmpty
        )
    }

    // MARK: - T1 Undo Journal

    public func undoLastRecipe(token: HumanGestureToken?, now: Date = Date()) async throws -> UndoReport {
        try verifyAndConsume(token: token, expectedRecipeID: "undo.last", now: now)
        guard let record = undoJournal.popLatest() else {
            throw RecipeExecutionError.nothingToUndo
        }
        var undone = 0
        for op in record.ops.reversed() {
            switch op {
            case let .moveFileBack(currentPath, originalPath, expectedMtime):
                let fm = FileManager.default
                guard fm.fileExists(atPath: currentPath) else {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("Moved file no longer exists at \(currentPath)")
                }
                if fm.fileExists(atPath: originalPath) {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("A new file already exists at \(originalPath)")
                }
                if expectedMtime > 0,
                   let attrs = try? fm.attributesOfItem(atPath: currentPath),
                   let currentMtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970,
                   abs(currentMtime - expectedMtime) > 1.0 {
                    throw RecipeExecutionError.undoAbortedInterveningEdit("File was modified after move: \(currentPath)")
                }
                try fm.moveItem(atPath: currentPath, toPath: originalPath)
                undone += 1
            case .undoWindowLayout:
                try await host.undoLastWindowLayout()
                undone += 1
            case let .restoreClipboardText(prev):
                _ = try await host.pasteText(prev, autoPaste: false)
                undone += 1
            }
        }
        return UndoReport(
            recipeName: record.recipeName,
            undoneCount: undone,
            summary: "Undid \(record.recipeName) (\(undone) step\(undone == 1 ? "" : "s"))"
        )
    }

    // MARK: - Internal Helpers

    private func verifyAndConsume(token: HumanGestureToken?, expectedRecipeID: String, now: Date) throws {
        guard let token else { throw RecipeExecutionError.missingOrForgedGestureToken }
        guard token.secretNonce == issuer.secretNonce else { throw RecipeExecutionError.missingOrForgedGestureToken }
        guard token.recipeID == expectedRecipeID else { throw RecipeExecutionError.tokenRecipeMismatch }
        guard now <= token.expiresAt else { throw RecipeExecutionError.expiredGestureToken }
        let inserted = lock.withLock { consumedTokens.insert(token.id).inserted }
        guard inserted else { throw RecipeExecutionError.replayedGestureToken }
    }

    private func resolveTemplateVariables(
        for recipe: RecipeIR,
        context: ContextPacket,
        queryArgument: String
    ) async -> [String: String] {
        var vars: [String: String] = [
            "query": queryArgument,
            "frontmost.app": context.frontmostAppName ?? "",
            "frontmost.bundle": context.frontmostBundleID ?? "",
            "date": Self.isoDateString(),
        ]
        guard let resolver = contextResolver else { return vars }
        let reqs = Set(recipe.requiredContext)
        if reqs.contains(.readSelection), let h = context.selectionHandle {
            if let text = try? await resolver.resolveSelection(h) {
                vars["selection"] = text
            }
        }
        if reqs.contains(.readFinderSelection), let h = context.finderHandles {
            if let paths = try? await resolver.resolveFinderPaths(h) {
                vars["finder.first"] = paths.first ?? ""
                vars["finder.all"] = paths.joined(separator: "\n")
            }
        }
        if reqs.contains(.readClipboard), !context.clipboardConcealed, let h = context.clipboardHandle {
            if let text = try? await resolver.resolveClipboardText(h) {
                vars["clipboard"] = text
            }
        }
        return vars
    }

    private func expand(_ template: String, vars: [String: String], lastOutput: String) -> String {
        var out = template.replacingOccurrences(of: "{{last}}", with: lastOutput)
        for (k, v) in vars {
            out = out.replacingOccurrences(of: "{{\(k)}}", with: v)
        }
        return out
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
            return ("Open URL", expand(template, vars: vars, lastOutput: ""))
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
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }
}
