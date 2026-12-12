import Foundation

/// Explicit context permissions a `RecipeIR` can declare so lazy resolvers only read what is required.
public enum ContextRequirement: String, Codable, Hashable, CaseIterable, Sendable {
    case readSelection
    case readFinderSelection
    case readClipboard
    case readFrontmostApp
}

/// Errors thrown by lazy `ContextResolver` implementations when handles go stale or encounter concealed content.
public enum ContextError: Error, Equatable, Sendable, LocalizedError {
    case staleHandle(String)
    case concealedContent
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .staleHandle(msg): "Stale context handle: \(msg)"
        case .concealedContent: "Clipboard content is concealed or from a protected vault"
        case let .unavailable(msg): "Context unavailable: \(msg)"
        }
    }
}

/// `<2ms` in-memory Context-by-Reference snapshot captured synchronously when the Spotlight panel opens.
/// Contains ONLY opaque handles and lightweight metadata — ZERO AX tree walks, ZERO AppleEvents, ZERO SQLite
/// queries, and ZERO pasteboard payload reads during capture.
public struct ContextPacket: Equatable, Sendable, Codable {
    public let id: UUID
    public let capturedAt: Date
    public let frontmostBundleID: String?
    public let frontmostAppName: String?
    public let frontmostPID: Int32?
    public let selectionHandle: SelectionHandle?      // opaque token; resolved lazily only when recipe declares .readSelection
    public let finderHandles: FinderSelectionHandle?  // opaque token; resolved lazily only if frontmost == com.apple.finder
    public let clipboardHandle: ClipboardHandle?      // nil if concealed/1Password/Claviger/empty
    public let clipboardConcealed: Bool               // true iff pasteboard was blocked by ClipboardPrivacyFilter
    public let indexGenID: UInt64                     // monotonic generation from IndexStore/Engine

    public struct SelectionHandle: Equatable, Sendable, Codable {
        public let pid: Int32
        public let bundleID: String
        public let capturedAt: Date

        public init(pid: Int32, bundleID: String, capturedAt: Date) {
            self.pid = pid
            self.bundleID = bundleID
            self.capturedAt = capturedAt
        }
    }

    public struct FinderSelectionHandle: Equatable, Sendable, Codable {
        public let pid: Int32
        public let capturedAt: Date

        public init(pid: Int32, capturedAt: Date) {
            self.pid = pid
            self.capturedAt = capturedAt
        }
    }

    public struct ClipboardHandle: Equatable, Sendable, Codable {
        public let changeCount: Int
        public let previewByteCount: Int
        public let kind: String // "text" | "url" | "file" | "image"

        public init(changeCount: Int, previewByteCount: Int, kind: String) {
            self.changeCount = changeCount
            self.previewByteCount = previewByteCount
            self.kind = kind
        }
    }

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        frontmostBundleID: String? = nil,
        frontmostAppName: String? = nil,
        frontmostPID: Int32? = nil,
        selectionHandle: SelectionHandle? = nil,
        finderHandles: FinderSelectionHandle? = nil,
        clipboardHandle: ClipboardHandle? = nil,
        clipboardConcealed: Bool = false,
        indexGenID: UInt64 = 0
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.frontmostBundleID = frontmostBundleID
        self.frontmostAppName = frontmostAppName
        self.frontmostPID = frontmostPID
        self.selectionHandle = selectionHandle
        self.finderHandles = finderHandles
        self.clipboardHandle = clipboardHandle
        self.clipboardConcealed = clipboardConcealed
        self.indexGenID = indexGenID
    }

    /// Pure `<2ms` synchronous builder enforcing `ClipboardPrivacyFilter` before emitting any `ClipboardHandle`.
    /// When concealed/transient/vault pasteboard types or blocked apps are active, `clipboardHandle` is strictly `nil`
    /// and zero payload bytes or metadata are retained.
    public static func capture(
        frontmostBundleID: String?,
        frontmostAppName: String?,
        frontmostPID: Int32?,
        pasteboardTypes: [String],
        pasteboardChangeCount: Int,
        pasteboardKind: String?,
        pasteboardPreviewByteCount: Int,
        indexGenID: UInt64 = 0,
        now: Date = Date()
    ) -> ContextPacket {
        let isConcealed = ClipboardPrivacyFilter.shouldBlock(
            pasteboardTypes: pasteboardTypes,
            frontmostBundleID: frontmostBundleID,
            frontmostAppName: frontmostAppName
        )

        let selHandle: SelectionHandle?
        if let pid = frontmostPID, let bid = frontmostBundleID, !isConcealed {
            selHandle = SelectionHandle(pid: pid, bundleID: bid, capturedAt: now)
        } else {
            selHandle = nil
        }

        let finderHandle: FinderSelectionHandle?
        if let pid = frontmostPID, frontmostBundleID?.lowercased() == "com.apple.finder" {
            finderHandle = FinderSelectionHandle(pid: pid, capturedAt: now)
        } else {
            finderHandle = nil
        }

        let clipHandle: ClipboardHandle?
        if !isConcealed, let kind = pasteboardKind, !kind.isEmpty {
            clipHandle = ClipboardHandle(
                changeCount: pasteboardChangeCount,
                previewByteCount: max(0, pasteboardPreviewByteCount),
                kind: kind
            )
        } else {
            clipHandle = nil
        }

        return ContextPacket(
            capturedAt: now,
            frontmostBundleID: frontmostBundleID,
            frontmostAppName: frontmostAppName,
            frontmostPID: frontmostPID,
            selectionHandle: selHandle,
            finderHandles: finderHandle,
            clipboardHandle: clipHandle,
            clipboardConcealed: isConcealed,
            indexGenID: indexGenID
        )
    }

    /// Human-readable non-secret pill descriptors for the ephemeral System-2 Synthesis card.
    public var pillSummaries: [String] {
        var pills: [String] = []
        if let app = frontmostAppName, !app.isEmpty {
            pills.append(app)
        }
        if selectionHandle != nil {
            pills.append("Selection")
        }
        if finderHandles != nil {
            pills.append("Finder")
        }
        if clipboardConcealed {
            pills.append("Clipboard · Concealed (protected)")
        } else if let clip = clipboardHandle {
            if clip.previewByteCount > 0 {
                pills.append("Clipboard · \(clip.kind) (\(ClipboardItem.formatBytes(Int64(clip.previewByteCount))))")
            } else {
                pills.append("Clipboard · \(clip.kind)")
            }
        }
        return pills
    }
}

/// Lazy gated resolver invoked ONLY during dry-run / execution for context handles declared in `recipe.requiredContext`.
public protocol ContextResolver: Sendable {
    func resolveSelection(_ handle: ContextPacket.SelectionHandle) async throws -> String?
    func resolveFinderPaths(_ handle: ContextPacket.FinderSelectionHandle) async throws -> [String]
    func resolveClipboardText(_ handle: ContextPacket.ClipboardHandle) async throws -> String?
}
