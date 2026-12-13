import Darwin
import Foundation

/// Metadata-only audit entry stored at `~/.perglasses/control-audit.jsonl` (0600).
/// Strictly NEVER stores typed text, clipboard contents, or field values.
public struct ControlAuditEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let timestamp: String
    public let operation: String
    public let bundleID: String?
    public let grantID: String?
    public let principalID: String?
    public let runID: String?
    public let idempotencyKey: String?
    public let outcome: String
    public let errorCode: String?

    public init(
        id: String = UUID().uuidString,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        operation: String,
        bundleID: String? = nil,
        grantID: String? = nil,
        principalID: String? = nil,
        runID: String? = nil,
        idempotencyKey: String? = nil,
        outcome: String,
        errorCode: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.operation = operation
        self.bundleID = bundleID
        self.grantID = grantID
        self.principalID = principalID
        self.runID = runID
        self.idempotencyKey = idempotencyKey
        self.outcome = outcome
        self.errorCode = errorCode
    }

    /// Returns a read-only Visor copy whose bearer `grantID` is replaced with a non-secret SHA-256 display fingerprint.
    public func redactedForVisor() -> ControlAuditEntry {
        ControlAuditEntry(
            id: id,
            timestamp: timestamp,
            operation: operation,
            bundleID: bundleID,
            grantID: grantID.map(VisorGrantLease.redactedGrantID),
            principalID: principalID,
            runID: runID,
            idempotencyKey: idempotencyKey,
            outcome: outcome,
            errorCode: errorCode
        )
    }
}

/// Append-only metadata-only audit log with kernel-atomic `O_APPEND` writes and strict `0600` permissions.
public final class ControlAuditLog: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".perglasses", isDirectory: true)
            .appendingPathComponent("control-audit.jsonl")
    }

    public init(fileURL: URL = ControlAuditLog.defaultURL) {
        self.fileURL = fileURL
    }

    public func append(_ entry: ControlAuditEntry) {
        // Persist redacted grant fingerprints ONLY (never write raw bearer `grant_id` capabilities to disk).
        let sanitized = entry.redactedForVisor()
        lock.withLock {
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            guard let data = try? JSONEncoder().encode(sanitized),
                  var line = String(data: data, encoding: .utf8) else { return }
            line.append("\n")
            let bytes = Data(line.utf8)

            // Kernel-atomic cross-process append with 0600 mode at creation time.
            let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { return }
            defer { close(fd) }
            fchmod(fd, S_IRUSR | S_IWUSR)
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var remaining = raw.count
                var offset = 0
                while remaining > 0 {
                    let written = write(fd, base.advanced(by: offset), remaining)
                    if written <= 0 { break }
                    offset += written
                    remaining -= written
                }
            }
        }
    }

    public func recent(limit: Int = 30) -> [ControlAuditEntry] {
        lock.withLock {
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
            let lines = content.split(whereSeparator: \.isNewline).suffix(limit)
            let decoder = JSONDecoder()
            return lines.compactMap { line in
                guard let data = String(line).data(using: .utf8) else { return nil }
                return try? decoder.decode(ControlAuditEntry.self, from: data)
            }.reversed()
        }
    }
}
