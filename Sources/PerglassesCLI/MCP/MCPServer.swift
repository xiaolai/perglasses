import PerglassesControl
import PerglassesCore
import Foundation

/// Thread-safe lazy query embedder for `PerglassesMCPServer` providing real semantic vector search
/// via local `LlamaEmbedder` / `makeEmbedder(textOnly: true)` with graceful BM25 fallback when unavailable.
final class MCPQueryEmbedderBox: @unchecked Sendable {
    private let logURL: URL
    private let lock = NSLock()
    private var encoder: (any Embedder)?
    private var unavailable = false
    private var vectorCache: [String: [Float]] = [:]

    init(indexDirectory: URL) {
        self.logURL = indexDirectory.appendingPathComponent("worker-mcp-query.log")
    }

    func embed(query: String, code: Bool, expectedVectorSource: String?) -> [Float]? {
        let key = (code ? "code\u{0}" : "") + query
        if let cached = lock.withLock({ vectorCache[key] }) {
            return cached
        }
        return lock.withLock {
            if let cached = vectorCache[key] { return cached }
            guard !unavailable else { return nil }
            let worker: any Embedder
            if let existing = encoder {
                worker = existing
            } else {
                do {
                    let created = try makeEmbedder(textOnly: true, log: logURL, qos: .userInitiated)
                    encoder = created
                    worker = created
                } catch {
                    unavailable = true
                    return nil
                }
            }
            // Refuse vector mismatch across different embedding models -> graceful BM25 fallback.
            if let expected = expectedVectorSource, !expected.isEmpty, worker.info.vectorSource != expected {
                return nil
            }
            do {
                let prompt = code ? Prompts.codeQuery(query) : Prompts.query(query)
                guard let vec = try worker.embedTexts([prompt]).first, !vec.isEmpty else {
                    return nil
                }
                if vectorCache.count > 256 { vectorCache.removeAll() }
                vectorCache[key] = vec
                return vec
            } catch {
                encoder?.close()
                encoder = nil
                return nil
            }
        }
    }

    func close() {
        lock.withLock {
            encoder?.close()
            encoder = nil
            vectorCache.removeAll()
        }
    }
}

#if os(macOS)
/// Async code-signed `NSXPCConnection` transport implementing `ControlTransportProtocol`
/// for `ReconcilingControlClient` (supports cancellation and post-timeout receipt reconciliation).
final class XPCControlTransport: ControlTransportProtocol, @unchecked Sendable {
    private let xpcLock = NSLock()
    private var xpcConnection: NSXPCConnection?

    func executeControlJSON(_ requestJSON: String) async throws -> String {
        try await invokeXPC { proxy, finish in
            proxy.executeControlJSON(requestJSON) { replyJSON in
                finish(.success(replyJSON))
            }
        }
    }

    func reconcileReceiptJSON(
        idempotencyKey: String,
        principalID: String,
        runID: String,
        grantID: String,
        requestFingerprint: String
    ) async throws -> String {
        try await invokeXPC { proxy, finish in
            proxy.reconcileReceiptJSON(
                idempotencyKey,
                principalID: principalID,
                runID: runID,
                grantID: grantID,
                requestFingerprint: requestFingerprint
            ) { replyJSON in
                finish(.success(replyJSON))
            }
        }
    }

    func invalidate() {
        xpcLock.withLock {
            xpcConnection?.invalidate()
            xpcConnection = nil
        }
    }

    private func invokeXPC(
        _ call: @escaping @Sendable (PerglassesControlXPCProtocol, @escaping @Sendable (Result<String, Error>) -> Void) -> Void
    ) async throws -> String {
        let conn = ensureXPCConnection()
        return try await withCheckedThrowingContinuation { continuation in
            final class OnceGate: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.withLock {
                        guard !done else { return false }
                        done = true
                        return true
                    }
                }
            }
            let gate = OnceGate()
            let finish: @Sendable (Result<String, Error>) -> Void = { result in
                guard gate.claim() else { return }
                continuation.resume(with: result)
            }
            guard let proxy = conn.remoteObjectProxyWithErrorHandler({ err in
                finish(.failure(ControlTransportError.xpcFailure(err.localizedDescription)))
            }) as? PerglassesControlXPCProtocol else {
                finish(.failure(ControlTransportError.unavailable))
                return
            }
            call(proxy, finish)
        }
    }

    private func ensureXPCConnection() -> NSXPCConnection {
        xpcLock.withLock {
            if let existing = xpcConnection { return existing }
            let conn = NSXPCConnection(machServiceName: ControlXPCConstants.machServiceName, options: [])
            conn.setCodeSigningRequirement(ControlXPCConstants.codeSigningRequirement)
            conn.remoteObjectInterface = NSXPCInterface(with: PerglassesControlXPCProtocol.self)
            conn.invalidationHandler = { [weak self] in
                self?.xpcLock.withLock { self?.xpcConnection = nil }
            }
            conn.resume()
            xpcConnection = conn
            return conn
        }
    }
}
#endif

/// Thin unified 9-tool Swift MCP server (`Helpers/perglasses mcp`) over multiplexed async JSON-RPC 2.0.
///
/// Backed by `IndexStore`, `Searcher`, `ObserveService` (fail-closed, pre-ranking scoped, vector/hybrid),
/// and `ReconcilingControlClient` (multi-principal + idempotency + post-timeout receipt reconciliation).
///
/// Tools exposed (strictly 9 — zero screen_capture, clipboard, AppleScript, or Shortcuts):
///   1. `perglasses_search`        (in-process PerglassesCore FTS5/vector hybrid search, fail-closed root-scoped)
///   2. `perglasses_research`      (spawns XAG `ask_round4.py --backend perglasses` on demand, fail-closed root-scoped)
///   3. `perglasses_get_selection` (read-only live UI selection/results bridge, fail-closed root-scoped)
///   4. `perglasses_read_context`  (read-only exact segment/page-range context reader, fail-closed root-scoped)
///   5. `os_overview`              (code-signed XPC -> `perglasses-control`)
///   6. `app_control`              (code-signed XPC -> `perglasses-control`)
///   7. `window_manage`            (code-signed XPC -> `perglasses-control`)
///   8. `ui_snapshot`              (code-signed XPC -> `perglasses-control`)
///   9. `ui_act`                   (code-signed XPC -> `perglasses-control`; Safe Control: focus | scroll_to_visible)
final class PerglassesMCPServer: @unchecked Sendable {
    private let indexDirectory: URL
    let approvedRoots: [String]
    let excludedFolders: [String]
    let approvedCodeRoots: [String]
    private let embedderBox: MCPQueryEmbedderBox
    private let observeService: ObserveService
    private let proposalStore: ProposalStore
    private let controlClient: ReconcilingControlClient?
    #if os(macOS)
    private let xpcTransport: XPCControlTransport?
    #endif

    static func resolveAppDefaultsScope(
        primary: UserDefaults?,
        legacy: UserDefaults?
    ) -> (roots: [String], excludedFolders: [String], codeRoots: [String]) {
        let migrated = primary?.bool(forKey: "migratedLegacyPreferencesV1") == true
        func readStringArray(forKey key: String) -> [String] {
            if let primary, primary.object(forKey: key) != nil {
                return (primary.stringArray(forKey: key) ?? []).filter { !$0.isEmpty }
            }
            if !migrated, let legacy, legacy.object(forKey: key) != nil {
                return (legacy.stringArray(forKey: key) ?? []).filter { !$0.isEmpty }
            }
            return []
        }
        return (
            roots: readStringArray(forKey: "roots"),
            excludedFolders: readStringArray(forKey: "excludedFolders"),
            codeRoots: readStringArray(forKey: "codeRoots")
        )
    }

    init(
        indexDirectory: URL,
        roots: [String],
        excludedFolders: [String] = [],
        codeRoots: [String] = [],
        inheritAppDefaults: Bool = true,
        primaryDefaults: UserDefaults? = nil,
        legacyDefaults: UserDefaults? = nil,
        queryEmbedder: ObserveQueryEmbedder? = nil,
        controlTransport: ControlTransportProtocol? = nil
    ) {
        self.indexDirectory = indexDirectory
        // If no explicit CLI roots were passed and inheritance is enabled, inherit Perglasses.app's saved
        // approved folder scope per-key (falling back to legacyDefaultsSuite only for keys absent from
        // primary when legacy preferences have not yet been migrated).
        // If STILL empty, `ObserveService` fails closed (returns 0 files, NEVER falls back to all indexed files).
        if inheritAppDefaults {
            let resolvedPrimary = primaryDefaults ?? UserDefaults(suiteName: "com.perglasses.app.macOS")
            let resolvedLegacy = legacyDefaults ?? UserDefaults(suiteName: AppPaths.legacyDefaultsSuite)
            let saved = Self.resolveAppDefaultsScope(primary: resolvedPrimary, legacy: resolvedLegacy)
            self.approvedRoots = roots.isEmpty ? saved.roots : roots
            self.excludedFolders = excludedFolders.isEmpty ? saved.excludedFolders : excludedFolders
            self.approvedCodeRoots = codeRoots.isEmpty ? saved.codeRoots : codeRoots
        } else {
            self.approvedRoots = roots
            self.excludedFolders = excludedFolders
            self.approvedCodeRoots = codeRoots
        }

        let box = MCPQueryEmbedderBox(indexDirectory: indexDirectory)
        self.embedderBox = box
        let resolvedEmbedder: ObserveQueryEmbedder = queryEmbedder ?? { query, code, expectedSource in
            box.embed(query: query, code: code, expectedVectorSource: expectedSource)
        }
        self.observeService = ObserveService(
            indexDirectory: indexDirectory,
            approvedRoots: self.approvedRoots,
            excludedFolders: self.excludedFolders,
            approvedCodeRoots: self.approvedCodeRoots,
            requireExistingFile: true,
            queryEmbedder: resolvedEmbedder
        )
        self.proposalStore = ProposalStore()

        #if os(macOS)
        if let customTransport = controlTransport {
            self.xpcTransport = nil
            self.controlClient = ReconcilingControlClient(transport: customTransport)
        } else {
            let transport = XPCControlTransport()
            self.xpcTransport = transport
            self.controlClient = ReconcilingControlClient(transport: transport)
        }
        #else
        if let customTransport = controlTransport {
            self.controlClient = ReconcilingControlClient(transport: customTransport)
        } else {
            self.controlClient = nil
        }
        #endif
    }

    func serve() -> Int32 {
        let rpc = MultiplexedJSONRPCServer(
            handler: { [self] req in
                await self.handle(request: req)
            },
            writer: { line in
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
            }
        )
        let done = DispatchSemaphore(value: 0)
        Task {
            await rpc.serveLines { readLine() }
            done.signal()
        }
        done.wait()
        embedderBox.close()
        #if os(macOS)
        xpcTransport?.invalidate()
        #endif
        return 0
    }

    private func handle(request: MultiplexedJSONRPCServer.Request) async -> String {
        let params: [String: Any]
        if let data = request.paramsJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            params = obj
        } else {
            params = [:]
        }

        switch request.method {
        case "initialize":
            return MultiplexedJSONRPCServer.responseJSON(idJSON: request.idJSON, result: [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "perglasses", "version": "3.0.0"],
            ])
        case "ping":
            return MultiplexedJSONRPCServer.responseJSON(idJSON: request.idJSON, result: [String: Any]())
        case "tools/list":
            return MultiplexedJSONRPCServer.responseJSON(idJSON: request.idJSON, result: ["tools": Self.toolDefinitions])
        case "sovereign/visor":
            let snapshot = SovereignVisorBuilder.buildSnapshot(indexDirectory: indexDirectory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(snapshot),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                return MultiplexedJSONRPCServer.responseJSON(idJSON: request.idJSON, result: obj)
            }
            return MultiplexedJSONRPCServer.errorJSON(idJSON: request.idJSON, code: -32603, message: "Failed to encode visor snapshot")
        case "sovereign/propose":
            return handlePropose(idJSON: request.idJSON, params: params)
        case "tools/call":
            guard let name = params["name"] as? String else {
                return MultiplexedJSONRPCServer.errorJSON(idJSON: request.idJSON, code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (payload, isError) = await callTool(name: name, arguments: args)
            return MultiplexedJSONRPCServer.responseJSON(idJSON: request.idJSON, result: [
                "content": [["type": "text", "text": payload]],
                "isError": isError,
            ])
        default:
            return MultiplexedJSONRPCServer.errorJSON(idJSON: request.idJSON, code: -32601, message: "Method not found: \(request.method)")
        }
    }

    func callTool(name: String, arguments: [String: Any]) async -> (String, Bool) {
        switch name {
        case "perglasses_search":
            return runLocalSearch(arguments)
        case "perglasses_research":
            return await runXAGResearch(arguments)
        case "perglasses_get_selection":
            return runGetSelection(arguments)
        case "perglasses_read_context":
            return runReadContext(arguments)
        case "os_overview", "app_control", "window_manage", "ui_snapshot", "ui_act":
            return await forwardToControlXPC(tool: name, arguments: arguments)
        default:
            return ("{\"ok\":false,\"error\":\"Unknown tool \(name)\"}", true)
        }
    }

    // MARK: - Sovereign Propose (Untrusted Staging Only — Zero Approval / Zero Execution)

    private func handlePropose(idJSON: String, params: [String: Any]) -> String {
        guard let principalID = params["principal_id"] as? String,
              !principalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return MultiplexedJSONRPCServer.errorJSON(idJSON: idJSON, code: -32602, message: "principal_id is required")
        }
        guard let title = params["title"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return MultiplexedJSONRPCServer.errorJSON(idJSON: idJSON, code: -32602, message: "title is required")
        }
        guard let rawSteps = params["steps"] as? [[String: Any]], !rawSteps.isEmpty,
              let stepsData = try? JSONSerialization.data(withJSONObject: rawSteps),
              let decodedSteps = try? JSONDecoder().decode([ProposedStepPayload].self, from: stepsData) else {
            return MultiplexedJSONRPCServer.errorJSON(idJSON: idJSON, code: -32602, message: "valid steps array is required")
        }
        let gen = try? observeService.currentIndexGenID(code: false)
        let incoming = StagedProposal(
            principalID: principalID,
            runID: (params["run_id"] as? String) ?? ControlGrant.defaultRunID,
            title: title,
            rationale: (params["rationale"] as? String) ?? "",
            suggestedKeyword: params["suggested_keyword"] as? String,
            suggestedHotkey: params["suggested_hotkey"] as? String,
            steps: decodedSteps,
            status: .pending,
            indexGenID: gen
        )
        do {
            let staged = try proposalStore.stage(incoming)
            return MultiplexedJSONRPCServer.responseJSON(idJSON: idJSON, result: [
                "ok": true,
                "proposal_id": staged.id,
                "status": staged.status.rawValue,
                "proposal_digest": staged.proposalDigest,
                "approval_authority": "native:Perglasses.app",
            ])
        } catch {
            return MultiplexedJSONRPCServer.errorJSON(idJSON: idJSON, code: -32602, message: error.localizedDescription)
        }
    }

    // MARK: - 1. In-Process PerglassesCore Search (Zero TCC, Fail-Closed Root-Scoped, Vector-Enabled)

    private func runLocalSearch(_ args: [String: Any]) -> (String, Bool) {
        guard let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("{\"ok\":false,\"error\":\"query is required\"}", true)
        }
        let code = args["code"] as? Bool ?? false
        let limit = max(1, min((args["limit"] as? NSNumber)?.intValue ?? 15, 50))
        let includeText = args["include_text"] as? Bool ?? true
        let maxExcerptChars = (args["max_excerpt_chars"] as? NSNumber)?.intValue ?? ObserveService.defaultMaxExcerptChars
        let perSegment = args["per_segment"] as? Bool ?? false
        let kinds = (args["kinds"] as? [String]).map { Set($0.compactMap(FileKind.init(rawValue:))) }
        let expectedGen = (args["expected_index_gen_id"] as? NSNumber)?.uint64Value
        let callerRoots = args["roots"] as? [String]
        let aiFolderID = args["ai_folder_id"] as? String

        let req = ObserveRequest(
            query: query,
            code: code,
            kinds: kinds,
            limit: limit,
            includeText: includeText,
            maxExcerptChars: maxExcerptChars,
            perSegment: perSegment,
            expectedIndexGenID: expectedGen,
            callerRoots: callerRoots,
            aiFolderID: aiFolderID
        )

        do {
            let response = try observeService.search(req)
            if !response.ok {
                var errPayload: [String: Any] = [
                    "ok": false,
                    "error_code": response.errorCode ?? "search_failed",
                    "error": response.errorMessage ?? "Search failed",
                    "index_gen_id": response.indexGenID,
                ]
                if let expected = response.expectedIndexGenID {
                    errPayload["expected_index_gen_id"] = expected
                }
                return (encodeJSON(errPayload), true)
            }

            let rows: [[String: Any]] = response.hits.map { obs in
                var row = hitFields(obs.hit, text: obs.text)
                if obs.textTruncated { row["text_truncated"] = true }
                return row
            }
            return (encodeJSON([
                "ok": true,
                "query": response.query,
                "index_gen_id": response.indexGenID,
                "meaning": response.meaningUsed,
                "scope_empty": response.scopeEmpty,
                "hits": rows,
            ]), false)
        } catch {
            return (encodeJSON(["ok": false, "error": "\(error)"]), true)
        }
    }

    // MARK: - 1b. Live Selection Bridge & Exact Context Reader (Fail-Closed Read-Only)

    private func runGetSelection(_ args: [String: Any]) -> (String, Bool) {
        let scopeRaw = (args["scope"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "selected"
        guard let scope = ObserveSelectionRequest.Scope(rawValue: scopeRaw) else {
            return (encodeJSON(["ok": false, "error": "Invalid scope '\(scopeRaw)'; expected 'selected' or 'all'"]), true)
        }
        let sessionID = args["session_id"] as? String
        let includeText = args["include_text"] as? Bool ?? true
        let maxCharsPerItem = (args["max_chars_per_item"] as? NSNumber)?.intValue ?? 4_000
        let maxTotalChars = (args["max_total_chars"] as? NSNumber)?.intValue ?? 32_000
        let expectedGen: UInt64?
        if let rawExpectedGen = args["expected_index_gen_id"], !(rawExpectedGen is NSNull) {
            guard let parsed = Self.parseExpectedIndexGenID(rawExpectedGen) else {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Invalid expected_index_gen_id; expected non-negative integer",
                ]), true)
            }
            expectedGen = parsed
        } else {
            expectedGen = nil
        }

        let req = ObserveSelectionRequest(
            scope: scope,
            sessionID: sessionID,
            includeText: includeText,
            maxCharsPerItem: maxCharsPerItem,
            maxTotalChars: maxTotalChars,
            expectedIndexGenID: expectedGen
        )
        do {
            let response = try observeService.getSelection(req)
            if !response.ok {
                var errPayload: [String: Any] = [
                    "ok": false,
                    "error_code": response.errorCode ?? "selection_failed",
                    "error": response.errorMessage ?? "Unable to read selection",
                    "index_gen_id": response.indexGenID,
                ]
                if let expected = response.expectedIndexGenID {
                    errPayload["expected_index_gen_id"] = expected
                }
                return (encodeJSON(errPayload), true)
            }
            let itemDicts: [[String: Any]] = response.items.map { item in
                var d: [String: Any] = [
                    "path": item.path,
                    "file_kind": item.fileKind,
                    "segment_id": item.segmentID,
                    "modified": item.modified,
                    "size": item.size,
                    "text_truncated": item.textTruncated,
                ]
                if let loc = item.loc { d["page_or_loc"] = loc }
                if let locEnd = item.locEnd { d["loc_end"] = locEnd }
                if let excerpt = item.excerpt { d["excerpt"] = excerpt }
                if let text = item.text { d["text"] = text }
                return d
            }
            let relationDicts: [[String: Any]] = response.deepRelations.map { rel in
                [
                    "subject": rel.subject,
                    "relation": rel.relation,
                    "object": rel.object,
                    "evidence_ids": rel.evidenceIDs,
                ]
            }
            var payload: [String: Any] = [
                "ok": true,
                "query": response.query,
                "index_gen_id": response.indexGenID,
                "scope_empty": response.scopeEmpty,
                "items": itemDicts,
                "deep_relations": relationDicts,
            ]
            if let sid = response.sessionID { payload["session_id"] = sid }
            if let surface = response.surface { payload["surface"] = surface }
            return (encodeJSON(payload), false)
        } catch {
            return (encodeJSON(["ok": false, "error": "\(error)"]), true)
        }
    }

    private func runReadContext(_ args: [String: Any]) -> (String, Bool) {
        guard let rawItems = args["items"] as? [[String: Any]], !rawItems.isEmpty else {
            return (encodeJSON(["ok": false, "error": "items array is required"]), true)
        }
        var parsedItems: [ObserveReadContextItemRequest] = []
        for raw in rawItems {
            guard let path = raw["path"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let segIDs = (raw["segment_ids"] as? [NSNumber])?.map(\.int64Value)
            var pageRange: ClosedRange<Int>?
            if let pr = raw["page_range"] as? [NSNumber], pr.count == 2 {
                let lo = pr[0].intValue
                let hi = pr[1].intValue
                if lo <= hi { pageRange = lo...hi }
            }
            parsedItems.append(ObserveReadContextItemRequest(path: path, segmentIDs: segIDs, pageRange: pageRange))
        }
        guard !parsedItems.isEmpty else {
            return (encodeJSON(["ok": false, "error": "items must contain at least one entry with a non-empty path"]), true)
        }
        let maxCharsPerItem = (args["max_chars_per_item"] as? NSNumber)?.intValue ?? 4_000
        let maxTotalChars = (args["max_total_chars"] as? NSNumber)?.intValue ?? 32_000
        let expectedGen: UInt64?
        if let rawExpectedGen = args["expected_index_gen_id"], !(rawExpectedGen is NSNull) {
            guard let parsed = Self.parseExpectedIndexGenID(rawExpectedGen) else {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Invalid expected_index_gen_id; expected non-negative integer",
                ]), true)
            }
            expectedGen = parsed
        } else {
            expectedGen = nil
        }

        let req = ObserveReadContextRequest(
            items: parsedItems,
            maxCharsPerItem: maxCharsPerItem,
            maxTotalChars: maxTotalChars,
            expectedIndexGenID: expectedGen
        )
        do {
            let response = try observeService.readContext(req)
            if !response.ok {
                var errPayload: [String: Any] = [
                    "ok": false,
                    "error_code": response.errorCode ?? "read_context_failed",
                    "error": response.errorMessage ?? "Unable to read context",
                    "index_gen_id": response.indexGenID,
                ]
                if let expected = response.expectedIndexGenID {
                    errPayload["expected_index_gen_id"] = expected
                }
                return (encodeJSON(errPayload), true)
            }
            let passageDicts: [[String: Any]] = response.passages.map { p in
                var d: [String: Any] = [
                    "path": p.path,
                    "file_kind": p.fileKind,
                    "segment_id": p.segmentID,
                    "modified": p.modified,
                    "size": p.size,
                    "text": p.text,
                    "text_truncated": p.textTruncated,
                ]
                if let loc = p.loc { d["page_or_loc"] = loc }
                if let locEnd = p.locEnd { d["loc_end"] = locEnd }
                if let excerpt = p.excerpt { d["excerpt"] = excerpt }
                return d
            }
            return (encodeJSON([
                "ok": true,
                "index_gen_id": response.indexGenID,
                "scope_empty": response.scopeEmpty,
                "passages": passageDicts,
            ]), false)
        } catch {
            return (encodeJSON(["ok": false, "error": "\(error)"]), true)
        }
    }

    // MARK: - 2. On-Demand XAG Multi-Hop Research (Fail-Closed Root-Scoped)

    static func resolveExecutablePath(fallback: String = CommandLine.arguments[0]) -> String {
        if let exeURL = Bundle.main.executableURL {
            return exeURL.resolvingSymlinksInPath().path
        }
        return URL(fileURLWithPath: fallback).resolvingSymlinksInPath().path
    }

    static func resolveXAGScriptPath(executablePath: String? = nil) -> String? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let explicit = env["PERGLASSES_XAG_SCRIPT"], !explicit.isEmpty {
            candidates.append(explicit)
        }
        if let xagDir = env["PERGLASSES_XAG_DIR"], !xagDir.isEmpty {
            candidates.append(URL(fileURLWithPath: xagDir).appendingPathComponent("ask_round4.py").path)
        }
        // Resolve Contents/Resources/xag/ask_round4.py relative to Contents/Helpers/perglasses
        let resolvedExe = executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ?? resolveExecutablePath()
        let helperURL = URL(fileURLWithPath: resolvedExe)
        let contentsURL = helperURL.deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(contentsURL.appendingPathComponent("Resources/xag/ask_round4.py").path)
        candidates.append("/Applications/Perglasses.app/Contents/Resources/xag/ask_round4.py")
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private func runXAGResearch(_ args: [String: Any]) async -> (String, Bool) {
        guard let question = args["question"] as? String, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("{\"ok\":false,\"error\":\"question is required\"}", true)
        }
        let codeOnly = args["code"] as? Bool ?? false
        let activeRoots = codeOnly ? approvedCodeRoots : approvedRoots
        guard !activeRoots.isEmpty else {
            let gen = (try? observeService.currentIndexGenID(code: codeOnly)) ?? 0
            return (encodeJSON([
                "ok": true,
                "scope_empty": true,
                "index_gen_id": gen,
                "answer": "",
                "evidence": [Any](),
            ]), false)
        }
        if let rawExpectedGen = args["expected_index_gen_id"], !(rawExpectedGen is NSNull) {
            guard let expectedGen = Self.parseExpectedIndexGenID(rawExpectedGen) else {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Invalid expected_index_gen_id; expected non-negative integer",
                ]), true)
            }
            var checkCode = codeOnly
            if let rawScopeVal = args["expected_index_scope"], !(rawScopeVal is NSNull) {
                guard let rawScopeStr = rawScopeVal as? String else {
                    return (encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.staleSnapshot.rawValue,
                        "error": "Invalid expected_index_scope; expected 'main' or 'code'",
                    ]), true)
                }
                let rawScope = rawScopeStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !rawScope.isEmpty {
                    guard rawScope == "main" || rawScope == "code" else {
                        return (encodeJSON([
                            "ok": false,
                            "error_code": ControlErrorCode.staleSnapshot.rawValue,
                            "error": "Unsupported expected_index_scope '\(rawScope)'; expected 'main' or 'code'",
                        ]), true)
                    }
                    checkCode = (rawScope == "code")
                }
            }
            do {
                let freshness = try observeService.checkFreshness(expectedIndexGenID: expectedGen, code: checkCode)
                if !freshness.matches {
                    return (encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.staleSnapshot.rawValue,
                        "expected_index_gen_id": expectedGen,
                        "index_gen_id": freshness.currentIndexGenID,
                    ]), true)
                }
            } catch {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "expected_index_gen_id": expectedGen,
                    "error": "Unable to verify index_gen_id: \(error)",
                ]), true)
            }
        }

        let reranker: String
        if let rawReranker = args["reranker"] {
            guard let s = rawReranker as? String, ["none", "minilm", "m3"].contains(s) else {
                return (encodeJSON(["ok": false, "error": "Unsupported reranker; expected one of none, minilm, m3"]), true)
            }
            reranker = s
        } else {
            reranker = "none"
        }
        guard let scriptPath = Self.resolveXAGScriptPath() else {
            return (encodeJSON(["ok": false, "error": "XAG ask_round4.py not found in bundle Resources/xag or PERGLASSES_XAG_DIR"]), true)
        }
        let python = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        var argv = [
            scriptPath,
            "--backend", "perglasses",
            "--perglasses-bin", Self.resolveExecutablePath(),
            "--perglasses-index", indexDirectory.path,
            "--reranker", reranker,
            "--question", question,
        ]
        if !approvedRoots.isEmpty {
            argv.append("--roots")
            argv.append(contentsOf: approvedRoots)
        }
        if !approvedCodeRoots.isEmpty {
            argv.append("--code-roots")
            argv.append(contentsOf: approvedCodeRoots)
        }
        if args["first_only"] as? Bool == true { argv.append("--first-only") }
        if codeOnly { argv.append("--code") }
        // Never forward `--include-code` when approvedCodeRoots is empty (prevents unscoped code fallback!).
        if args["include_code"] as? Bool == true && !approvedCodeRoots.isEmpty {
            argv.append("--include-code")
        }
        process.arguments = argv

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try process.run()
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if process.terminationStatus == 0, !text.isEmpty {
                            continuation.resume(returning: (text, false))
                        } else {
                            continuation.resume(returning: (self.encodeJSON(["ok": false, "error": text.isEmpty ? "XAG research failed" : text]), true))
                        }
                    } catch {
                        continuation.resume(returning: (self.encodeJSON(["ok": false, "error": "\(error)"]), true))
                    }
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    // MARK: - 3..7. Code-Signed XPC Forwarding -> perglasses-control (With Freshness + Reconciliation)

    private func forwardToControlXPC(tool: String, arguments: [String: Any]) async -> (String, Bool) {
        guard let controlClient else {
            return ("{\"ok\":false,\"error\":\"macOS only\"}", true)
        }

        // Enforce index freshness guard when an agent supplies `expected_index_gen_id` on an act/follow-up call.
        var expectedGen: UInt64?
        let expectedScopeRaw: String?
        if let rawScopeVal = arguments["expected_index_scope"], !(rawScopeVal is NSNull) {
            guard let scopeStr = rawScopeVal as? String else {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Invalid expected_index_scope; expected 'main' or 'code'",
                ]), true)
            }
            expectedScopeRaw = scopeStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        } else {
            expectedScopeRaw = nil
        }
        let checkCodeIndex = (expectedScopeRaw == "code")
        if let rawExpectedGen = arguments["expected_index_gen_id"], !(rawExpectedGen is NSNull) {
            guard let parsedGen = Self.parseExpectedIndexGenID(rawExpectedGen) else {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Invalid expected_index_gen_id; expected non-negative integer",
                ]), true)
            }
            expectedGen = parsedGen
            if let scope = expectedScopeRaw, !scope.isEmpty, scope != "main" && scope != "code" {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Unsupported expected_index_scope '\(scope)'; expected 'main' or 'code'",
                ]), true)
            }
            do {
                let freshness = try observeService.checkFreshness(expectedIndexGenID: parsedGen, code: checkCodeIndex)
                if !freshness.matches {
                    return (encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.staleSnapshot.rawValue,
                        "expected_index_gen_id": parsedGen,
                        "expected_index_scope": checkCodeIndex ? "code" : "main",
                        "index_gen_id": freshness.currentIndexGenID,
                        "error": "Index generation changed since last Observe call",
                    ]), true)
                }
            } catch {
                return (encodeJSON([
                    "ok": false,
                    "error_code": ControlErrorCode.staleSnapshot.rawValue,
                    "error": "Unable to verify index_gen_id: \(error)",
                ]), true)
            }
        }

        let req = ControlRPCRequest(
            tool: tool,
            grant_id: arguments["grant_id"] as? String,
            principal_id: arguments["principal_id"] as? String,
            run_id: arguments["run_id"] as? String,
            idempotency_key: arguments["idempotency_key"] as? String,
            expected_index_gen_id: expectedGen,
            expected_index_scope: expectedScopeRaw,
            bundle_id: arguments["bundle_id"] as? String,
            action: arguments["action"] as? String,
            snapshot_id: arguments["snapshot_id"] as? String,
            generation: (arguments["generation"] as? NSNumber)?.intValue,
            node_id: arguments["node_id"] as? String,
            value: arguments["value"] as? String,
            menu_path: arguments["menu_path"] as? [String],
            confirmation_token: arguments["confirmation_token"] as? String,
            x: (arguments["x"] as? NSNumber)?.doubleValue,
            y: (arguments["y"] as? NSNumber)?.doubleValue,
            width: (arguments["width"] as? NSNumber)?.doubleValue,
            height: (arguments["height"] as? NSNumber)?.doubleValue,
            tile: arguments["tile"] as? String
        )
        return await controlClient.execute(req)
    }

    // MARK: - JSON Helpers & 7-Tool Schema

    private static func parseExpectedIndexGenID(_ raw: Any) -> UInt64? {
        guard let num = raw as? NSNumber else { return nil }
        // Reject booleans (`CFBooleanGetTypeID()`), floats, negatives, and out-of-range doubles.
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let objCType = String(cString: num.objCType)
        if objCType == "f" || objCType == "d" {
            let dbl = num.doubleValue
            guard dbl.isFinite, dbl >= 0, dbl < Double(Int64.max), dbl.rounded() == dbl else { return nil }
            return UInt64(dbl)
        }
        let signed = num.int64Value
        guard signed >= 0 else { return nil }
        return UInt64(signed)
    }

    private func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return str
    }

    static var toolDefinitions: [[String: Any]] {
        [
        [
            "name": "perglasses_search",
            "description": "Fast on-device multimodal search across Perglasses approved index roots (fail-closed, zero TCC, returns index_gen_id).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"],
                    "kinds": ["type": "array", "items": ["type": "string"]],
                    "code": ["type": "boolean"],
                    "limit": ["type": "integer"],
                    "include_text": ["type": "boolean"],
                    "max_excerpt_chars": ["type": "integer", "description": "Max characters per segment excerpt (default 1200, cap 4000)."],
                    "per_segment": ["type": "boolean"],
                    "expected_index_gen_id": ["type": "integer", "description": "Optional monotonic index_gen_id freshness guard; returns stale on mismatch."],
                    "roots": ["type": "array", "items": ["type": "string"], "description": "Optional subset of approved roots to narrow search scope."],
                    "ai_folder_id": ["type": "string", "description": "Optional saved AI Folder ID or name to scope results."],
                ],
                "required": ["query"],
            ],
        ],
        [
            "name": "perglasses_research",
            "description": "Multi-hop (<=3 hops) XAG evidence-chain research over Perglasses approved index roots.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "question": ["type": "string"],
                    "code": ["type": "boolean"],
                    "include_code": ["type": "boolean"],
                    "reranker": ["type": "string", "enum": ["none", "minilm", "m3"]],
                    "first_only": ["type": "boolean"],
                    "ai_folder_id": ["type": "string", "description": "Optional saved AI Folder ID or name to scope research."],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                ],
                "required": ["question"],
            ],
        ],
        [
            "name": "perglasses_get_selection",
            "description": "Read-only retrieval of the currently selected (or all visible) search/Deep Search results from Perglasses.app with bounded grounded text (fail-closed root-scoped).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "scope": ["type": "string", "enum": ["selected", "all"], "description": "Return only selected items (default) or all visible results."],
                    "session_id": ["type": "string", "description": "Optional active session ID guard."],
                    "include_text": ["type": "boolean", "description": "Include bounded segment text (default true)."],
                    "max_chars_per_item": ["type": "integer", "description": "Max characters per item (default 4000, cap 8000)."],
                    "max_total_chars": ["type": "integer", "description": "Max total characters across all items (default 32000, cap 64000)."],
                    "expected_index_gen_id": ["type": "integer", "description": "Optional monotonic index_gen_id freshness guard."],
                ],
            ],
        ],
        [
            "name": "perglasses_read_context",
            "description": "Read-only drill-down retrieval of exact segments or page ranges from approved indexed files without re-running fuzzy search.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "items": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "path": ["type": "string"],
                                "segment_ids": ["type": "array", "items": ["type": "integer"]],
                                "page_range": ["type": "array", "items": ["type": "integer"], "minItems": 2, "maxItems": 2],
                            ],
                            "required": ["path"],
                        ],
                    ],
                    "max_chars_per_item": ["type": "integer", "description": "Max characters per item (default 4000, cap 8000)."],
                    "max_total_chars": ["type": "integer", "description": "Max total characters across all passages (default 32000, cap 64000)."],
                    "expected_index_gen_id": ["type": "integer", "description": "Optional monotonic index_gen_id freshness guard."],
                ],
                "required": ["items"],
            ],
        ],
        [
            "name": "os_overview",
            "description": "Inspect macOS lock/secure-input/TCC state, active human grant, and on-screen windows (denylisted apps masked).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
                    "principal_id": ["type": "string"],
                    "run_id": ["type": "string"],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                ],
            ],
        ],
        [
            "name": "app_control",
            "description": "Activate, hide, launch, or quit the human-granted target application.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
                    "principal_id": ["type": "string"],
                    "run_id": ["type": "string"],
                    "idempotency_key": ["type": "string"],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                    "bundle_id": ["type": "string"],
                    "action": ["type": "string", "enum": ["activate", "hide", "launch", "quit"]],
                ],
                "required": ["action"],
            ],
        ],
        [
            "name": "window_manage",
            "description": "Move, resize, tile, minimize, or raise the granted app's focused window (clamped to display visibleFrame).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
                    "principal_id": ["type": "string"],
                    "run_id": ["type": "string"],
                    "idempotency_key": ["type": "string"],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                    "bundle_id": ["type": "string"],
                    "action": ["type": "string", "enum": ["move", "resize", "tile", "minimize", "raise"]],
                    "x": ["type": "number"], "y": ["type": "number"],
                    "width": ["type": "number"], "height": ["type": "number"],
                    "tile": ["type": "string", "enum": ["left", "right", "full"]],
                ],
                "required": ["action"],
            ],
        ],
        [
            "name": "ui_snapshot",
            "description": "Bounded Accessibility tree snapshot of the granted app's focused window (250ms/node, depth 8, 400 nodes, 32KB, AXSecureTextField redacted).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
                    "principal_id": ["type": "string"],
                    "run_id": ["type": "string"],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                    "bundle_id": ["type": "string"],
                ],
            ],
        ],
        [
            "name": "ui_act",
            "description": "UI action bound to snapshot_id + generation. Safe Control: focus | scroll_to_visible. Opt-in Interactive Control: press | set_value (AXSetValue only) | menu_invoke (fuzzy menu path). Irreversible verbs require single-use human confirmation.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
                    "principal_id": ["type": "string"],
                    "run_id": ["type": "string"],
                    "idempotency_key": ["type": "string", "description": "Client-assigned key deduplicating retried mutations via broker receipt reconciliation."],
                    "expected_index_gen_id": ["type": "integer"],
                    "expected_index_scope": ["type": "string", "enum": ["main", "code"]],
                    "bundle_id": ["type": "string"],
                    "snapshot_id": ["type": "string"],
                    "generation": ["type": "integer"],
                    "node_id": ["type": "string"],
                    "action": ["type": "string", "enum": ["focus", "scroll_to_visible", "press", "set_value", "menu_invoke"]],
                    "value": ["type": "string", "description": "Text to set via AXSetValue (never raw keyboard; forbidden on secure fields)."],
                    "menu_path": ["type": "array", "items": ["type": "string"], "description": "Menu path segments for menu_invoke (e.g. [\"File\", \"New Window\"])."],
                    "confirmation_token": ["type": "string", "description": "Single-use approval token minted by Perglasses.app's anti-spoof confirmation sheet."],
                ],
                "required": ["action"],
            ],
        ],
        ]
    }
}

func mcpServer(_ args: Arguments) throws -> Int32 {
    let server = PerglassesMCPServer(
        indexDirectory: args.indexFolder,
        roots: args.positional.map { Arguments.folderURL($0).path },
        excludedFolders: (args.lists["--exclude"] ?? []).map { Arguments.folderURL($0).path },
        codeRoots: (args.lists["--code-root"] ?? []).map { Arguments.folderURL($0).path }
    )
    return server.serve()
}
