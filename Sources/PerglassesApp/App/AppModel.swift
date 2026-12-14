import AppKit
import Observation
import PerglassesCore

/// State the menubar, the panel and the windows share. Engine updates arrive on the main thread.
@Observable
final class AppModel {
    var status = EngineStatus() {
        didSet { evaluateIndexingGates() }
    }
    var settings: AppSettings
    var hotkey: KeyCombo?
    var clipboardHotkey: KeyCombo?
    let download: ModelDownload
    /// A newer Perglasses the daily check found ("0.6.1"), until you open it (`Updates`).
    var updateAvailable: String?

    /// Calm, debounced indexing percentages (`1...99`) emitted only for sustained bulk indexing (`>= 10` files, `>= 2.5s`).
    private(set) var sustainedIndexingPercent: Int?
    private(set) var sustainedCodeIndexingPercent: Int?
    /// Dev/snapshot-only overrides for `-debugSustainedIndexing <1..99>` and menu header snapshots.
    var debugSustainedIndexingPercent: Int? {
        didSet { evaluateIndexingGates() }
    }
    var debugSustainedIndexingCounts: (done: Int, total: Int)?
    var debugSearchableOverride: Int?

    @ObservationIgnored private var mainIndexingGate = IndexingProgressGate()
    @ObservationIgnored private var codeIndexingGate = IndexingProgressGate()
    @ObservationIgnored private var gateTimerTask: Task<Void, Never>?

    init(settings: AppSettings, download: ModelDownload) {
        self.settings = settings
        self.download = download
    }

    private var mainIndexingSample: IndexingSample {
        switch status.activity {
        case .indexing(let done, let total) where total > 0:
            return IndexingSample(active: true, done: done, total: total)
        case .finishing(let done, let total, _) where total > 0:
            return IndexingSample(active: true, done: done, total: total)
        default:
            return .idle
        }
    }

    private var codeIndexingSample: IndexingSample {
        if let code = status.code.indexing, code.total > 0 {
            return IndexingSample(active: true, done: code.done, total: code.total)
        }
        return .idle
    }

    func evaluateIndexingGates(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let mainPct = mainIndexingGate.update(mainIndexingSample, now: now)
        let codePct = codeIndexingGate.update(codeIndexingSample, now: now)
        let resolvedMain = debugSustainedIndexingPercent ?? mainPct
        if sustainedIndexingPercent != resolvedMain {
            sustainedIndexingPercent = resolvedMain
        }
        if sustainedCodeIndexingPercent != codePct {
            sustainedCodeIndexingPercent = codePct
        }
        scheduleGateTimerIfNeeded()
    }

    private func scheduleGateTimerIfNeeded() {
        gateTimerTask?.cancel()
        gateTimerTask = nil
        let delays = [mainIndexingGate.nextEvaluationDelay, codeIndexingGate.nextEvaluationDelay].compactMap { $0 }
        guard let nextDelay = delays.min(), nextDelay > 0 else { return }
        let sleepSeconds = max(0.05, nextDelay)
        gateTimerTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(sleepSeconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.evaluateIndexingGates()
        }
    }

    var hasFolders: Bool { !settings.roots.isEmpty }
    /// Code search is on (there are code folders).
    var hasCode: Bool { !settings.codeRoots.isEmpty }

    /// One line for the menu and the windows: what the index is doing.
    var statusLine: String {
        let status = self.status
        guard hasFolders else { return L10n.tr("No folders chosen yet") }
        switch status.activity {
        case .starting: return L10n.tr("Starting…")
        case .failed(let problem): return "⚠︎ \(problem)"
        case .syncing: return L10n.tr("Checking folders…")
        case .indexing(let done, let total):
            let percent = total > 0 ? Int((Double(done) / Double(total) * 100).rounded(.down)) : 0
            return L10n.fmt("Indexing %lld%% · %@ of %@", percent, done.formatted(), total.formatted())
        case .finishing(let done, let total, let files):
            let percent = total > 0 ? Int((Double(done) / Double(total) * 100).rounded(.down)) : 0
            if files == 1 {
                return L10n.fmt("Reading the rest of 1 long file · %lld%%", percent)
            } else if files > 1 {
                return L10n.fmt("Reading the rest of %@ long files · %lld%%", files.formatted(), percent)
            }
            return L10n.fmt("Reading the rest of long files · %lld%%", percent)
        case .idle:
            if let line = downloadLine { return line }
            if let code = status.code.indexing, code.total > 0 {
                let percent = Int((Double(code.done) / Double(code.total) * 100).rounded(.down))
                return L10n.fmt("Indexing code %lld%% · %@ of %@", percent, code.done.formatted(), code.total.formatted())
            }
            let waiting = status.pending == 1
                ? L10n.tr("1 file waiting")
                : L10n.fmt("%@ files waiting", status.pending.formatted())
            if status.pending > 0, status.paused { return L10n.fmt("Paused · %@", waiting) }
            if let until = status.heldUntil, !status.paused {
                let when = L10n.fmt("indexing from %@", until.formatted(date: .omitted, time: .shortened))
                if status.pending > 0 { return "\(waiting) · \(when)" }
                let indexed = status.searchable == 1
                    ? L10n.tr("1 file indexed")
                    : L10n.fmt("%@ files indexed", status.searchable.formatted())
                return "\(indexed) · \(when)"
            }
            if status.pending > 0, let reason = status.waitingFor { return "\(waiting) · \(reason)" }
            if status.pending > 0 { return L10n.fmt("%@ to be indexed", waiting) }
            if status.unfinished > 0 {
                let rest = status.unfinished == 1
                    ? L10n.tr("1 long file to finish")
                    : L10n.fmt("%@ long files to finish", status.unfinished.formatted())
                if status.paused { return L10n.fmt("Paused · %@", rest) }
                if let reason = status.waitingFor { return "\(rest) · \(reason)" }
            }
            let indexed = status.searchable == 1
                ? L10n.tr("1 file indexed")
                : L10n.fmt("%@ files indexed", status.searchable.formatted())
            return status.paused ? L10n.fmt("%@ · paused", indexed) : indexed
        }
    }

    /// While the model isn't there, how its download goes.
    private var downloadLine: String? {
        switch download.phase {
        case .ready: nil
        case .downloading: L10n.fmt("Downloading the model · %lld%%", Int(download.fraction * 100))
        case .verifying: L10n.tr("Checking the model download…")
        case .retrying: L10n.tr("Model download: waiting for the network")
        case .failed: L10n.tr("⚠︎ The model download stopped")
        case .needed: status.pending > 0 ? L10n.tr("The model isn't downloaded yet") : nil
        }
    }

    /// 0…1 for the menubar ring and progress bars: the model download, then an indexing pass or the rest of long files.
    var progress: Double? {
        if download.isActive { return download.fraction }
        switch status.activity {
        case .indexing(let done, let total) where total > 0: return Double(done) / Double(total)
        case .finishing(let done, let total, _) where total > 0: return Double(done) / Double(total)
        case .idle:
            guard let code = status.code.indexing, code.total > 0 else { return nil }
            return Double(code.done) / Double(code.total)
        default: return nil
        }
    }

    /// One line about the code index, for Settings → Code: "812 code files indexed", "Indexing code 42%…".
    var codeStatusLine: String {
        let code = status.code
        guard hasCode else { return L10n.tr("Code search is off") }
        if !download.isReady { return L10n.tr("Code is read once the model has downloaded") }
        if let indexing = code.indexing, indexing.total > 0 {
            let percent = Int((Double(indexing.done) / Double(indexing.total) * 100).rounded(.down))
            return L10n.fmt("Indexing code %lld%% · %@ of %@", percent, indexing.done.formatted(), indexing.total.formatted())
        }
        let waiting = code.pending > 0 ? L10n.fmt(" · %@ waiting", code.pending.formatted()) : ""
        if code.pending > 0, status.paused { return L10n.fmt("Paused · %@ code files waiting", code.pending.formatted()) }
        if code.pending > 0, let reason = status.waitingFor {
            return L10n.fmt("%@ code files waiting · %@", code.pending.formatted(), reason)
        }
        if code.pending > 0, let until = status.heldUntil {
            return L10n.fmt("%@ code files waiting · indexing from %@",
                            code.pending.formatted(),
                            until.formatted(date: .omitted, time: .shortened))
        }
        if code.pending > 0, status.pending > 0 {
            return code.pending == 1
                ? L10n.tr("1 code file waiting · read after your other files")
                : L10n.fmt("%@ code files waiting · read after your other files", code.pending.formatted())
        }
        let indexed = code.searchable == 1
            ? L10n.tr("1 code file indexed")
            : L10n.fmt("%@ code files indexed", code.searchable.formatted())
        return indexed + waiting
    }

    /// Calm 0…1 progress for persistent surfaces (SearchWindow status bar): model download or sustained bulk indexing only.
    var calmProgress: Double? {
        if download.isActive { return download.fraction }
        guard hasFolders || debugSustainedIndexingPercent != nil else { return nil }
        if let pct = sustainedIndexingPercent { return Double(pct) / 100.0 }
        if let pct = sustainedCodeIndexingPercent { return Double(pct) / 100.0 }
        return nil
    }

    /// Calm single-line status for tray tooltip and SearchWindow status bar: hides transient micro-sync bursts.
    var calmStatusLine: String {
        let status = self.status
        if let pct = debugSustainedIndexingPercent {
            return L10n.fmt("Indexing %lld%%", pct)
        }
        guard hasFolders else { return L10n.tr("No folders chosen yet") }
        switch status.activity {
        case .starting: return L10n.tr("Starting…")
        case .failed(let problem): return "⚠︎ \(problem)"
        default: break
        }
        if let line = downloadLine { return line }
        if let pct = sustainedIndexingPercent {
            if debugSustainedIndexingPercent != nil {
                return L10n.fmt("Indexing %lld%%", pct)
            }
            switch status.activity {
            case .indexing(let done, let total) where total > 0:
                return L10n.fmt("Indexing %lld%% · %@ of %@", pct, done.formatted(), total.formatted())
            case .finishing(_, _, let files):
                if files == 1 {
                    return L10n.fmt("Reading the rest of 1 long file · %lld%%", pct)
                } else if files > 1 {
                    return L10n.fmt("Reading the rest of %@ long files · %lld%%", files.formatted(), pct)
                }
                return L10n.fmt("Reading the rest of long files · %lld%%", pct)
            default:
                return L10n.fmt("Indexing %lld%%", pct)
            }
        }
        if let codePct = sustainedCodeIndexingPercent {
            if let code = status.code.indexing, code.total > 0 {
                return L10n.fmt("Indexing code %lld%% · %@ of %@", codePct, code.done.formatted(), code.total.formatted())
            }
            return L10n.fmt("Indexing %lld%%", codePct)
        }
        let waiting = status.pending == 1
            ? L10n.tr("1 file waiting")
            : L10n.fmt("%@ files waiting", status.pending.formatted())
        if status.pending > 0, status.paused { return L10n.fmt("Paused · %@", waiting) }
        if let until = status.heldUntil, !status.paused {
            let when = L10n.fmt("indexing from %@", until.formatted(date: .omitted, time: .shortened))
            if status.pending > 0 { return "\(waiting) · \(when)" }
            let indexed = status.searchable == 1
                ? L10n.tr("1 file indexed")
                : L10n.fmt("%@ files indexed", status.searchable.formatted())
            return "\(indexed) · \(when)"
        }
        if status.pending > 0, let reason = status.waitingFor { return "\(waiting) · \(reason)" }
        if status.pending >= IndexingProgressGate.bulkMinFiles { return L10n.fmt("%@ to be indexed", waiting) }
        if status.unfinished > 0 {
            let rest = status.unfinished == 1
                ? L10n.tr("1 long file to finish")
                : L10n.fmt("%@ long files to finish", status.unfinished.formatted())
            if status.paused { return L10n.fmt("Paused · %@", rest) }
            if let reason = status.waitingFor { return "\(rest) · \(reason)" }
        }
        let indexed = status.searchable == 1
            ? L10n.tr("1 file indexed")
            : L10n.fmt("%@ files indexed", status.searchable.formatted())
        return status.paused ? L10n.fmt("%@ · paused", indexed) : indexed
    }

    /// A few words for the search bar only while the model is downloading; background indexing never flashes in the input.
    var activityBadge: String? {
        if download.isActive { return L10n.fmt("Downloading model · %lld%%", Int(download.fraction * 100)) }
        return nil
    }

    /// Why meaning search can't run yet (words still match), or nil.
    var meaningUnavailable: String? {
        guard !download.isReady else { return nil }
        if download.isActive {
            return L10n.fmt("Matching words only until the model has downloaded (%lld%%)", Int(download.fraction * 100))
        }
        return L10n.tr("Matching words only: the model isn't downloaded")
    }

    /// Why results may be incomplete right now, or nil.
    var resultsCaveat: String? {
        if let meaningUnavailable { return meaningUnavailable }
        if let pct = sustainedIndexingPercent {
            return L10n.fmt("Still indexing (%lld%%): some files aren't in yet", pct)
        }
        if status.pending > 0,
           status.pending >= IndexingProgressGate.bulkMinFiles
               || status.paused
               || status.heldUntil != nil
               || status.waitingFor != nil {
            return status.pending == 1
                ? L10n.tr("1 file isn't indexed yet")
                : L10n.fmt("%@ files aren't indexed yet", status.pending.formatted())
        }
        return nil
    }

    /// Calm, Apple-HIG menu bar status header presentation wired through `IndexingProgressGate`.
    var menuStatusPresentation: StatusMenuPresentation {
        let missing = Set(status.missingRoots)
        let unreadable = Set(status.unreadableRoots)
        var folderNames: [String] = []
        var issueFolderNames: [String] = []
        for root in settings.roots {
            if missing.contains(root.path) {
                let label = "\(root.lastPathComponent) (\(L10n.tr("not connected")))"
                folderNames.append(label)
                issueFolderNames.append(label)
            } else if unreadable.contains(root.path) {
                let label = "\(root.lastPathComponent) (\(L10n.tr("no access")))"
                folderNames.append(label)
                issueFolderNames.append(label)
            } else {
                folderNames.append(root.lastPathComponent)
            }
        }

        let menuActivity: MenuIndexingActivity = switch status.activity {
        case .starting: .starting
        case .idle: .idle
        case .syncing: .syncing
        case .indexing(let done, let total): .indexing(done: done, total: total)
        case .finishing(let done, let total, let files): .finishing(done: done, total: total, files: files)
        case .failed(let problem): .failed(problem)
        }

        let menuDownload: MenuDownloadState = switch download.phase {
        case .ready: .ready
        case .downloading: .downloading(fraction: download.fraction, detail: download.progressText)
        case .verifying: .verifying(detail: download.progressText)
        case .retrying: .retrying
        case .failed(let message): .failed(message)
        case .needed: .needed
        }

        let input = StatusMenuInput(
            hasFolders: hasFolders,
            activity: menuActivity,
            sustainedIndexingPercent: sustainedIndexingPercent,
            sustainedCodeIndexingPercent: sustainedCodeIndexingPercent,
            debugSustainedIndexingActive: debugSustainedIndexingPercent != nil,
            debugSustainedCounts: debugSustainedIndexingCounts,
            codeIndexing: status.code.indexing.map { ($0.done, $0.total) },
            searchableCount: debugSearchableOverride ?? status.searchable,
            paused: status.paused,
            pendingCount: status.pending,
            unfinishedCount: status.unfinished,
            waitingFor: status.waitingFor,
            heldUntilText: status.heldUntil?.formatted(date: .omitted, time: .shortened),
            download: menuDownload,
            folderNames: folderNames,
            issueFolderNames: issueFolderNames
        )

        let strings = StatusMenuStrings(
            noFoldersTitle: { L10n.tr("No folders chosen yet") },
            noFoldersDetail: { L10n.tr("Pick the folders it should search.") },
            startingTitle: { L10n.tr("Starting…") },
            upToDateTitle: { L10n.tr("Up to Date") },
            indexingPausedTitle: { L10n.tr("Indexing Paused") },
            indexingPercentTitle: { L10n.fmt("Indexing %lld%%", $0) },
            indexingCodePercentTitle: { L10n.fmt("Indexing Code %lld%%", $0) },
            filesProgressSubtitle: { L10n.fmt("%@ of %@ files", $0, $1) },
            oneItemIndexed: { L10n.tr("1 item indexed") },
            itemsIndexed: { L10n.fmt("%@ items indexed", $0) },
            oneFileWaiting: { L10n.tr("1 file waiting") },
            filesWaiting: { L10n.fmt("%@ files waiting", $0) },
            indexingFrom: { L10n.fmt("indexing from %@", $0) },
            downloadingModelPercent: { L10n.fmt("Downloading the model · %lld%%", $0) },
            checkingModelDownload: { L10n.tr("Checking the model download…") },
            waitingForNetwork: { L10n.tr("Model download: waiting for the network") },
            modelDownloadStopped: { L10n.tr("⚠︎ The model download stopped") },
            modelNotDownloadedYet: { L10n.tr("The model isn't downloaded yet") },
            folderOverflow: { L10n.fmt("%@ +%lld", $0, $1) }
        )

        return StatusMenuPresentation.resolve(input, strings: strings)
    }
}
