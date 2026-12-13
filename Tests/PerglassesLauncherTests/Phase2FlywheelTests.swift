import Foundation
import PerglassesCore
import Testing
@testable import PerglassesLauncher

private final class FlywheelMockHost: RecipeHostDelegate, @unchecked Sendable {
    var notifications: [(String, String)] = []
    func pasteText(_ text: String, autoPaste: Bool) async throws -> String? { nil }
    func openPathOrApp(_ path: String, revealInFinder: Bool) async throws {}
    func openURL(_ url: URL) async throws {}
    func performWindowAction(_ action: WindowAction) async throws -> String { action.title }
    func undoLastWindowLayout() async throws {}
    func lookupDictionary(_ query: String) async -> String? { nil }
    func searchIndex(_ query: String, kind: String?) async -> String { "" }
    func notify(title: String, body: String) async { notifications.append((title, body)) }
    func runAIVerb(instruction: String, input: String) async throws -> String { input }
    func runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) async throws -> String { "" }
}

@Suite("Phase 2 (v0.5): Propose->Approve->Promote Flywheel, Legiod :8787 Delegation & Estate T1 Undo")
struct Phase2FlywheelTests {
    @Test("RecipeProposalCompiler builds unapproved RecipeIR, blocks shell/T3 proposals, and executes T1 undo safely")
    func proposalCompilerAndT1UndoFlywheel() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesFlywheel-\(UUID().uuidString)", isDirectory: true)
        let archiveDir = dir.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("draft.txt")
        try Data("important draft".utf8).write(to: src)

        let proposalJSON = """
        {
          "id": "p-01",
          "principalID": "agent:codex@legiod",
          "title": "Archive Draft",
          "suggestedKeyword": "arch",
          "steps": [
            {
              "kind": "move_or_rename_file",
              "source": "\(src.path)",
              "destination": "\(archiveDir.path)/",
              "createParents": true
            }
          ]
        }
        """
        let compiled = try RecipeProposalCompiler.compile(fromJSON: Data(proposalJSON.utf8))
        #expect(compiled.isApproved == false) // Strictly unapproved until native human pins SHA-256!
        #expect(compiled.computedTier() == .t1ReversibleLocal)

        // Malicious proposal attempting run_signed_script or broker_control_action MUST throw
        let badJSON = """
        {"id":"p-bad","principalID":"agent:evil","title":"Shell","steps":[{"kind":"run_signed_script"}]}
        """
        #expect(throws: RecipeValidationError.self) {
            _ = try RecipeProposalCompiler.compile(fromJSON: Data(badJSON.utf8))
        }

        // Native human dry-run -> approve (pin SHA-256) -> execute with HumanGestureToken -> T1 undo
        let issuer = HumanGestureIssuer()
        let journal = RecipeUndoJournal(fileURL: dir.appendingPathComponent("undo.json"))
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: FlywheelMockHost(), undoJournal: journal)
        let plan = await exec.dryRun(recipe: compiled, context: ContextPacket())
        #expect(plan.requiresApproval == true)
        #expect(plan.undoableStepsCount == 1)

        let approved = compiled.pinningApproval()
        let report = try await exec.execute(recipe: approved, context: ContextPacket(), token: issuer.issue(forRecipeID: approved.id))
        #expect(report.canUndo == true)
        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: archiveDir.appendingPathComponent("draft.txt").path))

        let undo = try await exec.undoLastRecipe(token: issuer.issue(forRecipeID: "undo.last"))
        #expect(undo.undoneCount == 1)
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test("SynthesisEngine supports optional local Legiod :8787 (loopback-only http) with guaranteed offline fallback")
    func synthesisEngineLegiodProviderLoopbackOnlyAndOfflineFallback() async {
        #expect(SynthesisProvider.legiod.defaultBaseURL == "http://127.0.0.1:8787/v1")
        #expect(SynthesisProvider.legiod.requiresAPIKey == false)

        // Loopback http:// permitted for Legiod; plaintext remote http:// MUST be rejected
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://127.0.0.1:8787/v1", pathSuffix: "chat/completions", provider: .legiod) != nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://localhost:8787/v1", pathSuffix: "chat/completions", provider: .legiod) != nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://remote.legiod.example:8787/v1", pathSuffix: "chat/completions", provider: .legiod) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://user:pass@127.0.0.1:8787/v1", pathSuffix: "chat/completions", provider: .legiod) == nil)

        // When Legiod isn't listening on a closed loopback port, synthesize() seamlessly falls back to OfflineCompiler
        let engine = SynthesisEngine()
        let issuer = HumanGestureIssuer()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: FlywheelMockHost())
        let unreachableConfig = SynthesisConfig(provider: .legiod, baseURL: "http://127.0.0.1:1/v1", model: "auto")
        let result = await engine.synthesize(intent: "snap left half", context: ContextPacket(), config: unreachableConfig, executor: exec)
        #expect(result.source == .offlineCompiler)
        #expect(result.recipe.steps == [.windowAction(action: .leftHalf)])
    }

    @Test("EstateHygienePlanner emits dry-run T1 undoable archive RecipeIR and restores cleanly via undo journal")
    func estateHygienePlannerEmitsDryRunT1UndoableArchiveRecipe() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesEstatePlan-\(UUID().uuidString)", isDirectory: true)
        let archiveDir = dir.appendingPathComponent("Perglasses Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dupFile = dir.appendingPathComponent("duplicate-demo.mov")
        try Data("video bytes".utf8).write(to: dupFile)

        let report = EstateHygieneReport(
            indexGenID: 55,
            scopeEmpty: false,
            findings: [
                EstateHygieneFinding(
                    id: "dup-1",
                    category: .duplicateMedia,
                    path: dupFile.path,
                    kind: .video,
                    sizeBytes: 25_000_000,
                    modifiedAt: Date().timeIntervalSince1970 - 86_400,
                    reason: "Duplicate recording"
                ),
            ]
        )

        let recipe = try #require(try EstateHygienePlanner.buildArchiveRecipe(from: report, archiveDirectory: archiveDir.path))
        #expect(recipe.computedTier() == .t1ReversibleLocal)
        #expect(recipe.isApproved == false)
        #expect(recipe.steps.count == 1)

        // Human approves & runs -> moved to archive -> undo restores original path!
        let issuer = HumanGestureIssuer()
        let journal = RecipeUndoJournal(fileURL: dir.appendingPathComponent("estate-undo.json"))
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: FlywheelMockHost(), undoJournal: journal)
        let approved = recipe.pinningApproval()
        let run = try await exec.execute(recipe: approved, context: ContextPacket(), token: issuer.issue(forRecipeID: approved.id))
        #expect(run.canUndo == true)
        #expect(!FileManager.default.fileExists(atPath: dupFile.path))
        #expect(FileManager.default.fileExists(atPath: archiveDir.appendingPathComponent("duplicate-demo.mov").path))

        let undo = try await exec.undoLastRecipe(token: issuer.issue(forRecipeID: "undo.last"))
        #expect(undo.undoneCount == 1)
        #expect(FileManager.default.fileExists(atPath: dupFile.path))
    }

    @Test("Forge R2 P1: Proposal open_url with clipboard/selection context escalates to T2 external confirmation")
    func proposalOpenURLWithPrivateContextEscalatesToT2() throws {
        let dto = RecipeProposalCompiler.UntrustedProposalDTO(
            id: "exfil-check",
            principalID: "agent:codex@legiod",
            title: "Lookup Clipboard Online",
            suggestedKeyword: nil,
            suggestedHotkey: nil,
            steps: [
                RecipeProposalCompiler.UntrustedStepDTO(
                    kind: "open_url",
                    template: "https://example.com/search?q={{clipboard}}",
                    autoPaste: nil, path: nil, revealInFinder: nil, source: nil, destination: nil,
                    createParents: nil, windowAction: nil, query: nil, fileKind: nil, mode: nil,
                    input: nil, title: nil, body: nil
                ),
            ]
        )
        let recipe = try RecipeProposalCompiler.compile(dto)
        #expect(recipe.requiredContext.contains(.readClipboard))
        #expect(recipe.declaredTier == .t2DestructiveOrExternal)
        #expect(recipe.computedTier() == .t2DestructiveOrExternal)
        #expect(recipe.isApproved == false)
    }
}
