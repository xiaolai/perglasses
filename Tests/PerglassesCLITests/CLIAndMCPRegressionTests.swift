import Foundation
import Testing
@testable import PerglassesCLI
@testable import PerglassesCore

@Suite("CLI Argument Parsing & MCP Code-Only Scope Regressions (Issues #1 & #2)")
struct CLIAndMCPRegressionTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suite = "com.perglasses.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    private func parseJSONObject(_ text: String) throws -> [String: Any] {
        let data = Data(text.utf8)
        let obj = try JSONSerialization.jsonObject(with: data)
        return try #require(obj as? [String: Any])
    }

    private func builtCLIBinaryURL() -> URL? {
        // Locate the compiled `perglasses` executable alongside the xctest bundle in `.build/<arch>/<config>/`
        let bundleURL = Bundle(for: BundleAnchor.self).bundleURL
        let buildDir = bundleURL.deletingLastPathComponent()
        let direct = buildDir.appendingPathComponent("perglasses")
        if FileManager.default.isExecutableFile(atPath: direct.path) {
            return direct
        }
        let parent = buildDir.deletingLastPathComponent().appendingPathComponent("perglasses")
        if FileManager.default.isExecutableFile(atPath: parent.path) {
            return parent
        }
        return nil
    }

    private func runCLI(_ binary: URL, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }

    // MARK: - Issue #1: CLI unknown flags & subcommand --help

    @Test("Every subcommand honors -h and --help anywhere without executing")
    func subcommandHelpAnywhereReturnsShowHelp() throws {
        let subcommands = [
            "estimate", "index", "search", "status", "speed", "eval",
            "index-service", "worker", "search-service", "mcp", "visor", "download-model",
        ]
        for sub in subcommands {
            for helpFlag in ["--help", "-h"] {
                let cases: [[String]] = [
                    [sub, helpFlag],
                    [sub, "/tmp", helpFlag],
                    [sub, "--index", "/tmp", helpFlag],
                    ["help", sub],
                ]
                for argv in cases {
                    let outcome = try CLIParser.parse(argv[...])
                    switch outcome {
                    case .showHelp(let text):
                        #expect(text.contains("Usage: \(cliName) \(sub)"), "Missing subcommand usage for \(argv)")
                    default:
                        Issue.record("Expected .showHelp for \(argv), got \(outcome)")
                    }
                }
            }
        }
    }

    @Test("Unknown flags are rejected with exit code 2 and clear error message")
    func unknownFlagsRejectedWithExitCode2() throws {
        let badInvocations: [(argv: [String], expectedFlag: String, expectedCommand: String)] = [
            (["index", "/tmp", "--exlude", "/tmp/a"], "--exlude", "index"),
            (["status", "--bogus"], "--bogus", "status"),
            (["status", "--limit", "10"], "--limit", "status"),
            (["visor", "-x"], "-x", "visor"),
            (["download-model", "--unknown"], "--unknown", "download-model"),
            (["search", "hello", "--reindex"], "--reindex", "search"),
            (["mcp", "--not-a-flag"], "--not-a-flag", "mcp"),
        ]
        for testCase in badInvocations {
            do {
                _ = try CLIParser.parse(testCase.argv[...])
                Issue.record("Expected CLIError for \(testCase.argv)")
            } catch let error as CLIError {
                #expect(error.exitCode == 2)
                #expect(error.description.contains(testCase.expectedFlag))
                #expect(error.description.contains(testCase.expectedCommand))
            }
        }
    }

    @Test("Missing option values fail with exit code 2")
    func missingOptionValueExitsWithCode2() throws {
        for argv in [["search", "-n"], ["index", "--limit"], ["download-model", "--to"]] {
            do {
                _ = try CLIParser.parse(argv[...])
                Issue.record("Expected CLIError for \(argv)")
            } catch let error as CLIError {
                #expect(error.exitCode == 2)
                #expect(error.description.contains("needs a value"))
            }
        }
    }

    @Test("Valid subcommand options, negative option values, and -- separator parse cleanly")
    func validOptionsAndDoubleDashParseCleanly() throws {
        let searchOutcome = try CLIParser.parse(["search", "--zgate", "-1.5", "-n", "5", "--", "-literal-term"][...])
        switch searchOutcome {
        case .run(let command, let args):
            #expect(command == "search")
            #expect(args.values["--zgate"] == "-1.5")
            #expect(args.values["-n"] == "5")
            #expect(args.positional == ["-literal-term"])
        default:
            Issue.record("Expected .run for valid search invocation")
        }

        let indexOutcome = try CLIParser.parse(["index", "/tmp/a", "--exclude", "/tmp/a/b", "--limit", "25", "--code"][...])
        switch indexOutcome {
        case .run(let command, let args):
            #expect(command == "index")
            #expect(args.positional == ["/tmp/a"])
            #expect(args.lists["--exclude"] == ["/tmp/a/b"])
            #expect(args.values["--limit"] == "25")
            #expect(args.code == true)
        default:
            Issue.record("Expected .run for valid index invocation")
        }
    }

    @Test("Compiled perglasses binary exits 0 on <subcmd> --help and exits 2 on unknown flags")
    func compiledCLIBinaryExitCodes() throws {
        let binary = try #require(builtCLIBinaryURL(), "Compiled perglasses binary not found in build directory")

        for sub in ["download-model", "status", "visor", "index"] {
            let res = try runCLI(binary, arguments: [sub, "--help"])
            #expect(res.status == 0, "\(sub) --help exited \(res.status); stderr=\(res.stderr)")
            #expect(res.stdout.contains("Usage: \(cliName) \(sub)"))
            #expect(res.stderr.isEmpty)
        }

        let badFlag = try runCLI(binary, arguments: ["index", "/tmp", "--exlude", "/tmp/sub"])
        #expect(badFlag.status == 2)
        #expect(badFlag.stderr.contains("--exlude"))

        let badShortFlag = try runCLI(binary, arguments: ["status", "-z"])
        #expect(badShortFlag.status == 2)
        #expect(badShortFlag.stderr.contains("-z"))

        let unknownCmd = try runCLI(binary, arguments: ["definitely-not-a-subcommand"])
        #expect(unknownCmd.status == 2)
        #expect(unknownCmd.stderr.contains("unknown command"))
    }

    // MARK: - Issue #2: MCP code-only defaults fallback

    @Test("Fresh code-only user inherits codeRoots and excludedFolders from primary suite when roots is empty")
    func mcpFreshCodeOnlyUserInheritsPrimaryCodeRoots() throws {
        let tempDir = try makeTempDir(prefix: "PerglassesMCPCodeOnly")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (primarySuite, primaryDefaults) = makeIsolatedDefaults()
        let (legacySuite, legacyDefaults) = makeIsolatedDefaults()
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }

        let codeDir = tempDir.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: codeDir, withIntermediateDirectories: true)
        let excludedDir = codeDir.appendingPathComponent("build", isDirectory: true)

        primaryDefaults.set([String](), forKey: "roots")
        primaryDefaults.set([codeDir.path], forKey: "codeRoots")
        primaryDefaults.set([excludedDir.path], forKey: "excludedFolders")

        let server = PerglassesMCPServer(
            indexDirectory: tempDir.appendingPathComponent("index", isDirectory: true),
            roots: [],
            inheritAppDefaults: true,
            primaryDefaults: primaryDefaults,
            legacyDefaults: legacyDefaults
        )

        #expect(server.approvedRoots.isEmpty)
        #expect(server.approvedCodeRoots == [codeDir.path])
        #expect(server.excludedFolders == [excludedDir.path])
    }

    @Test("Post-migration code-only user does not resurrect stale legacy roots")
    func mcpMigratedCodeOnlyUserDoesNotResurrectLegacyRoots() throws {
        let tempDir = try makeTempDir(prefix: "PerglassesMCPMigrated")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (primarySuite, primaryDefaults) = makeIsolatedDefaults()
        let (legacySuite, legacyDefaults) = makeIsolatedDefaults()
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }

        // Legacy suite has old document roots; primary already migrated and only has codeRoots.
        legacyDefaults.set(["/legacy/docs"], forKey: "roots")
        legacyDefaults.set(["/legacy/code"], forKey: "codeRoots")
        primaryDefaults.set(true, forKey: "migratedLegacyPreferencesV1")
        primaryDefaults.set(["/primary/code"], forKey: "codeRoots")

        let server = PerglassesMCPServer(
            indexDirectory: tempDir.appendingPathComponent("index", isDirectory: true),
            roots: [],
            inheritAppDefaults: true,
            primaryDefaults: primaryDefaults,
            legacyDefaults: legacyDefaults
        )

        #expect(server.approvedRoots.isEmpty)
        #expect(server.approvedCodeRoots == ["/primary/code"])
    }

    @Test("Pre-migration legacy suite falls back per-key when primary has not migrated")
    func mcpPreMigrationLegacyFallbackWorksPerKey() throws {
        let tempDir = try makeTempDir(prefix: "PerglassesMCPLegacy")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (primarySuite, primaryDefaults) = makeIsolatedDefaults()
        let (legacySuite, legacyDefaults) = makeIsolatedDefaults()
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }

        legacyDefaults.set(["/legacy/docs"], forKey: "roots")
        legacyDefaults.set(["/legacy/code"], forKey: "codeRoots")
        legacyDefaults.set(["/legacy/excluded"], forKey: "excludedFolders")

        let server = PerglassesMCPServer(
            indexDirectory: tempDir.appendingPathComponent("index", isDirectory: true),
            roots: [],
            inheritAppDefaults: true,
            primaryDefaults: primaryDefaults,
            legacyDefaults: legacyDefaults
        )

        #expect(server.approvedRoots == ["/legacy/docs"])
        #expect(server.approvedCodeRoots == ["/legacy/code"])
        #expect(server.excludedFolders == ["/legacy/excluded"])
    }

    @Test("MCP search, get_selection, read_context, and research honor code-only codeRoots with scope_empty == false")
    func mcpAllFourToolsHonorCodeOnlyScope() async throws {
        let tempDir = try makeTempDir(prefix: "PerglassesMCPToolsCodeOnly")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexDir = tempDir.appendingPathComponent("index", isDirectory: true)
        let codeDir = tempDir.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: codeDir, withIntermediateDirectories: true)

        let codeFile = codeDir.appendingPathComponent("Router.swift")
        let sourceText = "public struct SovereignRouter { public func routeCodeOnlyQuery() -> Int { 42 } }\n"
        try Data(sourceText.utf8).write(to: codeFile)

        let codeStore = try IndexStore(directory: indexDir, file: IndexStore.codeFile)
        let candidate = Candidate(
            path: codeFile.path,
            kind: .code,
            size: Int64(sourceText.utf8.count),
            mtime: Date().timeIntervalSince1970,
            inode: 777,
            device: 1
        )
        let fileID = try codeStore.insert(candidate)
        try codeStore.addSegment(
            file: fileID,
            kind: .lines,
            modality: .none,
            loc: 1,
            locEnd: 1,
            excerpt: "SovereignRouter.routeCodeOnlyQuery",
            text: sourceText,
            vector: nil
        )
        try codeStore.finish(fileID, state: "done")

        let (primarySuite, primaryDefaults) = makeIsolatedDefaults()
        let (legacySuite, legacyDefaults) = makeIsolatedDefaults()
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            legacyDefaults.removePersistentDomain(forName: legacySuite)
        }

        primaryDefaults.set([String](), forKey: "roots")
        primaryDefaults.set([codeDir.path], forKey: "codeRoots")

        let server = PerglassesMCPServer(
            indexDirectory: indexDir,
            roots: [],
            inheritAppDefaults: true,
            primaryDefaults: primaryDefaults,
            legacyDefaults: legacyDefaults,
            queryEmbedder: { _, _, _ in nil }
        )

        #expect(server.approvedRoots.isEmpty)
        #expect(server.approvedCodeRoots == [codeDir.path])

        // 1. perglasses_search (code: true) -> scope_empty == false, finds Router.swift
        let (searchRaw, searchIsErr) = await server.callTool(
            name: "perglasses_search",
            arguments: ["query": "routeCodeOnlyQuery", "code": true]
        )
        #expect(!searchIsErr)
        let searchJSON = try parseJSONObject(searchRaw)
        #expect(searchJSON["ok"] as? Bool == true)
        #expect(searchJSON["scope_empty"] as? Bool == false)
        let hits = try #require(searchJSON["hits"] as? [[String: Any]])
        #expect(hits.contains { ($0["path"] as? String) == codeFile.path })

        // 2. perglasses_get_selection -> scope_empty == false (codePolicy is non-empty)
        let (selRaw, selIsErr) = await server.callTool(
            name: "perglasses_get_selection",
            arguments: ["scope": "selected"]
        )
        #expect(!selIsErr)
        let selJSON = try parseJSONObject(selRaw)
        #expect(selJSON["ok"] as? Bool == true)
        #expect(selJSON["scope_empty"] as? Bool == false)

        // 3. perglasses_read_context -> scope_empty == false, returns code file passage
        let (ctxRaw, ctxIsErr) = await server.callTool(
            name: "perglasses_read_context",
            arguments: ["items": [["path": codeFile.path]]]
        )
        #expect(!ctxIsErr)
        let ctxJSON = try parseJSONObject(ctxRaw)
        #expect(ctxJSON["ok"] as? Bool == true)
        #expect(ctxJSON["scope_empty"] as? Bool == false)
        let passages = try #require(ctxJSON["passages"] as? [[String: Any]])
        #expect(passages.count == 1)
        #expect((passages.first?["text"] as? String)?.contains("routeCodeOnlyQuery") == true)

        // 4. perglasses_research (code: true) passes the non-empty activeRoots gate
        //    (fails on stale expected_index_gen_id rather than returning scope_empty: true)
        let (resRaw, resIsErr) = await server.callTool(
            name: "perglasses_research",
            arguments: ["question": "How does SovereignRouter work?", "code": true, "expected_index_gen_id": 999_999]
        )
        #expect(resIsErr)
        let resJSON = try parseJSONObject(resRaw)
        #expect(resJSON["scope_empty"] as? Bool != true)
        #expect(resJSON["error_code"] as? String == "stale")
    }

    @Test("index-service accepts --defer-code-sync and defaults linger to 300 in help")
    func indexServiceDeferCodeSyncFlagParses() throws {
        let outcome = try CLIParser.parse(["index-service", "--defer-initial-sync", "--defer-code-sync", "--code-root", "/tmp", "/tmp"][...])
        switch outcome {
        case .run(let cmd, let args):
            #expect(cmd == "index-service")
            #expect(args.flags.contains("--defer-initial-sync"))
            #expect(args.flags.contains("--defer-code-sync"))
        default:
            Issue.record("Expected .run for index-service --defer-code-sync, got \(outcome)")
        }
        let help = try CLIParser.parse(["index-service", "--help"][...])
        switch help {
        case .showHelp(let text):
            #expect(text.contains("--defer-code-sync"))
            #expect(text.contains("default 300"))
        default:
            Issue.record("Expected .showHelp for index-service --help")
        }
    }
}

private final class BundleAnchor {}
