import Foundation

/// Transport abstraction for `perglasses-control` XPC execution & post-timeout receipt reconciliation.
/// Production uses code-signed `NSXPCConnection`; adversarial tests inject controlled timeout/delay mocks.
public protocol ControlTransportProtocol: Sendable {
    func executeControlJSON(_ requestJSON: String) async throws -> String
    func reconcileReceiptJSON(idempotencyKey: String, principalID: String) async throws -> String
}

/// Errors thrown by `ControlTransportProtocol` implementations.
public enum ControlTransportError: Error, Equatable, Sendable {
    case unavailable
    case timeout
    case cancelled
    case xpcFailure(String)
}

/// Async control client providing bounded timeouts, cancellation, `idempotency_key` tracking,
/// and **post-timeout receipt reconciliation** so retried calls NEVER double-execute GUI/file mutations.
public final class ReconcilingControlClient: @unchecked Sendable {
    private let transport: ControlTransportProtocol
    public let timeoutSeconds: Double
    public let reconcileAttempts: Int
    public let reconcileDelaySeconds: Double

    private let lock = NSLock()
    /// Tracks mutating idempotency keys that previously timed out locally so retries reconcile first.
    private var uncertainKeys: Set<String> = []

    public init(
        transport: ControlTransportProtocol,
        timeoutSeconds: Double = 5.0,
        reconcileAttempts: Int = 3,
        reconcileDelaySeconds: Double = 0.05
    ) {
        self.transport = transport
        self.timeoutSeconds = max(0.05, timeoutSeconds)
        self.reconcileAttempts = max(1, reconcileAttempts)
        self.reconcileDelaySeconds = max(0.005, reconcileDelaySeconds)
    }

    /// Dispatches a `ControlRPCRequest` with cancellation, timeout, and post-timeout receipt reconciliation.
    public func execute(_ request: ControlRPCRequest) async -> (replyJSON: String, isError: Bool) {
        let principalID = (request.principal_id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? ControlGrant.defaultPrincipalID
        let isMutating = request.tool != "os_overview" && request.tool != "ui_snapshot"
        let idempotencyKey: String?
        if let provided = request.idempotency_key?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
            idempotencyKey = provided
        } else if isMutating {
            idempotencyKey = UUID().uuidString
        } else {
            idempotencyKey = nil
        }

        let normalizedReq = ControlRPCRequest(
            tool: request.tool,
            grant_id: request.grant_id,
            principal_id: principalID,
            run_id: request.run_id,
            idempotency_key: idempotencyKey,
            expected_index_gen_id: request.expected_index_gen_id,
            bundle_id: request.bundle_id,
            action: request.action,
            snapshot_id: request.snapshot_id,
            generation: request.generation,
            node_id: request.node_id,
            value: request.value,
            menu_path: request.menu_path,
            confirmation_token: request.confirmation_token,
            x: request.x,
            y: request.y,
            width: request.width,
            height: request.height,
            tile: request.tile,
            perglasses_pid: request.perglasses_pid
        )

        // If this idempotency key previously timed out locally, reconcile BEFORE re-dispatching.
        if let key = idempotencyKey {
            let composite = "\(principalID)::\(key)"
            let wasUncertain = lock.withLock { uncertainKeys.contains(composite) }
            if wasUncertain, let reconciled = await reconcileOnce(idempotencyKey: key, principalID: principalID) {
                if reconciled.status == "completed", let reply = reconciled.reply_json {
                    _ = lock.withLock { uncertainKeys.remove(composite) }
                    return (reply, Self.isErrorJSON(reply))
                }
                if reconciled.status == "in_flight" {
                    let payload = Self.encodeJSON([
                        "ok": false,
                        "error_code": ControlErrorCode.inFlight.rawValue,
                        "idempotency_key": key,
                        "reconciled": true,
                    ])
                    return (payload, true)
                }
            }
        }

        guard let reqData = try? JSONEncoder().encode(normalizedReq),
              let reqJSON = String(data: reqData, encoding: .utf8) else {
            return ("{\"ok\":false,\"error\":\"encode_failed\"}", true)
        }

        do {
            let reply = try await executeWithTimeout(reqJSON)
            if let key = idempotencyKey {
                _ = lock.withLock { uncertainKeys.remove("\(principalID)::\(key)") }
            }
            return (reply, Self.isErrorJSON(reply))
        } catch is CancellationError {
            return (Self.encodeJSON(["ok": false, "error_code": "cancelled"]), true)
        } catch ControlTransportError.cancelled {
            return (Self.encodeJSON(["ok": false, "error_code": "cancelled"]), true)
        } catch ControlTransportError.timeout {
            if let key = idempotencyKey {
                _ = lock.withLock { uncertainKeys.insert("\(principalID)::\(key)") }
                return await reconcileAfterTimeout(idempotencyKey: key, principalID: principalID)
            }
            return (Self.encodeJSON(["ok": false, "error_code": ControlErrorCode.timeout.rawValue]), true)
        } catch let ControlTransportError.xpcFailure(detail) {
            return (Self.encodeJSON(["ok": false, "error_code": "xpc_error", "error": detail]), true)
        } catch {
            return (Self.encodeJSON(["ok": false, "error_code": "xpc_error", "error": error.localizedDescription]), true)
        }
    }

    /// Races `transport.executeControlJSON` against a hard timeout WITHOUT waiting for a hung XPC callback
    /// to finish (unlike structured `TaskGroup`, which blocks until every child task terminates).
    private func executeWithTimeout(_ reqJSON: String) async throws -> String {
        let transport = self.transport
        let timeoutNs = UInt64(timeoutSeconds * 1_000_000_000)

        final class RaceState: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<String, Error>?
            private var resolved: Result<String, Error>?
            private var timerTask: Task<Void, Never>?

            func install(_ cont: CheckedContinuation<String, Error>) {
                var immediate: Result<String, Error>?
                lock.withLock {
                    if let resolved {
                        immediate = resolved
                    } else {
                        continuation = cont
                    }
                }
                if let immediate { cont.resume(with: immediate) }
            }

            func setTimer(_ task: Task<Void, Never>) {
                lock.withLock { timerTask = task }
            }

            func finish(_ result: Result<String, Error>) {
                var cont: CheckedContinuation<String, Error>?
                var timer: Task<Void, Never>?
                lock.withLock {
                    guard resolved == nil else { return }
                    resolved = result
                    cont = continuation
                    continuation = nil
                    timer = timerTask
                    timerTask = nil
                }
                timer?.cancel()
                cont?.resume(with: result)
            }
        }

        let state = RaceState()
        let workTask = Task.detached(priority: .userInitiated) {
            do {
                let reply = try await transport.executeControlJSON(reqJSON)
                state.finish(.success(reply))
            } catch {
                state.finish(.failure(error))
            }
        }
        let timerTask = Task.detached(priority: .userInitiated) {
            do {
                try await Task.sleep(nanoseconds: timeoutNs)
                state.finish(.failure(ControlTransportError.timeout))
            } catch {
                // Timer cancelled because work or caller finished first
            }
        }
        state.setTimer(timerTask)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                state.install(cont)
            }
        } onCancel: {
            workTask.cancel()
            timerTask.cancel()
            state.finish(.failure(ControlTransportError.cancelled))
        }
    }

    private func reconcileAfterTimeout(idempotencyKey: String, principalID: String) async -> (String, Bool) {
        let composite = "\(principalID)::\(idempotencyKey)"
        var lastStatus = "not_found"

        for attempt in 0..<reconcileAttempts {
            if Task.isCancelled {
                return (Self.encodeJSON(["ok": false, "error_code": "cancelled", "idempotency_key": idempotencyKey]), true)
            }
            if let rec = await reconcileOnce(idempotencyKey: idempotencyKey, principalID: principalID) {
                lastStatus = rec.status
                if rec.status == "completed", let reply = rec.reply_json {
                    _ = lock.withLock { uncertainKeys.remove(composite) }
                    return (reply, Self.isErrorJSON(reply))
                }
            }
            if attempt + 1 < reconcileAttempts {
                try? await Task.sleep(nanoseconds: UInt64(reconcileDelaySeconds * 1_000_000_000))
            }
        }

        if lastStatus == "in_flight" {
            let payload = Self.encodeJSON([
                "ok": false,
                "error_code": ControlErrorCode.inFlight.rawValue,
                "idempotency_key": idempotencyKey,
                "reconciled": true,
            ])
            return (payload, true)
        }
        let payload = Self.encodeJSON([
            "ok": false,
            "error_code": ControlErrorCode.timeout.rawValue,
            "idempotency_key": idempotencyKey,
            "reconciled": true,
        ])
        return (payload, true)
    }

    private func reconcileOnce(idempotencyKey: String, principalID: String) async -> ControlReceiptReconciliation? {
        guard let raw = try? await transport.reconcileReceiptJSON(idempotencyKey: idempotencyKey, principalID: principalID),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ControlReceiptReconciliation.self, from: data) else {
            return nil
        }
        return decoded
    }

    public static func isErrorJSON(_ raw: String) -> Bool {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return true
        }
        if let ok = obj["ok"] as? Bool { return !ok }
        return obj["error"] != nil || obj["error_code"] != nil
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false}"
        }
        return str
    }
}

/// Thread-safe, multiplexed async JSON-RPC 2.0 request router supporting concurrent in-flight tool calls
/// and explicit request cancellation (`$/cancelRequest` and `notifications/cancelled`).
public final class MultiplexedJSONRPCServer: @unchecked Sendable {
    /// Raw JSON request payload passed to the async handler.
    public struct Request: Sendable {
        public let idJSON: String
        public let method: String
        public let paramsJSON: String

        public init(idJSON: String, method: String, paramsJSON: String) {
            self.idJSON = idJSON
            self.method = method
            self.paramsJSON = paramsJSON
        }
    }

    public typealias RequestHandler = @Sendable (Request) async -> String
    public typealias LineWriter = @Sendable (String) -> Void

    private let handler: RequestHandler
    private let writer: LineWriter
    private let writeLock = NSLock()
    private let taskLock = NSLock()
    private var inFlightTasks: [String: Task<Void, Never>] = [:]
    private var cancelledIDs: Set<String> = []
    private var activeCount: Int = 0
    private var drainContinuations: [CheckedContinuation<Void, Never>] = []

    public init(handler: @escaping RequestHandler, writer: @escaping LineWriter) {
        self.handler = handler
        self.writer = writer
    }

    /// Processes a single JSON-RPC 2.0 line without blocking subsequent lines.
    public func ingestLine(_ rawLine: String) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["jsonrpc"] as? String == "2.0" else {
            writeRaw("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}")
            return
        }

        let method = obj["method"] as? String
        // Handle cancellation notifications (`$/cancelRequest` or MCP `notifications/cancelled`).
        if method == "$/cancelRequest" || method == "notifications/cancelled" {
            if let params = obj["params"] as? [String: Any] {
                let targetID = params["id"] ?? params["requestId"]
                if let targetID, let idKey = Self.canonicalIDJSON(targetID) {
                    cancelRequest(idJSON: idKey)
                }
            }
            return
        }

        // Notification (no `id`) -> no response required.
        guard let rawID = obj["id"], let idJSON = Self.canonicalIDJSON(rawID) else {
            return
        }
        guard let method else {
            writeRaw("{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"error\":{\"code\":-32600,\"message\":\"Missing method\"}}")
            return
        }
        let paramsObj = obj["params"] ?? [String: Any]()
        let paramsJSON: String
        if let pData = try? JSONSerialization.data(withJSONObject: paramsObj),
           let pStr = String(data: pData, encoding: .utf8) {
            paramsJSON = pStr
        } else {
            paramsJSON = "{}"
        }

        let req = Request(idJSON: idJSON, method: method, paramsJSON: paramsJSON)
        let task = Task { [weak self] in
            guard let self else { return }
            let replyJSON = await self.handler(req)
            let wasCancelled = self.finishTask(idJSON: idJSON)
            if wasCancelled || Task.isCancelled {
                self.writeRaw("{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"error\":{\"code\":-32800,\"message\":\"Request cancelled\"}}")
            } else {
                self.writeRaw(replyJSON)
            }
        }

        taskLock.withLock {
            if cancelledIDs.remove(idJSON) != nil {
                activeCount += 1
                inFlightTasks[idJSON] = task
                task.cancel()
            } else {
                activeCount += 1
                inFlightTasks[idJSON] = task
            }
        }
    }

    /// Cancels an in-flight JSON-RPC request by its canonical JSON ID representation.
    public func cancelRequest(idJSON: String) {
        let task: Task<Void, Never>? = taskLock.withLock {
            cancelledIDs.insert(idJSON)
            return inFlightTasks[idJSON]
        }
        task?.cancel()
    }

    /// Waits until all dispatched concurrent tasks have completed (called on stdin EOF).
    public func waitForAll() async {
        let shouldWait: Bool = taskLock.withLock { activeCount > 0 }
        guard shouldWait else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumeNow = false
            taskLock.withLock {
                if activeCount == 0 {
                    resumeNow = true
                } else {
                    drainContinuations.append(continuation)
                }
            }
            if resumeNow { continuation.resume() }
        }
    }

    /// Runs a blocking line source (e.g., `readLine()` on stdin) while dispatching every request concurrently.
    public func serveLines(_ nextLine: @escaping @Sendable () -> String?) async {
        let stream = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = nextLine() {
                    continuation.yield(line)
                }
                continuation.finish()
            }
        }
        for await line in stream {
            ingestLine(line)
        }
        await waitForAll()
    }

    /// Canonical JSON encoding for a JSON-RPC `id` (string, number, or null).
    public static func canonicalIDJSON(_ rawID: Any) -> String? {
        if rawID is NSNull { return "null" }
        if let str = rawID as? String {
            guard let data = try? JSONSerialization.data(withJSONObject: [str]),
                  let arr = String(data: data, encoding: .utf8),
                  arr.count >= 2 else { return nil }
            return String(arr.dropFirst().dropLast())
        }
        if let num = rawID as? NSNumber {
            guard let data = try? JSONSerialization.data(withJSONObject: [num]),
                  let arr = String(data: data, encoding: .utf8),
                  arr.count >= 2 else { return nil }
            return String(arr.dropFirst().dropLast())
        }
        return nil
    }

    /// Helper for building a JSON-RPC 2.0 success response line with a raw JSON `id` token.
    public static func responseJSON(idJSON: String, result: Any) -> String {
        guard let resultData = try? JSONSerialization.data(withJSONObject: result),
              let resultStr = String(data: resultData, encoding: .utf8) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"error\":{\"code\":-32603,\"message\":\"Internal encode error\"}}"
        }
        return "{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"result\":\(resultStr)}"
    }

    /// Helper for building a JSON-RPC 2.0 error response line with a raw JSON `id` token.
    public static func errorJSON(idJSON: String, code: Int, message: String) -> String {
        guard let errData = try? JSONSerialization.data(withJSONObject: ["code": code, "message": message]),
              let errStr = String(data: errData, encoding: .utf8) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"error\":{\"code\":\(code),\"message\":\"Error\"}}"
        }
        return "{\"jsonrpc\":\"2.0\",\"id\":\(idJSON),\"error\":\(errStr)}"
    }

    private func finishTask(idJSON: String) -> Bool {
        var continuationsToResume: [CheckedContinuation<Void, Never>] = []
        let wasCancelled: Bool = taskLock.withLock {
            inFlightTasks.removeValue(forKey: idJSON)
            let cancelled = cancelledIDs.remove(idJSON) != nil
            activeCount = max(0, activeCount - 1)
            if activeCount == 0 && !drainContinuations.isEmpty {
                continuationsToResume = drainContinuations
                drainContinuations.removeAll()
            }
            return cancelled
        }
        for c in continuationsToResume { c.resume() }
        return wasCancelled
    }

    private func writeRaw(_ line: String) {
        writeLock.withLock { writer(line) }
    }
}
