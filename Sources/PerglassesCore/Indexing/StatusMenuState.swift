import Foundation

/// Indexing activity snapshot decoupled from AppKit/Engine for pure menu-bar status resolution.
public enum MenuIndexingActivity: Sendable, Equatable {
    case starting
    case idle
    case syncing
    case indexing(done: Int, total: Int)
    case finishing(done: Int, total: Int, files: Int)
    case failed(String)
}

/// Model download snapshot decoupled from `ModelDownload` for pure menu-bar status resolution.
public enum MenuDownloadState: Sendable, Equatable {
    case ready
    case downloading(fraction: Double, detail: String?)
    case verifying(detail: String?)
    case retrying
    case failed(String)
    case needed
}

/// All inputs required to resolve the menu-bar `MenuStatusView` presentation.
public struct StatusMenuInput: Sendable, Equatable {
    public let hasFolders: Bool
    public let activity: MenuIndexingActivity
    public let sustainedIndexingPercent: Int?
    public let sustainedCodeIndexingPercent: Int?
    public let debugSustainedIndexingActive: Bool
    public let debugSustainedCounts: (done: Int, total: Int)?
    public let codeIndexing: (done: Int, total: Int)?
    public let searchableCount: Int
    public let paused: Bool
    public let pendingCount: Int
    public let unfinishedCount: Int
    public let waitingFor: String?
    public let heldUntilText: String?
    public let download: MenuDownloadState
    public let folderNames: [String]
    public let issueFolderNames: [String]

    public init(
        hasFolders: Bool,
        activity: MenuIndexingActivity,
        sustainedIndexingPercent: Int? = nil,
        sustainedCodeIndexingPercent: Int? = nil,
        debugSustainedIndexingActive: Bool = false,
        debugSustainedCounts: (done: Int, total: Int)? = nil,
        codeIndexing: (done: Int, total: Int)? = nil,
        searchableCount: Int = 0,
        paused: Bool = false,
        pendingCount: Int = 0,
        unfinishedCount: Int = 0,
        waitingFor: String? = nil,
        heldUntilText: String? = nil,
        download: MenuDownloadState = .ready,
        folderNames: [String] = [],
        issueFolderNames: [String] = []
    ) {
        self.hasFolders = hasFolders
        self.activity = activity
        self.sustainedIndexingPercent = sustainedIndexingPercent
        self.sustainedCodeIndexingPercent = sustainedCodeIndexingPercent
        self.debugSustainedIndexingActive = debugSustainedIndexingActive
        self.debugSustainedCounts = debugSustainedCounts
        self.codeIndexing = codeIndexing
        self.searchableCount = max(0, searchableCount)
        self.paused = paused
        self.pendingCount = max(0, pendingCount)
        self.unfinishedCount = max(0, unfinishedCount)
        self.waitingFor = waitingFor
        self.heldUntilText = heldUntilText
        self.download = download
        self.folderNames = folderNames
        self.issueFolderNames = issueFolderNames
    }

    public static func == (lhs: StatusMenuInput, rhs: StatusMenuInput) -> Bool {
        lhs.hasFolders == rhs.hasFolders
            && lhs.activity == rhs.activity
            && lhs.sustainedIndexingPercent == rhs.sustainedIndexingPercent
            && lhs.sustainedCodeIndexingPercent == rhs.sustainedCodeIndexingPercent
            && lhs.debugSustainedIndexingActive == rhs.debugSustainedIndexingActive
            && lhs.debugSustainedCounts?.done == rhs.debugSustainedCounts?.done
            && lhs.debugSustainedCounts?.total == rhs.debugSustainedCounts?.total
            && lhs.codeIndexing?.done == rhs.codeIndexing?.done
            && lhs.codeIndexing?.total == rhs.codeIndexing?.total
            && lhs.searchableCount == rhs.searchableCount
            && lhs.paused == rhs.paused
            && lhs.pendingCount == rhs.pendingCount
            && lhs.unfinishedCount == rhs.unfinishedCount
            && lhs.waitingFor == rhs.waitingFor
            && lhs.heldUntilText == rhs.heldUntilText
            && lhs.download == rhs.download
            && lhs.folderNames == rhs.folderNames
            && lhs.issueFolderNames == rhs.issueFolderNames
    }
}

/// Localization hooks for `StatusMenuPresentation` so `PerglassesCore` stays pure and testable
/// while `PerglassesApp` supplies `L10n.tr` / `L10n.fmt` literals scanned by `verify-i18n.py`.
public struct StatusMenuStrings: Sendable {
    public let noFoldersTitle: @Sendable () -> String
    public let noFoldersDetail: @Sendable () -> String
    public let startingTitle: @Sendable () -> String
    public let upToDateTitle: @Sendable () -> String
    public let indexingPausedTitle: @Sendable () -> String
    public let indexingPercentTitle: @Sendable (Int) -> String
    public let indexingCodePercentTitle: @Sendable (Int) -> String
    public let filesProgressSubtitle: @Sendable (String, String) -> String
    public let oneItemIndexed: @Sendable () -> String
    public let itemsIndexed: @Sendable (String) -> String
    public let oneFileWaiting: @Sendable () -> String
    public let filesWaiting: @Sendable (String) -> String
    public let indexingFrom: @Sendable (String) -> String
    public let downloadingModelPercent: @Sendable (Int) -> String
    public let checkingModelDownload: @Sendable () -> String
    public let waitingForNetwork: @Sendable () -> String
    public let modelDownloadStopped: @Sendable () -> String
    public let modelNotDownloadedYet: @Sendable () -> String
    public let folderOverflow: @Sendable (String, Int) -> String

    public init(
        noFoldersTitle: @escaping @Sendable () -> String,
        noFoldersDetail: @escaping @Sendable () -> String,
        startingTitle: @escaping @Sendable () -> String,
        upToDateTitle: @escaping @Sendable () -> String,
        indexingPausedTitle: @escaping @Sendable () -> String,
        indexingPercentTitle: @escaping @Sendable (Int) -> String,
        indexingCodePercentTitle: @escaping @Sendable (Int) -> String,
        filesProgressSubtitle: @escaping @Sendable (String, String) -> String,
        oneItemIndexed: @escaping @Sendable () -> String,
        itemsIndexed: @escaping @Sendable (String) -> String,
        oneFileWaiting: @escaping @Sendable () -> String,
        filesWaiting: @escaping @Sendable (String) -> String,
        indexingFrom: @escaping @Sendable (String) -> String,
        downloadingModelPercent: @escaping @Sendable (Int) -> String,
        checkingModelDownload: @escaping @Sendable () -> String,
        waitingForNetwork: @escaping @Sendable () -> String,
        modelDownloadStopped: @escaping @Sendable () -> String,
        modelNotDownloadedYet: @escaping @Sendable () -> String,
        folderOverflow: @escaping @Sendable (String, Int) -> String
    ) {
        self.noFoldersTitle = noFoldersTitle
        self.noFoldersDetail = noFoldersDetail
        self.startingTitle = startingTitle
        self.upToDateTitle = upToDateTitle
        self.indexingPausedTitle = indexingPausedTitle
        self.indexingPercentTitle = indexingPercentTitle
        self.indexingCodePercentTitle = indexingCodePercentTitle
        self.filesProgressSubtitle = filesProgressSubtitle
        self.oneItemIndexed = oneItemIndexed
        self.itemsIndexed = itemsIndexed
        self.oneFileWaiting = oneFileWaiting
        self.filesWaiting = filesWaiting
        self.indexingFrom = indexingFrom
        self.downloadingModelPercent = downloadingModelPercent
        self.checkingModelDownload = checkingModelDownload
        self.waitingForNetwork = waitingForNetwork
        self.modelDownloadStopped = modelDownloadStopped
        self.modelNotDownloadedYet = modelNotDownloadedYet
        self.folderOverflow = folderOverflow
    }

    public static let english = StatusMenuStrings(
        noFoldersTitle: { "No folders chosen yet" },
        noFoldersDetail: { "Pick the folders it should search." },
        startingTitle: { "Starting…" },
        upToDateTitle: { "Up to Date" },
        indexingPausedTitle: { "Indexing Paused" },
        indexingPercentTitle: { "Indexing \($0)%" },
        indexingCodePercentTitle: { "Indexing Code \($0)%" },
        filesProgressSubtitle: { "\($0) of \($1) files" },
        oneItemIndexed: { "1 item indexed" },
        itemsIndexed: { "\($0) items indexed" },
        oneFileWaiting: { "1 file waiting" },
        filesWaiting: { "\($0) files waiting" },
        indexingFrom: { "indexing from \($0)" },
        downloadingModelPercent: { "Downloading the model · \($0)%" },
        checkingModelDownload: { "Checking the model download…" },
        waitingForNetwork: { "Model download: waiting for the network" },
        modelDownloadStopped: { "⚠︎ The model download stopped" },
        modelNotDownloadedYet: { "The model isn't downloaded yet" },
        folderOverflow: { "\($0) +\($1)" }
    )
}

/// Resolved presentation state for the menu bar status header.
public struct StatusMenuPresentation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case noFolders
        case starting
        case failed
        case downloading
        case downloadNotice
        case activeIndexing
        case paused
        case upToDate
    }

    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let folderLine: String?
    /// Strictly `0.01...0.99` during sustained indexing (or `0...1` during model download); `nil` otherwise.
    public let progress: Double?

    public init(
        kind: Kind,
        title: String,
        subtitle: String? = nil,
        folderLine: String? = nil,
        progress: Double? = nil
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.folderLine = folderLine
        self.progress = progress
    }

    /// Formats watched folder names into a concise single-line summary (e.g. `Desktop, Documents, Downloads +3`).
    public static func formatFolderScope(
        _ names: [String],
        issueNames: [String] = [],
        maxVisible: Int = 3,
        overflowFormat: (String, Int) -> String = { "\($0) +\($1)" }
    ) -> String? {
        guard !names.isEmpty else { return nil }
        let limit = max(1, maxVisible)
        let prioritized: [String]
        if issueNames.isEmpty {
            prioritized = names
        } else {
            let issueSet = Set(issueNames)
            prioritized = names.filter { issueSet.contains($0) } + names.filter { !issueSet.contains($0) }
        }
        if prioritized.count <= limit {
            return prioritized.joined(separator: ", ")
        }
        let visible = prioritized.prefix(limit).joined(separator: ", ")
        let remaining = prioritized.count - limit
        return overflowFormat(visible, remaining)
    }

    /// Resolves calm, Apple-HIG menu bar status copy and progress bar state from gated inputs.
    public static func resolve(
        _ input: StatusMenuInput,
        strings: StatusMenuStrings = .english
    ) -> StatusMenuPresentation {
        let folderLine = formatFolderScope(
            input.folderNames,
            issueNames: input.issueFolderNames,
            overflowFormat: strings.folderOverflow
        )

        // Debug snapshot override can render active indexing even without folders configured.
        if input.debugSustainedIndexingActive, let rawPct = input.sustainedIndexingPercent {
            let pct = clampedPercent(rawPct)
            let subtitle: String?
            if let counts = input.debugSustainedCounts, counts.total > 0 {
                let done = min(max(0, counts.done), counts.total)
                subtitle = strings.filesProgressSubtitle(formatCount(done), formatCount(counts.total))
            } else {
                subtitle = folderLine
            }
            return StatusMenuPresentation(
                kind: .activeIndexing,
                title: strings.indexingPercentTitle(pct),
                subtitle: subtitle,
                folderLine: nil,
                progress: Double(pct) / 100.0
            )
        }

        guard input.hasFolders else {
            return StatusMenuPresentation(
                kind: .noFolders,
                title: strings.noFoldersTitle(),
                subtitle: strings.noFoldersDetail(),
                folderLine: nil,
                progress: nil
            )
        }

        switch input.activity {
        case .starting:
            return StatusMenuPresentation(
                kind: .starting,
                title: strings.startingTitle(),
                subtitle: nil,
                folderLine: folderLine,
                progress: nil
            )
        case .failed(let problem):
            return StatusMenuPresentation(
                kind: .failed,
                title: "⚠︎ \(problem)",
                subtitle: nil,
                folderLine: folderLine,
                progress: nil
            )
        default:
            break
        }

        // Model download states take priority over idle/indexing states when active or failed.
        switch input.download {
        case .downloading(let fraction, let detail):
            let clampedFraction = min(1.0, max(0.0, fraction))
            let pct = Int((clampedFraction * 100.0).rounded(.down))
            return StatusMenuPresentation(
                kind: .downloading,
                title: strings.downloadingModelPercent(pct),
                subtitle: detail,
                folderLine: nil,
                progress: clampedFraction
            )
        case .verifying(let detail):
            return StatusMenuPresentation(
                kind: .downloading,
                title: strings.checkingModelDownload(),
                subtitle: detail,
                folderLine: nil,
                progress: nil
            )
        case .retrying:
            return StatusMenuPresentation(
                kind: .downloadNotice,
                title: strings.waitingForNetwork(),
                subtitle: nil,
                folderLine: folderLine,
                progress: nil
            )
        case .failed(let message):
            return StatusMenuPresentation(
                kind: .downloadNotice,
                title: strings.modelDownloadStopped(),
                subtitle: message,
                folderLine: nil,
                progress: nil
            )
        case .needed where input.pendingCount > 0:
            return StatusMenuPresentation(
                kind: .downloadNotice,
                title: strings.modelNotDownloadedYet(),
                subtitle: nil,
                folderLine: folderLine,
                progress: nil
            )
        case .ready, .needed:
            break
        }

        let indexedText = input.searchableCount == 1
            ? strings.oneItemIndexed()
            : strings.itemsIndexed(formatCount(input.searchableCount))

        // Paused state always suppresses any active indexing bar.
        if input.paused {
            return StatusMenuPresentation(
                kind: .paused,
                title: strings.indexingPausedTitle(),
                subtitle: indexedText,
                folderLine: folderLine,
                progress: nil
            )
        }

        // Active indexing is shown ONLY while IndexingProgressGate is visibly active AND work is actively running.
        // The instant indexing finishes (`.idle`), we immediately return to Up to Date with no progress bar.
        if let rawPct = input.sustainedIndexingPercent {
            switch input.activity {
            case .indexing(let done, let total) where total > 0:
                let pct = clampedPercent(rawPct)
                let safeDone = min(max(0, done), total)
                return StatusMenuPresentation(
                    kind: .activeIndexing,
                    title: strings.indexingPercentTitle(pct),
                    subtitle: strings.filesProgressSubtitle(formatCount(safeDone), formatCount(total)),
                    folderLine: nil,
                    progress: Double(pct) / 100.0
                )
            case .finishing(let done, let total, _) where total > 0:
                let pct = clampedPercent(rawPct)
                let safeDone = min(max(0, done), total)
                return StatusMenuPresentation(
                    kind: .activeIndexing,
                    title: strings.indexingPercentTitle(pct),
                    subtitle: strings.filesProgressSubtitle(formatCount(safeDone), formatCount(total)),
                    folderLine: nil,
                    progress: Double(pct) / 100.0
                )
            default:
                break
            }
        }

        if let rawCodePct = input.sustainedCodeIndexingPercent,
           let code = input.codeIndexing, code.total > 0 {
            let pct = clampedPercent(rawCodePct)
            let safeDone = min(max(0, code.done), code.total)
            return StatusMenuPresentation(
                kind: .activeIndexing,
                title: strings.indexingCodePercentTitle(pct),
                subtitle: strings.filesProgressSubtitle(formatCount(safeDone), formatCount(code.total)),
                folderLine: nil,
                progress: Double(pct) / 100.0
            )
        }

        // Calm Up-to-Date / Idle state (includes tiny <10-file background updates).
        let waitingText = input.pendingCount == 1
            ? strings.oneFileWaiting()
            : strings.filesWaiting(formatCount(input.pendingCount))
        let subtitle: String
        if let held = input.heldUntilText {
            let when = strings.indexingFrom(held)
            subtitle = input.pendingCount > 0
                ? "\(waitingText) · \(when)"
                : "\(indexedText) · \(when)"
        } else if input.pendingCount > 0, let reason = input.waitingFor {
            subtitle = "\(waitingText) · \(reason)"
        } else {
            subtitle = indexedText
        }

        return StatusMenuPresentation(
            kind: .upToDate,
            title: strings.upToDateTitle(),
            subtitle: subtitle,
            folderLine: folderLine,
            progress: nil
        )
    }

    private static func clampedPercent(_ raw: Int) -> Int {
        min(IndexingProgressGate.maxDisplayPercent, max(IndexingProgressGate.minDisplayPercent, raw))
    }

    private static func formatCount(_ count: Int) -> String {
        count.formatted(.number.grouping(.automatic))
    }
}
