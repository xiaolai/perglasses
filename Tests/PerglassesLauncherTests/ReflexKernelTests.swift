import Foundation
import Testing
@testable import PerglassesLauncher

private final class MockHostDelegate: RecipeHostDelegate, @unchecked Sendable {
    var pasted: [String] = []
    var openedPaths: [String] = []
    var openedURLs: [URL] = []
    var windowActions: [WindowAction] = []
    var undoWindowCount = 0

    func pasteText(_ text: String, autoPaste: Bool) async throws -> String? {
        pasted.append(text)
        return "previous-clipboard"
    }

    func openPathOrApp(_ path: String, revealInFinder: Bool) async throws {
        openedPaths.append(path)
    }

    func openURL(_ url: URL) async throws {
        openedURLs.append(url)
    }

    func performWindowAction(_ action: WindowAction) async throws -> String {
        windowActions.append(action)
        return action.title
    }

    func undoLastWindowLayout() async throws {
        undoWindowCount += 1
    }

    func lookupDictionary(_ query: String) async -> String? {
        "Definition of \(query)"
    }

    func searchIndex(_ query: String, kind: String?) async -> String {
        "Searched \(query)"
    }

    func notify(title: String, body: String) async {}

    func runAIVerb(instruction: String, input: String) async throws -> String {
        "AI(\(instruction)): \(input)"
    }

    func runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) async throws -> String {
        "CLI \(executablePath) \(argv.joined(separator: " "))"
    }
}

private struct MockContextResolver: ContextResolver {
    var selection: String?
    var finderPaths: [String] = []
    var clipboard: String?
    var currentChangeCount: Int
    var concealed: Bool = false

    func resolveSelection(_ handle: ContextPacket.SelectionHandle) async throws -> String? {
        selection
    }

    func resolveFinderPaths(_ handle: ContextPacket.FinderSelectionHandle) async throws -> [String] {
        finderPaths
    }

    func resolveClipboardText(_ handle: ContextPacket.ClipboardHandle) async throws -> String? {
        if concealed { throw ContextError.concealedContent }
        guard handle.changeCount == currentChangeCount else {
            throw ContextError.staleHandle("changeCount mismatch")
        }
        return clipboard
    }
}

@Suite struct ReflexKernelTests {
    // 1. Context Conceal-Safety & Stale Handle Guard
    @Test func contextConcealSafetyAndStaleHandleGuard() async throws {
        let concealedPacket = ContextPacket.capture(
            frontmostBundleID: "com.agilebits.onepassword7",
            frontmostAppName: "1Password",
            frontmostPID: 42,
            pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            pasteboardChangeCount: 10,
            pasteboardKind: "text",
            pasteboardPreviewByteCount: 24
        )
        #expect(concealedPacket.clipboardHandle == nil)
        #expect(concealedPacket.clipboardConcealed == true)
        #expect(concealedPacket.selectionHandle == nil)
        #expect(concealedPacket.pillSummaries.contains { $0.contains("Concealed") })

        let normalPacket = ContextPacket.capture(
            frontmostBundleID: "com.apple.Notes",
            frontmostAppName: "Notes",
            frontmostPID: 99,
            pasteboardTypes: ["public.utf8-plain-text"],
            pasteboardChangeCount: 11,
            pasteboardKind: "text",
            pasteboardPreviewByteCount: 15
        )
        #expect(normalPacket.clipboardHandle?.changeCount == 11)
        #expect(normalPacket.clipboardConcealed == false)

        // Stale changeCount rejects lazy resolution
        let staleResolver = MockContextResolver(clipboard: "hello", currentChangeCount: 12)
        await #expect(throws: ContextError.staleHandle("changeCount mismatch")) {
            _ = try await staleResolver.resolveClipboardText(normalPacket.clipboardHandle!)
        }
    }

    // 2. SHA-256 Digest Pinning & Tamper Rejection
    @Test func sha256DigestPinningAndTamperRejection() async throws {
        let base = RecipeIR(
            id: "r-tamper",
            name: "Uppercase Paste",
            requiredContext: [.readClipboard],
            steps: [
                .transformText(mode: "uppercase", input: "{{clipboard}}"),
                .pasteText(template: "{{last}}", autoPaste: true),
            ]
        )
        #expect(base.isApproved == false)
        let pinned = base.pinningApproval()
        #expect(pinned.isApproved == true)
        #expect(pinned.canonicalDigest() == base.canonicalDigest())

        // Mutating any step invalidates isApproved immediately and blocks execution
        var tampered = pinned
        tampered.steps = [.pasteText(template: "tampered payload", autoPaste: true)]
        #expect(tampered.isApproved == false)

        let issuer = HumanGestureIssuer()
        let host = MockHostDelegate()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: host)
        let token = issuer.issue(forRecipeID: tampered.id)

        await #expect(throws: RecipeExecutionError.unapprovedRecipe("Uppercase Paste")) {
            _ = try await exec.execute(recipe: tampered, context: ContextPacket(), token: token)
        }
    }

    // 3. Hard Shell-Injection Ban on runSignedScript
    @Test func shellInjectionBanValidator() throws {
        for banned in ["/bin/sh", "/bin/zsh", "/bin/bash", "/usr/bin/osascript", "/usr/bin/python3", "/usr/bin/env"] {
            let bad = RecipeIR(
                id: "bad-\(banned)",
                name: "Bad Shell",
                steps: [.runSignedScript(executablePath: banned, argv: ["-c", "echo hi"], timeoutMs: 2000)]
            )
            #expect(throws: RecipeValidationError.self) {
                try RecipeValidator.validate(bad)
            }
        }

        let relative = RecipeIR(
            id: "bad-rel",
            name: "Relative Tool",
            steps: [.runSignedScript(executablePath: "jq", argv: ["."], timeoutMs: 2000)]
        )
        #expect(throws: RecipeValidationError.nonAbsoluteExecutablePath("jq")) {
            try RecipeValidator.validate(relative)
        }

        let allowed = RecipeIR(
            id: "ok-jq",
            name: "Format with jq",
            steps: [.runSignedScript(executablePath: "/opt/homebrew/bin/jq", argv: ["."], timeoutMs: 2000)]
        )
        try RecipeValidator.validate(allowed)
        #expect(allowed.computedTier() == .t2DestructiveOrExternal)
    }

    // 4. T1 Inverse-Op Undo Journal + Intervening Edit Protection
    @Test func t1UndoJournalRestoresMovedFileAndProtectsInterveningEdits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReflexUndo-\(UUID().uuidString)")
        let dstDir = dir.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("notes.txt")
        try Data("hello reflex".utf8).write(to: srcFile)

        let recipe = RecipeIR(
            id: "r-move",
            name: "Move Notes",
            steps: [.moveOrRenameFile(source: srcFile.path, destination: dstDir.path, createParents: true)]
        ).pinningApproval()

        let issuer = HumanGestureIssuer()
        let host = MockHostDelegate()
        let journal = RecipeUndoJournal(fileURL: dir.appendingPathComponent("recipe-undo.json"))
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: host, undoJournal: journal)

        let runToken = issuer.issue(forRecipeID: recipe.id)
        let report = try await exec.execute(recipe: recipe, context: ContextPacket(), token: runToken)
        #expect(report.canUndo == true)
        #expect(FileManager.default.fileExists(atPath: srcFile.path) == false)
        let movedPath = dstDir.appendingPathComponent("notes.txt").path
        #expect(FileManager.default.fileExists(atPath: movedPath) == true)

        // Undo restores original file
        let undoToken = issuer.issue(forRecipeID: "undo.last")
        let undoReport = try await exec.undoLastRecipe(token: undoToken)
        #expect(undoReport.undoneCount == 1)
        #expect(FileManager.default.fileExists(atPath: srcFile.path) == true)

        // Move again, then simulate intervening edit (modify mtime +20s) -> undo MUST abort safely
        let runToken2 = issuer.issue(forRecipeID: recipe.id)
        _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: runToken2)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(20)],
            ofItemAtPath: movedPath
        )
        let undoToken2 = issuer.issue(forRecipeID: "undo.last")
        await #expect(throws: RecipeExecutionError.self) {
            _ = try await exec.undoLastRecipe(token: undoToken2)
        }
    }

    // 5. MCP Isolation Proof (Compile-Time Package.swift Wall + Runtime HumanGestureToken Wall)
    @Test func mcpIsolationCompileTimeAndRuntimeWall() async throws {
        // Compile-time wall: PerglassesCLI in Package.swift MUST NOT depend on PerglassesLauncher
        let pkgURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Package.swift")
        let pkgSource = try String(contentsOf: pkgURL, encoding: .utf8)
        if let cliRange = pkgSource.range(of: "name: \"PerglassesCLI\""),
           let nextTarget = pkgSource.range(of: ".executableTarget(", range: cliRange.upperBound..<pkgSource.endIndex) {
            let cliBlock = String(pkgSource[cliRange.lowerBound..<nextTarget.lowerBound])
            #expect(!cliBlock.contains("PerglassesLauncher"))
        }

        // Runtime wall: missing, forged, expired, and replayed tokens MUST fail
        let issuer = HumanGestureIssuer()
        let forgedIssuer = HumanGestureIssuer()
        let host = MockHostDelegate()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: host)
        let recipe = RecipeIR(id: "r-win", name: "Left Half", steps: [.windowAction(action: .leftHalf)]).pinningApproval()

        // Missing token
        await #expect(throws: RecipeExecutionError.missingOrForgedGestureToken) {
            _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: nil)
        }
        // Forged issuer token
        let forged = forgedIssuer.issue(forRecipeID: recipe.id)
        await #expect(throws: RecipeExecutionError.missingOrForgedGestureToken) {
            _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: forged)
        }
        // Expired token
        let past = Date().addingTimeInterval(-10)
        let expired = issuer.issue(forRecipeID: recipe.id, now: past, ttlSeconds: 5)
        await #expect(throws: RecipeExecutionError.expiredGestureToken) {
            _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: expired)
        }
        // Valid token succeeds once, replay fails
        let valid = issuer.issue(forRecipeID: recipe.id)
        _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: valid)
        await #expect(throws: RecipeExecutionError.replayedGestureToken) {
            _ = try await exec.execute(recipe: recipe, context: ContextPacket(), token: valid)
        }
    }

    // 6. Offline Deterministic Synthesis Compiler
    @Test func offlineSynthesisCompilerHandlesCoreIntents() async {
        let ctx = ContextPacket.capture(
            frontmostBundleID: "com.apple.Notes",
            frontmostAppName: "Notes",
            frontmostPID: 10,
            pasteboardTypes: ["public.utf8-plain-text"],
            pasteboardChangeCount: 1,
            pasteboardKind: "text",
            pasteboardPreviewByteCount: 20
        )
        let issuer = HumanGestureIssuer()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: MockHostDelegate())
        let engine = SynthesisEngine()
        let offline = SynthesisConfig(provider: .offline)

        let snap = await engine.synthesize(intent: "snap left half", context: ctx, config: offline, executor: exec)
        #expect(snap.source == .offlineCompiler)
        #expect(snap.recipe.steps == [.windowAction(action: .leftHalf)])
        #expect(snap.recipe.isApproved == false)

        let upper = await engine.synthesize(intent: "uppercase clipboard", context: ctx, config: offline, executor: exec)
        #expect(upper.recipe.steps.count == 2)
        #expect(upper.recipe.requiredContext.contains(.readClipboard))

        let move = await engine.synthesize(intent: "move selection to ~/Desktop", context: ctx, config: offline, executor: exec)
        #expect(move.recipe.steps.first == .moveOrRenameFile(source: "{{finder.first}}", destination: "~/Desktop", createParents: true))

        let openURL = await engine.synthesize(intent: "open https://example.com", context: ctx, config: offline, executor: exec)
        #expect(openURL.recipe.steps == [.openURL(template: "https://example.com")])

        let ai = await engine.synthesize(intent: "summarize selection", context: ctx, config: offline, executor: exec)
        #expect(ai.recipe.usesAI == true)
        #expect(ai.recipe.computedTier() == .t2DestructiveOrExternal)
    }

    // 7. Adaptive Portability & 3-Second Local Rebinding
    @Test func adaptivePortabilityRebindsPathsAppsHotkeysAndStripsApproval() throws {
        let foreign = RecipeIR(
            id: "foreign-1",
            name: "Archive & Open Browser",
            keyword: "arch",
            hotkey: "opt+cmd+r",
            requiredContext: [.readFinderSelection],
            steps: [
                .moveOrRenameFile(source: "{{finder.first}}", destination: "/Users/alice/Downloads/Archive", createParents: true),
                .openPathOrApp(path: "/Applications/Google Chrome.app", revealInFinder: false),
                .runSignedScript(executablePath: "/opt/homebrew/bin/jq", argv: [".", "/Users/alice/config.json"], timeoutMs: 2000),
            ],
            approvedDigest: "foreign-digest-must-be-stripped"
        )
        let md = RecipePortability.exportMarkdown(foreign)
        let safariApp = AppItem(
            id: "/System/Applications/Safari.app",
            name: "Safari",
            bundleID: "com.apple.Safari",
            url: URL(fileURLWithPath: "/System/Applications/Safari.app"),
            acronyms: "s"
        )

        let diff = try RecipePortability.adaptForThisMac(
            md,
            existingHotkeys: ["opt+cmd+r"],
            installedApps: [safariApp],
            homeDirectory: "/Users/bob"
        )

        #expect(diff.adaptedRecipe.approvedDigest == nil)
        #expect(diff.adaptedRecipe.isApproved == false)
        #expect(diff.capabilityTier == .t2DestructiveOrExternal)
        #expect(diff.warnings.isEmpty == false)
        #expect(diff.adaptedRecipe.hotkey != "opt+cmd+r")
        #expect(diff.changes.contains { $0.kind == .homePathRebound && $0.adaptedValue == "/Users/bob/Downloads/Archive" })
        #expect(diff.changes.contains { $0.kind == .hotkeyRebound })
    }
}
