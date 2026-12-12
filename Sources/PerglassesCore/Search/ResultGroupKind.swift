import Foundation

/// How search results are grouped in the panel and filtered in the main window.
/// Screenshots and regular images share the unified `.images` scope so Perglasses exposes six scopes total:
/// All (`nil`), Images, Documents, Video, Audio, and Code.
public enum ResultGroupKind: String, CaseIterable, Identifiable, Sendable {
    case images, documents, video, audio
    /// Code search's results (the code index; a search of it never shows anything else).
    case code

    public var id: Self { self }

    /// The non-code file categories (⌘2 through ⌘5; ⌘1 is All, ⌘6 is Code).
    public static let files: [ResultGroupKind] = [.images, .documents, .video, .audio]

    public init(_ kind: FileKind) {
        switch kind {
        case .screenshot, .image: self = .images
        case .pdf, .doc: self = .documents
        case .video: self = .video
        case .audio: self = .audio
        case .code: self = .code
        }
    }

    /// Parses a scope name or persisted filter key, migrating legacy `"screenshots"` cleanly to `.images`.
    public init?(scopeName: String) {
        switch scopeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "screenshots", "screenshot", "images", "image":
            self = .images
        case "documents", "document":
            self = .documents
        case "video":
            self = .video
        case "audio":
            self = .audio
        case "code":
            self = .code
        default:
            return nil
        }
    }

    public var title: String {
        switch self {
        case .images: "Images"
        case .documents: "Documents"
        case .video: "Video"
        case .audio: "Audio"
        case .code: "Code"
        }
    }

    public var symbol: String {
        switch self {
        case .images: "photo"
        case .documents: "doc.text"
        case .video: "film"
        case .audio: "waveform"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }

    public var kinds: Set<FileKind> {
        switch self {
        case .images: [.screenshot, .image]
        case .documents: [.pdf, .doc]
        case .video: [.video]
        case .audio: [.audio]
        case .code: [.code]
        }
    }

    /// Resolves an optional persisted scope filter (defaulting to `nil` = All, migrating legacy `"screenshots"`).
    public static func resolvedFilter(persistedName: String?, hasCode: Bool) -> ResultGroupKind? {
        guard let persistedName, let parsed = ResultGroupKind(scopeName: persistedName) else { return nil }
        if parsed == .code, !hasCode { return nil }
        return parsed
    }
}
