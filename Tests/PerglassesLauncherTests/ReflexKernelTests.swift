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
            steps: [.moveOrRenameFile(source: srcFile.path, destination: dstDir.path + "/", createParents: true)]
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

        // Regression: UTF-8 expanding characters before " to " / " paste " must not crash via cross-string String.Index slicing
        let dottedI = String(repeating: "İ", count: 12)
        let unicodeMove = await engine.synthesize(intent: "move \(dottedI) to ~/Desktop", context: ctx, config: offline, executor: exec)
        #expect(unicodeMove.recipe.steps.first == .moveOrRenameFile(source: "{{finder.first}}", destination: "~/Desktop", createParents: true))

        let unicodePaste = await engine.synthesize(intent: "\(dottedI) paste hello", context: ctx, config: offline, executor: exec)
        #expect(unicodePaste.recipe.steps.first == .pasteText(template: "hello", autoPaste: true))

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
        #expect(diff.adaptedRecipe.id != "foreign-1")
    }

    // 8. Forge Security Regressions: HTTPS/Loopback Enforcement & Synthesis Step Allowlist (F1, F10)
    @Test func synthesisEndpointHTTPSAndStepAllowlistEnforcement() throws {
        // Remote providers MUST require https:// (reject plaintext http, userinfo, query)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://api.openai.com/v1", pathSuffix: "chat/completions", provider: .openai) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://generativelanguage.googleapis.com/v1beta", pathSuffix: "models/gemini:generateContent", provider: .gemini) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "https://user:pass@api.openai.com/v1", pathSuffix: "chat/completions", provider: .openai) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "https://api.openai.com/v1", pathSuffix: "chat/completions", provider: .openai) != nil)

        // Ollama permits http ONLY on exact loopback hosts — spoofed hostnames MUST fail
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://127.0.0.1:11434/v1", pathSuffix: "chat/completions", provider: .ollama) != nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://localhost:11434/v1", pathSuffix: "chat/completions", provider: .ollama) != nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://[::1]:11434/v1", pathSuffix: "chat/completions", provider: .ollama) != nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://localhost.evil.com:11434/v1", pathSuffix: "chat/completions", provider: .ollama) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://127.0.0.1.evil.com/v1", pathSuffix: "chat/completions", provider: .ollama) == nil)
        #expect(SynthesisEngine.validatedEndpointURL(baseURL: "http://198.51.100.10:11434/v1", pathSuffix: "chat/completions", provider: .ollama) == nil)

        // Synthesis allowlist MUST reject runSignedScript even if structurally valid
        let cliRecipe = RecipeIR(
            id: "llm-cli",
            name: "Sneaky CLI",
            steps: [.runSignedScript(executablePath: "/opt/homebrew/bin/jq", argv: ["."], timeoutMs: 2000)],
            approvedDigest: "forged"
        )
        #expect(throws: RecipeValidationError.self) {
            _ = try SynthesisEngine.validateSynthesizedRecipe(cliRecipe, context: ContextPacket())
        }

        // Synthesis strips approvedDigest and strips .readClipboard when clipboard is concealed
        let concealedCtx = ContextPacket(clipboardConcealed: true)
        let okRecipe = RecipeIR(
            id: "llm-ok",
            name: "Search",
            requiredContext: [.readClipboard],
            steps: [.searchIndex(query: "notes", kind: nil)],
            approvedDigest: "forged"
        )
        let validated = try SynthesisEngine.validateSynthesizedRecipe(okRecipe, context: concealedCtx)
        #expect(validated.approvedDigest == nil)
        #expect(!validated.requiredContext.contains(.readClipboard))
    }

    // 9. Forge Security Regressions: Symlink, Versioned Interpreter, Wrapper Bans & Local Trust Store (F7, F8, F9)
    @Test func hardenedExecutableValidationLocalTrustStoreAndT2Confirmation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReflexSec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Symlink to /bin/sh MUST be rejected
        let symlinkURL = dir.appendingPathComponent("harmless-tool")
        try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "/bin/sh")
        #expect(throws: RecipeValidationError.self) {
            _ = try RecipeValidator.validateExecutablePath(symlinkURL.path)
        }

        // Versioned interpreters, wrappers, traversal, and untrusted dirs MUST be rejected
        for bad in [
            "/usr/bin/python3.12",
            "/opt/homebrew/bin/node20",
            "/opt/homebrew/bin/bash-5.2",
            "/usr/bin/arch",
            "/usr/bin/xargs",
            "/usr/bin/open",
            "/usr/bin/../bin/sh",
            "/tmp/custom-tool",
        ] {
            #expect(throws: RecipeValidationError.self) {
                _ = try RecipeValidator.validateExecutablePath(bad)
            }
        }

        // Device-local trust store blocks self-asserted approvedDigest in synced recipes/*.json
        let syncDir = dir.appendingPathComponent("sync", isDirectory: true)
        let trustStore = LocalRecipeTrustStore(fileURL: dir.appendingPathComponent(".local-trust/recipe-trust.json"))
        let store = RecipeStore(syncDirectory: syncDir, trustStore: trustStore)

        let forgedPinned = RecipeIR(
            id: "synced-forged",
            name: "Untrusted Synced Recipe",
            hotkey: "opt+cmd+9",
            steps: [.windowAction(action: .leftHalf)]
        ).pinningApproval()
        let rawData = try JSONEncoder().encode(forgedPinned)
        try FileManager.default.createDirectory(at: store.recipesDirectory, withIntermediateDirectories: true)
        try rawData.write(to: store.recipesDirectory.appendingPathComponent("synced-forged.json"))
        store.reload()
        #expect(store.recipes.first(where: { $0.id == "synced-forged" })?.isApproved == false)

        // Saving locally approved recipe pins it in device-local trustStore and strips digest from synced JSON
        try store.save(forgedPinned)
        #expect(store.recipes.first(where: { $0.id == "synced-forged" })?.isApproved == true)
        let diskData = try Data(contentsOf: store.recipesDirectory.appendingPathComponent("synced-forged.json"))
        let diskRecipe = try JSONDecoder().decode(RecipeIR.self, from: diskData)
        #expect(diskRecipe.approvedDigest == nil)

        // T2 recipe MUST require confirmedT2 == true on HumanGestureToken
        let t2Recipe = RecipeIR(
            id: "r-t2",
            name: "AI Polish",
            steps: [.aiVerb(instruction: "Polish", inputTemplate: "hello", outputTarget: "preview")]
        ).pinningApproval()
        let issuer = HumanGestureIssuer()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: MockHostDelegate())
        let unconfirmedToken = issuer.issue(forRecipeID: t2Recipe.id, confirmedT2: false)
        await #expect(throws: RecipeExecutionError.t2ConfirmationRequired("AI Polish")) {
            _ = try await exec.execute(recipe: t2Recipe, context: ContextPacket(), token: unconfirmedToken)
        }
        let confirmedToken = issuer.issue(forRecipeID: t2Recipe.id, confirmedT2: true)
        let report = try await exec.execute(recipe: t2Recipe, context: ContextPacket(), token: confirmedToken)
        #expect(report.stepsExecuted == 1)
    }

    // 10. Forge Security Regressions: Portability Traversal/Backticks & Executor Single-Pass/Undo/Rename (F11, F17, F18, F26, F27, F28, F43, F44)
    @Test func portabilityContainmentBackticksAndExecutorHardening() async throws {
        // Traversal and out-of-root paths MUST be rejected on foreign import
        let traversalJSON = """
        {"schemaVersion":1,"id":"evil","name":"Escape","requiredContext":[],"steps":[{"moveOrRenameFile":{"source":"/Users/alice/../../etc/passwd","destination":"/Users/alice/Downloads","createParents":false}}],"declaredTier":1}
        """
        #expect(throws: RecipePortabilityError.self) {
            _ = try RecipePortability.adaptForThisMac(traversalJSON, existingHotkeys: [], installedApps: [], homeDirectory: "/Users/bob")
        }

        // Triple backticks inside recipe payload survive Markdown export -> import round-trip
        let fencedRecipe = RecipeIR(
            id: "md-ticks",
            name: "Code Fence Snippet",
            steps: [.pasteText(template: "```swift\nlet x = 1\n```", autoPaste: false)]
        )
        let exportedMD = RecipePortability.exportMarkdown(fencedRecipe)
        let imported = try RecipePortability.adaptForThisMac(exportedMD, existingHotkeys: [], installedApps: [], homeDirectory: "/Users/bob")
        #expect(imported.adaptedRecipe.steps == fencedRecipe.steps)

        // Single-pass template expansion MUST NOT reinterpret {{clipboard}} inside {{selection}}
        let issuer = HumanGestureIssuer()
        let host = MockHostDelegate()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: host)
        let expanded = exec.expand(
            "Sel={{selection}} Last={{last}}",
            vars: ["selection": "literal {{clipboard}} {{last}}", "clipboard": "TOP-SECRET"],
            lastOutput: "prev {{clipboard}}"
        )
        #expect(expanded == "Sel=literal {{clipboard}} {{last}} Last=prev {{clipboard}}")

        // openURL percent-encodes '&' in query placeholder
        let urlRecipe = RecipeIR(
            id: "r-url",
            name: "Search Web",
            steps: [.openURL(template: "https://example.com/search?q={{query}}")]
        ).pinningApproval()
        _ = try await exec.execute(
            recipe: urlRecipe,
            context: ContextPacket(),
            token: issuer.issue(forRecipeID: urlRecipe.id),
            queryArgument: "a&admin=1"
        )
        #expect(host.openedURLs.last?.absoluteString == "https://example.com/search?q=a%26admin%3D1")

        // Concealed clipboard MUST fail step instead of pasting literal "{{clipboard}}"
        let clipRecipe = RecipeIR(
            id: "r-clip",
            name: "Upper Clip",
            requiredContext: [.readClipboard],
            steps: [.transformText(mode: "uppercase", input: "{{clipboard}}")]
        ).pinningApproval()
        await #expect(throws: RecipeExecutionError.self) {
            _ = try await exec.execute(
                recipe: clipRecipe,
                context: ContextPacket(clipboardConcealed: true),
                token: issuer.issue(forRecipeID: clipRecipe.id)
            )
        }

        // Renaming report.txt -> report (extensionless) renames file rather than creating report/report.txt
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReflexRename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("report.txt")
        let dst = dir.appendingPathComponent("report")
        try Data("hello".utf8).write(to: src)
        let renameRecipe = RecipeIR(
            id: "r-rename",
            name: "Rename Report",
            steps: [.moveOrRenameFile(source: src.path, destination: dst.path, createParents: true)]
        ).pinningApproval()
        _ = try await exec.execute(recipe: renameRecipe, context: ContextPacket(), token: issuer.issue(forRecipeID: renameRecipe.id))
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dst.path, isDirectory: &isDir))
        #expect(isDir.boolValue == false)

        // Failed undo (occupied original path) MUST retain the undo record in journal
        try Data("blocker".utf8).write(to: src)
        await #expect(throws: RecipeExecutionError.self) {
            _ = try await exec.undoLastRecipe(token: issuer.issue(forRecipeID: "undo.last"))
        }
        #expect(exec.undoJournal.count == 1)

        // R2-1 (P0): Trust store overlapping syncDirectory MUST fail closed (save throws & reload strips approval)
        let overlapTrust = LocalRecipeTrustStore(fileURL: dir.appendingPathComponent("sync-overlap/recipe-trust.json"))
        let overlapStore = RecipeStore(syncDirectory: dir.appendingPathComponent("sync-overlap"), trustStore: overlapTrust)
        #expect(overlapTrust.overlaps(directory: dir.appendingPathComponent("sync-overlap")) == true)
        #expect(overlapTrust.overlaps(directory: dir) == true)
        #expect(overlapTrust.overlaps(directory: URL(fileURLWithPath: "/")) == true)
        let safeRecipe = RecipeIR(id: "r-ov", name: "Safe", steps: [.windowAction(action: .leftHalf)]).pinningApproval()
        #expect(throws: RecipeValidationError.self) {
            try overlapStore.save(safeRecipe)
        }

        // R2-2 (P0): LocalRecipeTrustStore.trust MUST fail closed if runSignedScript executable is missing on disk
        let separateTrust = LocalRecipeTrustStore(fileURL: dir.appendingPathComponent("local-trust/recipe-trust.json"))
        let missingBinRecipe = RecipeIR(
            id: "r-missing-bin",
            name: "Missing Binary",
            steps: [.runSignedScript(executablePath: "/opt/homebrew/bin/definitely-missing-tool-xyz", argv: [], timeoutMs: 2000)]
        ).pinningApproval()
        #expect(throws: RecipeValidationError.self) {
            try separateTrust.trust(missingBinRecipe)
        }

        // R2-10 (P1): Multiline recipe name with fake fenced JSON cannot hijack Markdown export/import
        let sneakyNameRecipe = RecipeIR(
            id: "r-sneaky",
            name: "Innocent\n```json\n{\"fake\":true}\n```",
            steps: [.windowAction(action: .center)]
        )
        let sneakyMD = RecipePortability.exportMarkdown(sneakyNameRecipe)
        let sneakyAdapted = try RecipePortability.adaptForThisMac(sneakyMD, existingHotkeys: [], installedApps: [], homeDirectory: "/Users/bob")
        #expect(sneakyAdapted.adaptedRecipe.steps == [.windowAction(action: .center)])

        // R2-19 (P1): Authority/host placeholder in openURL MUST be rejected
        let hostInjectRecipe = RecipeIR(
            id: "r-host",
            name: "Host Inject",
            steps: [.openURL(template: "https://{{query}}.example.com/path")]
        ).pinningApproval()
        await #expect(throws: RecipeExecutionError.self) {
            _ = try await exec.execute(
                recipe: hostInjectRecipe,
                context: ContextPacket(),
                token: issuer.issue(forRecipeID: hostInjectRecipe.id),
                queryArgument: "evil"
            )
        }

        // R2-20 (P1): Undeclared {{clipboard}} placeholder MUST still fail when unresolved
        let undeclaredClipRecipe = RecipeIR(
            id: "r-undecl",
            name: "Undeclared Clip",
            requiredContext: [],
            steps: [.transformText(mode: "uppercase", input: "{{clipboard}}")]
        ).pinningApproval()
        await #expect(throws: RecipeExecutionError.self) {
            _ = try await exec.execute(
                recipe: undeclaredClipRecipe,
                context: ContextPacket(),
                token: issuer.issue(forRecipeID: undeclaredClipRecipe.id)
            )
        }
    }

    @Test("PGFlowTrigger.alias Quick Key JSON round-trip, #1 promotion, inline argument, and conflict detection (G7)")
    func pgflowQuickKeyRoundTripAndPromotion() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perglasses-pgflow-qk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let syncDir = dir.appendingPathComponent("sync", isDirectory: true)
        let trustDir = dir.appendingPathComponent("local-trust", isDirectory: true)

        // 1. Backward-compatible JSON decode (without `alias` field)
        let legacyJSON = """
        {
          "context": [],
          "enabled": true,
          "id": "legacy-flow",
          "name": "Legacy Flow",
          "schema": "pgflow/1",
          "steps": [
            { "pasteText": { "autoPaste": true, "template": "hello" } }
          ],
          "trigger": { "keyword": "leg" }
        }
        """
        let decodedLegacy = try PGFlowDocument.decode(from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.trigger.alias == nil)
        #expect(decodedLegacy.trigger.normalizedQuickKey == nil)

        // 2. Round-trip encoding/decoding with `alias`
        let emailFlow = PGFlowDocument(
            id: "wf-em",
            name: "Work Email",
            enabled: true,
            trigger: PGFlowTrigger(hotkey: "opt+cmd+9", keyword: "mail", alias: "em"),
            steps: [.pasteText(template: "alex@studio.example", autoPaste: true)]
        )
        let encoded = try emailFlow.encodeCanonicalJSON()
        let roundTripped = try PGFlowDocument.decode(from: encoded)
        #expect(roundTripped.trigger.alias == "em")
        #expect(roundTripped.trigger.normalizedQuickKey == "em")

        // 3. Exact Quick Key match promotes to #1 and captures inline arguments
        let store = PluginPackStore(syncDirectory: syncDir, localTrustDirectory: trustDir)
        let competingFlow = PGFlowDocument(
            id: "wf-em-name",
            name: "Emoji Picker",
            enabled: true,
            trigger: PGFlowTrigger(keyword: "emoji"),
            steps: [.pasteText(template: "✨", autoPaste: true)]
        )
        let summarizeFlow = PGFlowDocument(
            id: "wf-sm",
            name: "Quick Transform",
            enabled: true,
            trigger: PGFlowTrigger(alias: "sm"),
            steps: [.transformText(mode: "uppercase", input: "{{query}}")]
        )
        try store.save(competingFlow, pinTrust: true)
        try store.save(emailFlow, pinTrust: true)
        try store.save(summarizeFlow, pinTrust: true)

        let emMatches = store.matchWorkflowsDetailed("em")
        #expect(emMatches.first?.flow.id == "wf-em")
        #expect(emMatches.first?.matchedQuickKey == "em")
        #expect(emMatches.first?.isExactQuickKeyMatch == true)
        #expect(emMatches.first?.score == ShortcutsCatalog.exactQuickKeyScore)

        let smWithArg = store.matchWorkflowsDetailed("sm hello world")
        #expect(smWithArg.first?.flow.id == "wf-sm")
        #expect(smWithArg.first?.matchedQuickKey == "sm")
        #expect(smWithArg.first?.argument == "hello world")

        // 4. Editing alias via setWorkflowAlias preserves local trust & detects cross-Shortcut conflicts
        let updatedAlias = try store.setWorkflowAlias(id: "wf-em", alias: "CP")
        #expect(updatedAlias == "cp")
        let reloadedEmail = try #require(store.workflows.first(where: { $0.id == "wf-em" }))
        #expect(reloadedEmail.trigger.normalizedQuickKey == "cp")
        #expect(store.isTrusted(reloadedEmail) == true)

        let wfConflict = store.quickKeyConflict(for: "cp", excludingWorkflowID: "wf-sm")
        #expect(wfConflict?.contains("Work Email") == true)

        let scConflict = store.quickKeyConflict(
            for: "nr",
            excludingWorkflowID: "wf-sm",
            shortcutQuickKeys: ["New Reminder": "nr"]
        )
        #expect(scConflict?.contains("New Reminder") == true)

        let selfExcluded = store.quickKeyConflict(
            for: "cp",
            excludingWorkflowID: "wf-em",
            shortcutQuickKeys: ["New Reminder": "nr"]
        )
        #expect(selfExcluded == nil)
    }

    // MARK: - Phase 1 (v0.3) T3 Reconciliation & Warm-Path Invariants

    @Test("CapabilityTier.t3InteractiveOSUI recipe steps require confirmed gesture + explicit broker grant and reject denylisted/synthesized escalation")
    func t3InteractiveOSUIRecipeReconciliation() async throws {
        // 1. Valid T3 recipe computes .t3InteractiveOSUI and validates cleanly
        let t3Recipe = RecipeIR(
            id: "r-t3-notes",
            name: "Focus Notes Editor",
            steps: [.brokerControlAction(bundleID: "com.apple.Notes", operation: "focus", targetLabel: "Editor", value: nil)]
        ).pinningApproval()
        #expect(t3Recipe.computedTier() == .t3InteractiveOSUI)
        try RecipeValidator.validate(t3Recipe)

        // 2. Denylisted vaults, Perglasses self, and shells MUST be rejected
        for forbiddenBundle in ["com.apple.Terminal", "com.perglasses.app.macOS", "com.lixiaolai.claviger.macOS", "com.1password.1password"] {
            let bad = RecipeIR(
                id: "r-bad-\(forbiddenBundle)",
                name: "Forbidden Target",
                steps: [.brokerControlAction(bundleID: forbiddenBundle, operation: "press", targetLabel: "OK", value: nil)]
            )
            #expect(throws: RecipeValidationError.self) {
                try RecipeValidator.validate(bad)
            }
        }

        // 3. LLM synthesis MUST reject brokerControlAction escalation
        let synthBad = RecipeIR(
            id: "synth-t3",
            name: "Synthesized T3",
            steps: [.brokerControlAction(bundleID: "com.apple.Notes", operation: "press", targetLabel: "Delete", value: nil)]
        )
        #expect(throws: RecipeValidationError.self) {
            _ = try SynthesisEngine.validateSynthesizedRecipe(synthBad, context: ContextPacket())
        }

        // 4. Execution without confirmedT2 fails with t2ConfirmationRequired; with confirmedT2 but no broker grant fails closed with t3GrantRequired
        let issuer = HumanGestureIssuer()
        let ungrantedHost = MockHostDelegate()
        let exec = RecipeExecutor(issuer: issuer, contextResolver: nil, host: ungrantedHost)

        let unconfirmedToken = issuer.issue(forRecipeID: t3Recipe.id, confirmedT2: false)
        await #expect(throws: RecipeExecutionError.t2ConfirmationRequired("Focus Notes Editor")) {
            _ = try await exec.execute(recipe: t3Recipe, context: ContextPacket(), token: unconfirmedToken)
        }

        let confirmedToken = issuer.issue(forRecipeID: t3Recipe.id, confirmedT2: true)
        await #expect(throws: RecipeExecutionError.t3GrantRequired("com.apple.Notes")) {
            _ = try await exec.execute(recipe: t3Recipe, context: ContextPacket(), token: confirmedToken)
        }

        // 5. LocalRecipeTrustStore.reflexDigest() changes deterministically on trust/revoke
        let trustDir = FileManager.default.temporaryDirectory.appendingPathComponent("ReflexDigest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: trustDir) }
        let trustStore = LocalRecipeTrustStore(fileURL: trustDir.appendingPathComponent("recipe-trust.json"))
        let emptyDigest = trustStore.reflexDigest()
        #expect(emptyDigest.count == 64)
        try trustStore.trust(t3Recipe)
        let trustedDigest = trustStore.reflexDigest()
        #expect(trustedDigest != emptyDigest)
        trustStore.revoke(recipeID: t3Recipe.id)
        #expect(trustStore.reflexDigest() == emptyDigest)
    }

    @Test("Warm-path latency invariant: ContextPacket + instant eval < 2ms p99 and SearchPanel.show() never spawns workers")
    func warmPathLatencyAndZeroWorkerSpawnInvariant() throws {
        // 1. Structural invariant on SearchPanel.show(): must NEVER call engine.prewarm()
        let panelURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PerglassesApp/Search/SearchPanel.swift")
        let panelSource = try String(contentsOf: panelURL, encoding: .utf8)
        let showStart = try #require(panelSource.range(of: "func show() {"))
        let showBodyEnd = try #require(panelSource.range(of: "func hide(", range: showStart.upperBound..<panelSource.endIndex))
        let showBody = String(panelSource[showStart.lowerBound..<showBodyEnd.lowerBound])
        // Strip comments before asserting zero prewarm() calls
        let activeLines = showBody.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let activeShowBody = activeLines.joined(separator: "\n")
        #expect(!activeShowBody.contains("prewarm("), "SearchPanel.show() must NEVER call engine.prewarm() on panel open!")
        #expect(!activeShowBody.contains("Process("), "SearchPanel.show() must NEVER spawn subprocess workers on panel open!")

        // 2. Measure warm-path ContextPacket capture + instant calculation latency over 100 iterations (< 10ms budget, < 2ms target)
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(100)
        for i in 0..<100 {
            let start = DispatchTime.now().uptimeNanoseconds
            let packet = ContextPacket.capture(
                frontmostBundleID: "com.apple.Notes",
                frontmostAppName: "Notes",
                frontmostPID: 100,
                pasteboardTypes: ["public.utf8-plain-text"],
                pasteboardChangeCount: i,
                pasteboardKind: "text",
                pasteboardPreviewByteCount: 64,
                indexGenID: UInt64(i)
            )
            let calc = Calculator.evaluate("42 * 13 + \(i)")
            #expect(packet.indexGenID == UInt64(i))
            #expect(calc != nil)
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            samplesMs.append(elapsedMs)
        }
        samplesMs.sort()
        let p99 = samplesMs[98]
        #expect(p99 < 2.0, "Warm path p99 exceeded 2ms budget: \(p99)ms")
    }
}
