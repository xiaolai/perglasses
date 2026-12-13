import AppKit
import Observation

/// State the menubar, the panel and the windows share. Engine updates arrive on the main thread.
@Observable
final class AppModel {
    var status = EngineStatus()
    var settings: AppSettings
    var hotkey: KeyCombo?
    var clipboardHotkey: KeyCombo?
    let download: ModelDownload
    /// A newer Perglasses the daily check found ("0.6.1"), until you open it (`Updates`).
    var updateAvailable: String?

    init(settings: AppSettings, download: ModelDownload) {
        self.settings = settings
        self.download = download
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

    /// A few words for the search bar while results may be incomplete: "Indexing 42%", "Downloading model · 42%".
    var activityBadge: String? {
        if download.isActive { return L10n.fmt("Downloading model · %lld%%", Int(download.fraction * 100)) }
        if case .indexing(let done, let total) = status.activity, total > 0 {
            return L10n.fmt("Indexing %lld%%", Int(Double(done) / Double(total) * 100))
        }
        if status.paused, status.pending > 0 { return L10n.tr("Indexing paused") }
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
        if case .indexing(let done, let total) = status.activity, total > 0 {
            return L10n.fmt("Still indexing (%lld%%): some files aren't in yet", Int(Double(done) / Double(total) * 100))
        }
        if status.pending > 0 {
            return status.pending == 1
                ? L10n.tr("1 file isn't indexed yet")
                : L10n.fmt("%@ files aren't indexed yet", status.pending.formatted())
        }
        return nil
    }
}
