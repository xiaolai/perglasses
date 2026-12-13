import CryptoKit
import Darwin
import Foundation

// Bind BSD `flock(2)` directly because Swift's `Darwin.flock` resolves to `struct flock`.
@_silgen_name("flock")
private func bsdFlock(_ fd: Int32, _ operation: Int32) -> Int32

/// Lifecycle state of an agent-staged workflow/recovery proposal.
/// External principals may ONLY stage `.pending` proposals; transitions to `.approved`, `.promoted`,
/// or `.rejected` are performed exclusively by native human actions inside `Perglasses.app`.
public enum ProposalStatus: String, Codable, Equatable, Sendable {
    case pending
    case approved
    case promoted
    case rejected
}

/// Errors thrown when staging or validating an untrusted agent proposal.
public enum ProposalValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyTitle
    case emptySteps
    case disallowedStepKind(String)
    case unsafePath(String)
    case invalidPrincipal(String)
    case proposalNotFound(String)
    case lockFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .emptyTitle:
            "Proposal title must not be empty"
        case .emptySteps:
            "Proposal must contain at least one step"
        case let .disallowedStepKind(kind):
            "Step kind '\(kind)' is forbidden in external proposals (only safe T0/T1 declarative steps may be proposed)"
        case let .unsafePath(path):
            "Unsafe path '\(path)' in proposal step"
        case let .invalidPrincipal(pid):
            "Invalid principal identifier '\(pid)'"
        case let .proposalNotFound(id):
            "Proposal '\(id)' not found"
        case let .lockFailed(code):
            "Failed to acquire proposal store lock (errno \(code))"
        }
    }
}

/// Declarative, untrusted step DTO accepted over MCP `sovereign/propose` without importing `PerglassesLauncher`.
/// Strictly restricted to T0/T1 declarative primitives — NEVER permits `runSignedScript`, shells, or `brokerControlAction`.
public struct ProposedStepPayload: Codable, Equatable, Sendable {
    public static let allowedStepKinds: Set<String> = [
        "paste_text",
        "open_path_or_app",
        "open_url",
        "move_or_rename_file",
        "window_action",
        "dictionary_lookup",
        "search_index",
        "transform_text",
        "notify",
    ]

    public let kind: String
    public let template: String?
    public let autoPaste: Bool?
    public let path: String?
    public let revealInFinder: Bool?
    public let source: String?
    public let destination: String?
    public let createParents: Bool?
    public let windowAction: String?
    public let query: String?
    public let fileKind: String?
    public let mode: String?
    public let input: String?
    public let title: String?
    public let body: String?

    public init(
        kind: String,
        template: String? = nil,
        autoPaste: Bool? = nil,
        path: String? = nil,
        revealInFinder: Bool? = nil,
        source: String? = nil,
        destination: String? = nil,
        createParents: Bool? = nil,
        windowAction: String? = nil,
        query: String? = nil,
        fileKind: String? = nil,
        mode: String? = nil,
        input: String? = nil,
        title: String? = nil,
        body: String? = nil
    ) {
        self.kind = kind
        self.template = template
        self.autoPaste = autoPaste
        self.path = path
        self.revealInFinder = revealInFinder
        self.source = source
        self.destination = destination
        self.createParents = createParents
        self.windowAction = windowAction
        self.query = query
        self.fileKind = fileKind
        self.mode = mode
        self.input = input
        self.title = title
        self.body = body
    }

    public func validateUntrusted() throws {
        let normalizedKind = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.allowedStepKinds.contains(normalizedKind) else {
            throw ProposalValidationError.disallowedStepKind(kind)
        }
        for candidatePath in [path, source, destination].compactMap({ $0 }) {
            if candidatePath.contains("\0") || candidatePath.split(separator: "/").contains("..") {
                throw ProposalValidationError.unsafePath(candidatePath)
            }
        }
    }
}

/// An untrusted workflow/recovery proposal staged by an external principal (e.g. `agent:codex@legiod`)
/// awaiting native human inspection, dry-run preview, SHA-256 approval, and `⌘P` promotion in `Perglasses.app`.
public struct StagedProposal: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let principalID: String
    public let runID: String
    public let title: String
    public let rationale: String
    public let suggestedKeyword: String?
    public let suggestedHotkey: String?
    public let steps: [ProposedStepPayload]
    public var status: ProposalStatus
    public let createdAt: String
    public let proposalDigest: String
    public let indexGenID: UInt64?

    public init(
        id: String = "prop-\(UUID().uuidString.prefix(8).lowercased())",
        principalID: String,
        runID: String = ControlGrant.defaultRunID,
        title: String,
        rationale: String = "",
        suggestedKeyword: String? = nil,
        suggestedHotkey: String? = nil,
        steps: [ProposedStepPayload],
        status: ProposalStatus = .pending,
        createdAt: String = ISO8601DateFormatter().string(from: Date()),
        indexGenID: UInt64? = nil
    ) {
        self.id = id
        self.principalID = principalID
        self.runID = runID
        self.title = title
        self.rationale = rationale
        self.suggestedKeyword = suggestedKeyword
        self.suggestedHotkey = suggestedHotkey
        self.steps = steps
        self.status = status
        self.createdAt = createdAt
        self.indexGenID = indexGenID
        self.proposalDigest = Self.computeDigest(
            principalID: principalID,
            title: title,
            suggestedKeyword: suggestedKeyword,
            suggestedHotkey: suggestedHotkey,
            steps: steps
        )
    }

    public static func computeDigest(
        principalID: String,
        title: String,
        suggestedKeyword: String?,
        suggestedHotkey: String?,
        steps: [ProposedStepPayload]
    ) -> String {
        struct DigestPayload: Encodable {
            let principalID: String
            let title: String
            let suggestedKeyword: String?
            let suggestedHotkey: String?
            let steps: [ProposedStepPayload]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(DigestPayload(
            principalID: principalID,
            title: title,
            suggestedKeyword: suggestedKeyword,
            suggestedHotkey: suggestedHotkey,
            steps: steps
        ))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Device-local `0600` store for untrusted agent proposals (`~/.perglasses/staged-proposals.json`).
/// Strictly local-only (never synced) and strictly untrusted (never approves or executes recipes).
public final class ProposalStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()
    private let maxProposals = 100

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".perglasses", isDirectory: true)
            .appendingPathComponent("staged-proposals.json")
    }

    public init(fileURL: URL = ProposalStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Stages a new untrusted proposal strictly in `.pending` state after validating step allowlist & path safety.
    /// External callers can NEVER forge `.approved` or `.promoted` status.
    @discardableResult
    public func stage(_ incoming: StagedProposal) throws -> StagedProposal {
        let trimmedPrincipal = incoming.principalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrincipal.isEmpty else {
            throw ProposalValidationError.invalidPrincipal(incoming.principalID)
        }
        let trimmedTitle = incoming.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw ProposalValidationError.emptyTitle
        }
        guard !incoming.steps.isEmpty else {
            throw ProposalValidationError.emptySteps
        }
        for step in incoming.steps {
            try step.validateUntrusted()
        }

        // Force `.pending` status regardless of what the untrusted caller passed!
        let sanitized = StagedProposal(
            id: incoming.id,
            principalID: trimmedPrincipal,
            runID: incoming.runID,
            title: trimmedTitle,
            rationale: incoming.rationale,
            suggestedKeyword: incoming.suggestedKeyword,
            suggestedHotkey: incoming.suggestedHotkey,
            steps: incoming.steps,
            status: .pending,
            createdAt: incoming.createdAt,
            indexGenID: incoming.indexGenID
        )

        try lock.withLock {
            try withFileLock(exclusive: true) {
                var list = loadLocked()
                list.removeAll { $0.id == sanitized.id }
                list.insert(sanitized, at: 0)
                if list.count > maxProposals {
                    list = Array(list.prefix(maxProposals))
                }
                try persistLocked(list)
            }
        }
        return sanitized
    }

    public func all() -> [StagedProposal] {
        lock.withLock {
            (try? withFileLock(exclusive: false) { loadLocked() }) ?? loadLocked()
        }
    }

    public func pending() -> [StagedProposal] {
        all().filter { $0.status == .pending }
    }

    /// Updates a proposal's status (invoked exclusively by native human actions in `Perglasses.app`).
    @discardableResult
    public func updateStatus(id: String, to newStatus: ProposalStatus) throws -> StagedProposal {
        try lock.withLock {
            try withFileLock(exclusive: true) {
                var list = loadLocked()
                guard let idx = list.firstIndex(where: { $0.id == id }) else {
                    throw ProposalValidationError.proposalNotFound(id)
                }
                list[idx].status = newStatus
                let updated = list[idx]
                try persistLocked(list)
                return updated
            }
        }
    }

    public func remove(id: String) throws {
        try lock.withLock {
            try withFileLock(exclusive: true) {
                var list = loadLocked()
                list.removeAll { $0.id == id }
                try persistLocked(list)
            }
        }
    }

    /// Cross-process advisory POSIX file lock (`flock`) on sibling `*.lock` (`0600`) serializing
    /// concurrent reads/writes between `Perglasses.app`, `Helpers/perglasses mcp`, and CLI invocations.
    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let lockURL = dir.appendingPathComponent(fileURL.lastPathComponent + ".lock")
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw ProposalValidationError.lockFailed(errno)
        }
        defer {
            _ = bsdFlock(fd, LOCK_UN)
            Darwin.close(fd)
        }
        _ = Darwin.fchmod(fd, 0o600)
        let op = exclusive ? LOCK_EX : LOCK_SH
        while bsdFlock(fd, op) != 0 {
            if errno == EINTR { continue }
            throw ProposalValidationError.lockFailed(errno)
        }
        return try body()
    }

    private func loadLocked() -> [StagedProposal] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([StagedProposal].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistLocked(_ list: [StagedProposal]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(list)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
