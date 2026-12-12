import PerglassesControl
import PerglassesCore
import Foundation

/// Thin unified 7-tool Swift MCP server (`Helpers/perglasses mcp`).
///
/// Tools exposed (strictly 7 — zero screen_capture, clipboard, AppleScript, or Shortcuts):
///   1. `perglasses_search`   (in-process PerglassesCore FTS5/hybrid search, root-scoped)
///   2. `perglasses_research` (spawns XAG `ask_round4.py --backend perglasses` on demand, root-scoped)
///   3. `os_overview`     (code-signed XPC -> `perglasses-control`)
///   4. `app_control`     (code-signed XPC -> `perglasses-control`)
///   5. `window_manage`   (code-signed XPC -> `perglasses-control`)
///   6. `ui_snapshot`     (code-signed XPC -> `perglasses-control`)
///   7. `ui_act`          (code-signed XPC -> `perglasses-control`; Safe Control: focus | scroll_to_visible)
final class PerglassesMCPServer: @unchecked Sendable {
    private let indexDirectory: URL
    private let approvedRoots: [String]
    private let excludedFolders: [String]
    private let approvedCodeRoots: [String]
    private var store: IndexStore?
    private var searcher: Searcher?
    private var codeStore: IndexStore?
    private var codeSearcher: Searcher?

    #if os(macOS)
    private let xpcLock = NSLock()
    private var xpcConnection: NSXPCConnection?
    #endif

    init(indexDirectory: URL, roots: [String], excludedFolders: [String] = [], codeRoots: [String] = []) {
        self.indexDirectory = indexDirectory
        // If no explicit CLI roots were passed, inherit Perglasses.app's saved approved folder scope
        // (falling back to the legacy defaults domain if Perglasses.app has not migrated preferences yet).
        let primaryDefaults = UserDefaults(suiteName: "com.perglasses.app.macOS")
        let legacyDefaults = UserDefaults(suiteName: AppPaths.legacyDefaultsSuite)
        let primaryRoots = (primaryDefaults?.stringArray(forKey: "roots") ?? []).filter { !$0.isEmpty }
        let appDefaults = primaryRoots.isEmpty ? (legacyDefaults ?? primaryDefaults) : primaryDefaults
        let savedRoots = (appDefaults?.stringArray(forKey: "roots") ?? []).filter { !$0.isEmpty }
        let savedExcluded = (appDefaults?.stringArray(forKey: "excludedFolders") ?? []).filter { !$0.isEmpty }
        let savedCodeRoots = (appDefaults?.stringArray(forKey: "codeRoots") ?? []).filter { !$0.isEmpty }
        self.approvedRoots = roots.isEmpty ? savedRoots : roots
        self.excludedFolders = excludedFolders.isEmpty ? savedExcluded : excludedFolders
        self.approvedCodeRoots = codeRoots.isEmpty ? savedCodeRoots : codeRoots
    }

    func serve() -> Int32 {
        while let line = readLine() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["jsonrpc"] as? String == "2.0" else {
                writeJSON(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]])
                continue
            }
            guard let id = obj["id"] else { continue } // Notification -> no response
            guard let method = obj["method"] as? String else {
                writeJSON(["jsonrpc": "2.0", "id": id, "error": ["code": -32600, "message": "Missing method"]])
                continue
            }
            let params = obj["params"] as? [String: Any] ?? [:]
            let reply = handle(method: method, id: id, params: params)
            writeJSON(reply)
        }
        #if os(macOS)
        xpcLock.withLock {
            xpcConnection?.invalidate()
            xpcConnection = nil
        }
        #endif
        return 0
    }

    private func handle(method: String, id: Any, params: [String: Any]) -> [String: Any] {
        switch method {
        case "initialize":
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "perglasses", "version": "2.0.0"],
                ],
            ]
        case "ping":
            return ["jsonrpc": "2.0", "id": id, "result": [:]]
        case "tools/list":
            return ["jsonrpc": "2.0", "id": id, "result": ["tools": Self.toolDefinitions]]
        case "tools/call":
            guard let name = params["name"] as? String else {
                return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Missing tool name"]]
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (payload, isError) = callTool(name: name, arguments: args)
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "content": [["type": "text", "text": payload]],
                    "isError": isError,
                ],
            ]
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
    }

    private func callTool(name: String, arguments: [String: Any]) -> (String, Bool) {
        switch name {
        case "perglasses_search":
            return runLocalSearch(arguments)
        case "perglasses_research":
            return runXAGResearch(arguments)
        case "os_overview", "app_control", "window_manage", "ui_snapshot", "ui_act":
            return forwardToControlXPC(tool: name, arguments: arguments)
        default:
            return ("{\"ok\":false,\"error\":\"Unknown tool \(name)\"}", true)
        }
    }

    // MARK: - 1. In-Process PerglassesCore Search (Zero TCC, Root-Scoped)

    private func runLocalSearch(_ args: [String: Any]) -> (String, Bool) {
        guard let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("{\"ok\":false,\"error\":\"query is required\"}", true)
        }
        let code = args["code"] as? Bool ?? false
        let limit = max(1, min((args["limit"] as? NSNumber)?.intValue ?? 15, 50))
        let includeText = args["include_text"] as? Bool ?? true
        let perSegment = args["per_segment"] as? Bool ?? false
        let kinds = (args["kinds"] as? [String]).map { Set($0.compactMap(FileKind.init(rawValue:))) }

        do {
            let activeSearcher: Searcher
            if code {
                if codeSearcher == nil {
                    let cs = try IndexStore(directory: indexDirectory, file: IndexStore.codeFile)
                    codeStore = cs
                    codeSearcher = try Searcher(store: cs, loadVectors: false)
                }
                activeSearcher = codeSearcher!
            } else {
                if searcher == nil {
                    let s = try IndexStore(directory: indexDirectory, file: IndexStore.mainFile)
                    store = s
                    searcher = try Searcher(store: s, loadVectors: false)
                }
                activeSearcher = searcher!
            }

            // Over-fetch before applying root/exclusion filtering so out-of-scope hits never starve valid results.
            let fetchLimit = min(limit * 4, 200)
            let rawHits = try activeSearcher.search(query, queryVector: nil, kinds: kinds, limit: fetchLimit,
                                                    prefixLast: false, perSegment: perSegment)
            let activeRoots = code ? approvedCodeRoots : approvedRoots
            let scopedHits: [SearchHit]
            if activeRoots.isEmpty {
                scopedHits = Array(rawHits.filter { FileManager.default.fileExists(atPath: $0.path) }.prefix(limit))
            } else {
                let scope = FolderSelection.searchScope(folders: activeRoots, skipped: code ? [] : excludedFolders)
                scopedHits = Array(rawHits.filter { scope.includesExistingFile($0.path) }.prefix(limit))
            }
            let texts = includeText ? (try activeSearcher.texts(ofSegments: scopedHits.map(\.segmentID))) : [:]
            let rows = scopedHits.map { hitFields($0, text: includeText ? texts[$0.segmentID] : nil) }
            return (encodeJSON(["ok": true, "query": query, "hits": rows]), false)
        } catch {
            return (encodeJSON(["ok": false, "error": "\(error)"]), true)
        }
    }

    // MARK: - 2. On-Demand XAG Multi-Hop Research (Root-Scoped)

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

    private func runXAGResearch(_ args: [String: Any]) -> (String, Bool) {
        guard let question = args["question"] as? String, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("{\"ok\":false,\"error\":\"question is required\"}", true)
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
        if args["code"] as? Bool == true { argv.append("--code") }
        if args["include_code"] as? Bool == true { argv.append("--include-code") }
        process.arguments = argv

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if process.terminationStatus == 0, !text.isEmpty {
                return (text, false)
            }
            return (encodeJSON(["ok": false, "error": text.isEmpty ? "XAG research failed" : text]), true)
        } catch {
            return (encodeJSON(["ok": false, "error": "\(error)"]), true)
        }
    }

    // MARK: - 3..7. Code-Signed XPC Forwarding -> perglasses-control

    private func forwardToControlXPC(tool: String, arguments: [String: Any]) -> (String, Bool) {
        #if os(macOS)
        let req = ControlRPCRequest(
            tool: tool,
            grant_id: arguments["grant_id"] as? String,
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
        guard let reqData = try? JSONEncoder().encode(req),
              let reqJSON = String(data: reqData, encoding: .utf8) else {
            return ("{\"ok\":false,\"error\":\"encode_failed\"}", true)
        }

        let conn = ensureXPCConnection()
        let sema = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value = "{\"ok\":false,\"error_code\":\"xpc_unavailable\"}"
            func set(_ newValue: String) { lock.withLock { value = newValue } }
            func get() -> String { lock.withLock { value } }
        }
        let box = Box()

        let proxy = conn.remoteObjectProxyWithErrorHandler { [weak self] err in
            let encoded = self?.encodeJSON(["ok": false, "error_code": "xpc_error", "error": err.localizedDescription])
                ?? "{\"ok\":false,\"error_code\":\"xpc_error\"}"
            box.set(encoded)
            sema.signal()
        } as? PerglassesControlXPCProtocol

        proxy?.executeControlJSON(reqJSON) { replyJSON in
            box.set(replyJSON)
            sema.signal()
        }
        if sema.wait(timeout: .now() + .seconds(5)) == .timedOut {
            return ("{\"ok\":false,\"error_code\":\"timeout\"}", true)
        }
        let result = box.get()
        let isErr: Bool
        if let data = result.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let ok = obj["ok"] as? Bool {
                isErr = !ok
            } else {
                isErr = obj["error"] != nil || obj["error_code"] != nil
            }
        } else {
            isErr = true
        }
        return (result, isErr)
        #else
        return ("{\"ok\":false,\"error\":\"macOS only\"}", true)
        #endif
    }

    #if os(macOS)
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
    #endif

    // MARK: - JSON Helpers & 7-Tool Schema

    private func writeJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let line = String(data: data, encoding: .utf8) else { return }
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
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
            "description": "Fast on-device multimodal search across Perglasses approved index roots (no TCC).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"],
                    "kinds": ["type": "array", "items": ["type": "string"]],
                    "code": ["type": "boolean"],
                    "limit": ["type": "integer"],
                    "include_text": ["type": "boolean"],
                    "per_segment": ["type": "boolean"],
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
                ],
                "required": ["question"],
            ],
        ],
        [
            "name": "os_overview",
            "description": "Inspect macOS lock/secure-input/TCC state, active human grant, and on-screen windows (denylisted apps masked).",
            "inputSchema": [
                "type": "object",
                "properties": ["grant_id": ["type": "string"]],
            ],
        ],
        [
            "name": "app_control",
            "description": "Activate, hide, launch, or quit the human-granted target application.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "grant_id": ["type": "string"],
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
        roots: args.positional.map { Arguments.folderURL($0).path }
    )
    return server.serve()
}
