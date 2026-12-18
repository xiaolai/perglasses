import AppKit
import PerglassesCore
import PerglassesLauncher
import Observation
import Quartz
import SwiftUI

enum SearchPhase: Equatable {
    case empty       // nothing typed (and not in clipboard mode)
    case instant     // instant providers + FTS5 words ready (zero worker spawned)
    case words       // keyword results, explicit semantic results on the way
    case meaning     // words + meaning: final
    case wordsOnly   // final, but there's no meaning search (the model is downloading, or the encoder failed)
    case codeHint    // "code:" and nothing yet: what to type
    case codeOff     // "code:" without code folders: how to turn code search on
}

enum PanelMode: Equatable {
    case unified
    case clipboard
    case synthesis
    case actions(PanelEntry)
    case largeType(title: String, body: String)
}

struct PanelEntryGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let entries: [PanelEntry]
    let showAllKind: ResultGroupKind?
    let showAllTotal: Int
}

/// Spotlight-style circular scope orbs on the hotkey quick-search panel.
enum PanelScope: String, CaseIterable, Identifiable {
    case images, documents, video, audio, code

    var id: Self { self }

    var title: String {
        switch self {
        case .images: L10n.tr("Images")
        case .documents: L10n.tr("Documents")
        case .video: L10n.tr("Video")
        case .audio: L10n.tr("Audio")
        case .code: L10n.tr("Code")
        }
    }

    var accessibilityTitle: String { title }

    var symbol: String {
        switch self {
        case .images: "photo"
        case .documents: "doc.text"
        case .video: "film"
        case .audio: "waveform"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }

    var shortcutLabel: String {
        switch self {
        case .images: "⌘2"
        case .documents: "⌘3"
        case .video: "⌘4"
        case .audio: "⌘5"
        case .code: "⌘6"
        }
    }

    var kinds: Set<FileKind> {
        switch self {
        case .images: [.screenshot, .image]
        case .documents: [.pdf, .doc]
        case .video: [.video]
        case .audio: [.audio]
        case .code: [.code]
        }
    }

    var windowKind: ResultGroupKind {
        switch self {
        case .images: .images
        case .documents: .documents
        case .video: .video
        case .audio: .audio
        case .code: .code
        }
    }
}

/// The sub-15ms Spotlight + Alfred replacement hotkey panel.
///
/// Phase 0+1 architecture:
/// - `show()` NEVER calls `engine.prewarm()` (zero `perglasses worker` spawned on hotkey open, app launch, calc, or clipboard).
/// - Lane 1: Synchronous in-memory `InstantProvider` bus (<15 ms).
/// - Lane 2: Async cancellable FTS5 file search.
/// - Semantic Search (`perglasses worker`) is triggered ONLY explicitly (`⌘2`–`⌘6`, `? `/`sem:`, `code:`, or `⇧↩`).
@Observable
final class SearchPanelController {
    static let width: CGFloat = PerglassesTokens.panelWindowWidth
    static let listWidth: CGFloat = PerglassesTokens.panelListWidth
    static let expandedHeight: CGFloat = PerglassesTokens.panelExpandedWindowHeight
    static let rowsPerGroup = PerglassesTokens.panelRowsPerGroup
    static let typingPause: Duration = .milliseconds(PerglassesTokens.panelTypingPauseMs)
    static let fadeIn: TimeInterval = PerglassesTokens.panelFadeInDuration
    static let fadeOut: TimeInterval = PerglassesTokens.panelFadeOutDuration
    static let weakerToggle = "\u{0}weaker"

    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    private(set) var mode: PanelMode = .unified
    private(set) var quickBrowseMode: QuickBrowseMode?
    private(set) var snippetsDrillDown = false
    private(set) var scope: PanelScope?
    private(set) var instantEntries: [PanelEntry] = []
    private(set) var results = ResultSet.empty
    private(set) var showWeaker = false
    private(set) var selection: String?
    private(set) var actionSelection: String?
    private(set) var phase = SearchPhase.empty
    private(set) var isCode = false
    private(set) var note: String?
    private(set) var isCommandHeld = false
    private(set) var pendingConfirmCommand: SystemCommandKind?
    private(set) var pendingConfirmAction: PanelAction.Kind?
    private(set) var capturedContext = ContextPacket()
    private(set) var synthesisResult: SynthesisResult?
    private(set) var isSynthesizing = false
    var showingPromoteStrip = false
    var promoteName = ""
    var promoteKeyword = ""
    var promoteHotkeySpec: String?
    var encoder: EngineStatus.Encoder { model.status.encoder }

    @ObservationIgnored let model: AppModel
    @ObservationIgnored let launcher: LauncherServices
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private unowned let app: AppController
    @ObservationIgnored private var window: SearchPanelWindow?
    @ObservationIgnored private var hasSavedPanelPosition = false
    @ObservationIgnored nonisolated(unsafe) private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored weak var field: NSTextField? {
        didSet {
            guard isVisible, let field, let window, !window.isEditingSearchField(field) else { return }
            _ = window.focusSearchField(field)
        }
    }
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var synthesisGeneration = 0
    @ObservationIgnored private var presentationID: UInt64 = 0
    @ObservationIgnored private var resultsGeneration = 0
    @ObservationIgnored private var finalGeneration = -1
    @ObservationIgnored private var ftsTask: Task<Void, Never>?
    @ObservationIgnored private var spotlightTask: Task<Void, Never>?
    @ObservationIgnored private var dictionaryTask: Task<Void, Never>?
    @ObservationIgnored private var meaningTask: Task<Void, Never>?
    @ObservationIgnored private var latestLocalHits: [SearchHit] = []
    @ObservationIgnored private var latestSpotlightHits: [SearchHit] = []
    @ObservationIgnored private var ftsDoneGeneration = -1
    @ObservationIgnored private var spotlightDoneGeneration = -1
    @ObservationIgnored private var dictionaryDoneGeneration = -1
    @ObservationIgnored private var synthesisTask: Task<Void, Never>?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var flagsMonitor: Any?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var panelResignKeyObserver: NSObjectProtocol?
    @ObservationIgnored private var keyWindowObserver: NSObjectProtocol?
    @ObservationIgnored private var shownAt = Date.distantPast
    @ObservationIgnored private var fading = false
    @ObservationIgnored private var withoutDockIcon = false
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var navigated = false
    @ObservationIgnored private var typedAt = Date()
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored var onFinalResults: (() -> Void)?
    @ObservationIgnored var pasteboard = NSPasteboard.general

    init(app: AppController) {
        self.app = app
        model = app.model
        engine = app.engine
        launcher = app.launcher
        launcher.menuBarCatalog.onSnapshotUpdated = { [weak self] in
            self?.refreshInstantProviders()
        }
        launcher.audioDevices.onDevicesUpdated = { [weak self] in
            self?.refreshInstantProviders()
        }
        launcher.windowSwitcher.onWindowsUpdated = { [weak self] in
            self?.refreshInstantProviders()
        }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.persistPanelPositionIfNeeded() }
        }
    }

    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
    }

    static let windowMetrics = PanelWindowMetrics(
        width: PerglassesTokens.panelWindowWidth,
        expandedHeight: PerglassesTokens.panelExpandedWindowHeight,
        panelWidth: PerglassesTokens.panelWidth,
        capsuleHeight: PerglassesTokens.panelCapsuleHeight,
        shadowPadding: PerglassesTokens.panelShadowPadding,
        topScreenFraction: PerglassesTokens.panelTopScreenFraction
    )
    var isVisible: Bool { window?.isVisible == true && !fading }
    var showsResultsCard: Bool { phase != .empty || mode != .unified || quickBrowseMode != nil }
    var windowNumber: Int { window?.windowNumber ?? 0 }
    var liveWindow: NSWindow? { window }
    var visibleScopes: [PanelScope] { PanelScope.allCases.filter { $0 != .code || model.hasCode } }
    var activeScope: PanelScope? { isCode ? (model.hasCode ? .code : nil) : scope }
    var hasCurrentResults: Bool { resultsGeneration == generation }
    var isPreviewing: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
    var isClipboardPaused: Bool { launcher.clipboard?.isPaused ?? false }

    /// Fallback web search rows (e.g. Google + Google AI Mode) shown at the bottom of unified results
    /// and promoted to the top automatically when 0 local apps/files match.
    var fallbackWebEntries: [PanelEntry] {
        guard mode == .unified, quickBrowseMode == nil, scope == nil, !isCode, launcher.pluginStore.isPackEnabled(.webSearch) else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !Self.isDedicatedInstantPrefix(trimmed),
              !Self.isExplicitSemanticQuery(trimmed),
              !QueryFilterParser.parse(trimmed).hasMetadataFilters else {
            return []
        }
        // Skip fallback duplicates when an explicit keyword web search already matched.
        let hasExplicitKeywordWeb = instantEntries.contains { entry in
            if case let .webSearch(match) = entry, !match.isFallback, !match.isDirectURL {
                return true
            }
            return false
        }
        guard !hasExplicitKeywordWeb else { return [] }
        return launcher.dataStore.fallbackWebSearches(for: trimmed).map { item in
            .webSearch(WebSearchMatch(
                template: item.template,
                argument: item.argument,
                url: item.url,
                isFallback: true
            ))
        }
    }

    /// Grouped entries for unified rendering (Instant providers first, then file groups, then fallback web searches).
    var entryGroups: [PanelEntryGroup] {
        var groups: [PanelEntryGroup] = []
        if !instantEntries.isEmpty {
            var order: [String] = []
            var bucket: [String: [PanelEntry]] = [:]
            for entry in instantEntries {
                let g = entry.groupTitle
                if bucket[g] == nil { order.append(g) }
                bucket[g, default: []].append(entry)
            }
            for title in order {
                if let list = bucket[title] {
                    groups.append(PanelEntryGroup(
                        id: "instant:\(title)",
                        title: title,
                        entries: list,
                        showAllKind: nil,
                        showAllTotal: list.count
                    ))
                }
            }
        }
        if mode == .unified {
            for group in results.groups {
                groups.append(PanelEntryGroup(
                    id: "file:\(group.kind.rawValue)",
                    title: group.kind.title,
                    entries: group.rows.map { .file($0) },
                    showAllKind: group.kind,
                    showAllTotal: group.total
                ))
            }
            let fallbacks = fallbackWebEntries
            if !fallbacks.isEmpty {
                groups.append(PanelEntryGroup(
                    id: "fallback:web",
                    title: "Web Search",
                    entries: fallbacks,
                    showAllKind: nil,
                    showAllTotal: fallbacks.count
                ))
            }
        }
        return groups
    }

    var allEntries: [PanelEntry] {
        entryGroups.flatMap(\.entries) + (mode == .unified && showWeaker ? results.weaker.map { .file($0) } : [])
    }

    var hasAnyEntries: Bool {
        !entryGroups.isEmpty || (mode == .unified && !results.weaker.isEmpty)
    }

    var rowIDs: [String] {
        if case let .actions(target) = mode {
            return target.paletteActions.map(\.id)
        }
        return entryGroups.flatMap { $0.entries.map(\.id) }
            + (mode == .unified && !results.weaker.isEmpty ? [Self.weakerToggle] : [])
            + (mode == .unified && showWeaker ? results.weaker.map(\.id) : [])
    }

    var rows: [ResultRow] { results.groups.flatMap(\.rows) + (showWeaker ? results.weaker : []) }
    var selectedRow: ResultRow? { selectedEntry?.resultRow }
    var selectedEntry: PanelEntry? {
        if case let .actions(target) = mode { return target }
        return allEntries.first { $0.id == selection }
    }

    var selectedAction: PanelAction? {
        guard case let .actions(target) = mode else { return nil }
        return target.paletteActions.first { $0.id == actionSelection } ?? target.paletteActions.first
    }

    // MARK: Showing (ZERO engine.prewarm()!)

    func toggle() {
        isVisible ? hide() : show()
    }

    func toggleClipboard() {
        if isVisible, mode == .clipboard {
            hide()
        } else {
            showClipboard()
        }
    }

    func showClipboard() {
        launcher.autoPaste.captureFrontmostApplication()
        mode = .clipboard
        snippetsDrillDown = false
        scope = nil
        query = ""
        show()
        queryChanged()
    }

    func showSnippets() {
        launcher.autoPaste.captureFrontmostApplication()
        mode = .clipboard
        snippetsDrillDown = true
        scope = nil
        query = ""
        show()
        queryChanged()
    }

    func exitSnippetsDrillDown() {
        snippetsDrillDown = false
        query = ""
        queryChanged()
    }

    func shortcutBadge(for entry: PanelEntry) -> String? {
        if mode == .clipboard {
            if case .allSnippets = entry { return "↩" }
            guard let idx = allEntries.firstIndex(where: { $0.id == entry.id }), idx < 9 else { return nil }
            return "⌘\(idx + 1)"
        }
        return entry.menuShortcutBadge
    }

    func setQuickBrowseMode(_ next: QuickBrowseMode?) {
        if mode != .unified {
            mode = .unified
            pendingConfirmAction = nil
        }
        snippetsDrillDown = false
        scope = nil
        isCode = false
        quickBrowseMode = next
        pendingConfirmCommand = nil
        queryChanged()
    }

    #if DEBUG
    func setCommandHeldForDebug(_ held: Bool) {
        isCommandHeld = held
    }
    #endif

    func show() {
        let started = Date()
        shownAt = started
        presentationID &+= 1
        launcher.autoPaste.captureFrontmostApplication()
        launcher.menuBarCatalog.prepareForFrontmostApp(enabled: model.settings.menuBarSearchEnabled)
        launcher.audioDevices.refreshIfNeeded()
        launcher.windowSwitcher.refreshForPanelOpen()
        launcher.shortcutsCatalog.refreshInBackground()
        launcher.refreshLiveProvidersOnPanelOpen()
        capturedContext = ContextPacket.captureLive(provenance: launcher.provenance)
        // Phase 0 invariant: NEVER call engine.prewarm() here — keep hotkey open <15 ms and idle RSS <80 MB!
        let window = placeWindow()
        if AppController.offscreen { return }
        // Non-activating floating panel: floats over the user's active app WITHOUT activating NSApp,
        // so open SearchWindow / SettingsWindow never jump forward behind the quick search bar.
        fading = false
        window.ignoresMouseEvents = false
        window.canHide = true
        window.contentView?.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        if !window.isVisible { window.alphaValue = 0 }
        window.orderFrontRegardless()
        window.makeKey()
        window.resumeFitting()
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.fadeIn
        if duration == 0 {
            window.alphaValue = 1
            window.invalidateShadow()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                window.animator().alphaValue = 1
            } completionHandler: {
                MainActor.assumeIsolated { window.invalidateShadow() }
            }
        }
        _ = window.focusSearchField(field)
        installKeyMonitor()
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Search panel open")
        }
        let shown = Date()
        DispatchQueue.main.async { [weak self] in
            if let self, self.isVisible, let live = self.window, !live.isEditingSearchField(self.field) {
                live.orderFrontRegardless()
                live.makeKey()
                _ = live.focusSearchField(self.field)
            }
            log("panel: shown in \(ms(since: started, until: shown)), drawn by \(ms(since: started))")
        }
    }

    func hide() {
        guard !fading else { return }
        window?.suspendFitting()
        persistPanelPositionIfNeeded()
        presentationID &+= 1
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        removeKeyMonitor()
        ftsTask?.cancel()
        spotlightTask?.cancel()
        dictionaryTask?.cancel()
        meaningTask?.cancel()
        PreviewPlayback.shared.stop()
        pendingConfirmCommand = nil
        pendingConfirmAction = nil
        if case .actions = mode { mode = .unified }
        if case .largeType = mode { mode = .unified }
        if quickBrowseMode != nil {
            quickBrowseMode = nil
            snippetsDrillDown = false
            instantEntries = []
            results = .empty
            selection = nil
            phase = .empty
        }
        if mode == .clipboard {
            mode = .unified
            snippetsDrillDown = false
            instantEntries = []
            selection = nil
            phase = .empty
        }
        if mode == .synthesis {
            synthesisTask?.cancel()
            mode = .unified
            synthesisResult = nil
            isSynthesizing = false
            showingPromoteStrip = false
            phase = .empty
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        Thumbnails.shared.clear()
        Previews.shared.clear()
        guard let window, window.isVisible, !fading else { return }
        let hidingID = presentationID
        fading = true
        window.ignoresMouseEvents = true
        let finishHide: @MainActor () -> Void = { [weak self] in
            guard let self, self.fading, self.presentationID == hidingID else { return }
            self.fading = false
            window.orderOut(nil)
            window.canHide = true
            if self.withoutDockIcon {
                self.withoutDockIcon = false
                if NSApp.windows.contains(where: {
                    $0 !== window && $0.level == .normal && ($0.isVisible || $0.isMiniaturized)
                }) {
                    NSApp.setActivationPolicy(.regular)
                }
            }
        }
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.fadeOut
        if duration == 0 {
            window.alphaValue = 0
            finishHide()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                window.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated { finishHide() }
            }
        }
    }

    // MARK: Searching (Two Deterministic Lanes + Explicit Semantic Trigger)

    func toggleScope(_ target: PanelScope) {
        if mode != .unified { mode = .unified }
        if quickBrowseMode != nil { quickBrowseMode = nil }
        setScope(activeScope == target ? nil : target)
    }

    func setScope(_ next: PanelScope?) {
        if next != nil { quickBrowseMode = nil }
        let resolvedNext = (next == .code && !model.hasCode) ? nil : next
        let changedScope = scope != resolvedNext
        scope = resolvedNext
        let previousQuery = query
        if resolvedNext != .code, let stripped = CodeQuery.text(of: query) {
            query = stripped
        }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isCode = (resolvedNext == .code)
        } else if changedScope, query == previousQuery {
            results = .empty
            selection = nil
            queryChanged()
        }
    }

    func toggleActionPalette() {
        if case .actions = mode {
            mode = .unified
            pendingConfirmAction = nil
            return
        }
        guard let target = selectedEntry, !target.paletteActions.isEmpty else {
            flash(L10n.tr("No actions for this item"))
            return
        }
        mode = .actions(target)
        actionSelection = target.paletteActions.first?.id
        pendingConfirmAction = nil
    }

    func toggleClipboardPause() {
        let next = !isClipboardPaused
        app.setClipboardPaused(next)
        flash(next ? L10n.tr("Clipboard capture paused") : L10n.tr("Clipboard capture resumed"))
    }

    func triggerSemanticSearch() {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, mode == .unified else { return }
        let code = isCode
        let text = Self.stripSemanticPrefix(CodeQuery.text(of: typed) ?? typed)
        let kinds: Set<FileKind>? = code ? nil : scope?.kinds
        startSemanticLane(text: text, typed: typed, kinds: kinds, code: code, current: generation)
    }

    private static func isExplicitSemanticQuery(_ raw: String) -> Bool {
        raw.lowercased().hasPrefix("sem:")
    }

    private static func stripSemanticPrefix(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("sem:") {
            return String(raw.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        }
        return raw
    }

    static func stripDeepPrefix(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("??") {
            let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? nil : body
        }
        if trimmed.lowercased().hasPrefix("deep:") {
            let body = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? nil : body
        }
        return nil
    }

    /// Quietly suggests Deep Search in the Quick Access footer for natural-language questions or weak instant hits.
    var shouldSuggestDeepSearch: Bool {
        guard mode == .unified, quickBrowseMode == nil else { return false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Self.isDedicatedInstantPrefix(trimmed) else { return false }
        if Self.stripDeepPrefix(trimmed) != nil { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 || trimmed.contains("?") || trimmed.contains("？") { return true }
        return results.ranked.isEmpty && phase != .words && trimmed.count >= 6
    }

    /// Promotes the current Quick Access query straight into `SearchWindow` Deep Search.
    func promoteToDeepSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = Self.stripDeepPrefix(trimmed) ?? trimmed
        hide()
        app.showDeepSearchWindow(query: question)
    }

    func talkToSelectedResultInGravitas() {
        let targetRow = selectedEntry?.resultRow ?? results.ranked.first
        guard let targetRow else { return }
        let allRows = results.ranked
        let currentQuery = query
        let indexDir = engine.indexDirectory
        let sid = UUID().uuidString
        Task {
            let gen = await engine.currentIndexGenID()
            let notice = GravitasHandoff.handoffToGravitas(
                indexDirectory: indexDir,
                sessionID: sid,
                surface: "panel",
                query: currentQuery,
                indexGenID: gen,
                selectedRows: [targetRow],
                allRows: allRows.isEmpty ? [targetRow] : allRows
            )
            flash(notice)
        }
        hide()
    }

    var isVoiceListening: Bool { launcher.voiceInput.isListening }

    func toggleVoiceWorkflow() {
        launcher.voiceInput.toggle { [weak self] text, isFinal in
            guard let self else { return }
            self.query = "? \(text)"
            if isFinal {
                self.enterSynthesisMode(intent: text)
            }
        }
    }

    func enterSynthesisMode(intent rawIntent: String? = nil) {
        let text = (rawIntent ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = text.hasPrefix("? ") ? String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces) : text
        synthesisTask?.cancel()
        synthesisGeneration += 1
        isSynthesizing = false
        mode = .synthesis
        showingPromoteStrip = false
        synthesisResult = nil
        phase = .instant
        guard !cleaned.isEmpty else { return }
        synthesizeIntent(cleaned)
    }

    /// Presents a T2 or unapproved recipe in the Dry-Run confirmation card before per-run execution.
    func presentRecipeConfirmation(_ recipe: RecipeIR, context: ContextPacket) {
        synthesisTask?.cancel()
        synthesisGeneration += 1
        let myGen = synthesisGeneration
        capturedContext = context
        mode = .synthesis
        showingPromoteStrip = false
        synthesisResult = nil
        isSynthesizing = true
        phase = .instant
        if !isVisible { show() }
        capturedContext = context
        synthesisTask = Task {
            let plan = await launcher.recipeExecutor.dryRun(recipe: recipe, context: context)
            guard !Task.isCancelled, myGen == synthesisGeneration else { return }
            self.synthesisResult = SynthesisResult(
                intent: recipe.name,
                recipe: recipe,
                dryRunPlan: plan,
                source: .offlineCompiler,
                note: recipe.isApproved
                    ? "Tier-2 confirmation required — review steps & press ↩ to run"
                    : "Modified or unapproved — confirm before running"
            )
            self.isSynthesizing = false
            self.onFinalResults?()
        }
    }

    func synthesizeIntent(_ intent: String) {
        synthesisTask?.cancel()
        synthesisGeneration += 1
        let myGen = synthesisGeneration
        // Clear any stale prior synthesis result immediately so pressing Return never runs an older recipe!
        synthesisResult = nil
        showingPromoteStrip = false
        isSynthesizing = true
        let ctx = capturedContext
        let cfg = launcher.synthesisConfig
        let engine = launcher.synthesisEngine
        let exec = launcher.recipeExecutor!
        synthesisTask = Task {
            let result = await engine.synthesize(intent: intent, context: ctx, config: cfg, executor: exec)
            guard !Task.isCancelled, myGen == synthesisGeneration else { return }
            self.synthesisResult = result
            self.isSynthesizing = false
            self.onFinalResults?()
        }
    }

    func runSynthesizedRecipeOnce() {
        guard !isSynthesizing, let result = synthesisResult else { return }
        let recipe = result.recipe
        let ctx = capturedContext
        let confirmedT2 = recipe.computedTier() >= .t2DestructiveOrExternal
        let token = launcher.gestureIssuer.issue(forRecipeID: recipe.id, confirmedT2: confirmedT2)
        hide()
        Task {
            do {
                let report = try await launcher.recipeExecutor.execute(
                    recipe: recipe,
                    context: ctx,
                    token: token,
                    allowUnapprovedOnce: true
                )
                log("synthesis run-once \(recipe.id): completed \(report.stepsExecuted) step(s)")
            } catch {
                log("synthesis run-once \(recipe.id): failed")
            }
        }
    }

    func beginPromoteSynthesizedRecipe() {
        guard !isSynthesizing, let result = synthesisResult else { return }
        promoteName = result.recipe.name
        promoteKeyword = result.recipe.keyword ?? ""
        promoteHotkeySpec = result.recipe.hotkey
        showingPromoteStrip = true
    }

    func validatePromoteHotkey(_ combo: KeyCombo) -> String? {
        app.hotkeyConflictMessage(for: combo)
    }

    func commitPromoteSynthesizedRecipe() {
        guard !isSynthesizing, let result = synthesisResult else { return }
        var recipe = result.recipe
        let trimmedName = promoteName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { recipe.name = trimmedName }
        let trimmedKW = promoteKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        recipe.keyword = trimmedKW.isEmpty ? nil : trimmedKW
        if let hkSpec = promoteHotkeySpec, let combo = KeyCombo(hkSpec),
           let conflict = app.hotkeyConflictMessage(for: combo, excluding: "recipe:\(recipe.id)") {
            flash(conflict)
            return
        }
        recipe.hotkey = promoteHotkeySpec
        let pinned = recipe.pinningApproval()
        do {
            try launcher.recipeStore.save(pinned)
            let flow = PGFlowDocument.fromRecipeIR(pinned, prompt: result.intent)
            _ = try? launcher.pluginStore.save(flow, pinTrust: true)
            app.reloadDynamicHotkeys()
            showingPromoteStrip = false
            flash(L10n.fmt("Saved “%@” as .pgflow", pinned.name))
            hide()
        } catch {
            flash(error.localizedDescription)
        }
    }

    func setHotkeyRecording(_ on: Bool) {
        app.hotkeyRecording(on)
    }

    func undoLastRecipe() {
        let token = launcher.gestureIssuer.issue(forRecipeID: "undo.last")
        Task {
            do {
                let report = try await launcher.recipeExecutor.undoLastRecipe(token: token)
                flash(report.summary)
            } catch {
                flash(error.localizedDescription)
            }
        }
    }

    private static func isDedicatedInstantPrefix(_ raw: String) -> Bool {
        InstantPrefixRouter.isDedicatedExclusivePrefix(raw)
    }

    func ignoreClipboardChange() {
        launcher.clipboardMonitor?.ignoreCurrentChange()
    }

    private func refreshInstantProviders() {
        guard isVisible, mode == .unified, scope == nil, !isCode else { return }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let browse = quickBrowseMode {
            guard browse != .files else { return }
            let updated = launcher.evaluateInstant(
                query: typed,
                clipboardOnly: false,
                snippetsDrillDown: snippetsDrillDown,
                browseMode: browse
            )
            guard updated != instantEntries else { return }
            instantEntries = updated
            if !navigated { selection = rowIDs.first }
            return
        }
        guard !typed.isEmpty,
              !Self.isExplicitSemanticQuery(typed),
              !QueryFilterParser.parse(typed).hasMetadataFilters else {
            return
        }
        let updated = launcher.evaluateInstant(query: query, clipboardOnly: false)
        guard updated != instantEntries else { return }
        instantEntries = updated
        if !navigated {
            let ids = rowIDs
            let keepExisting = selection != nil
                && !(selection?.hasPrefix("web:") ?? false)
                && ids.contains(where: { $0 == selection })
            if !keepExisting {
                selection = ids.first
            }
        }
        if phase == .empty, !instantEntries.isEmpty {
            phase = .instant
        }
    }

    private func queryChanged() {
        generation += 1
        let current = generation
        typedAt = Date()
        navigated = false
        pendingConfirmCommand = nil
        pendingConfirmAction = nil
        ftsTask?.cancel()
        spotlightTask?.cancel()
        dictionaryTask?.cancel()
        meaningTask?.cancel()
        latestLocalHits = []
        latestSpotlightHits = []
        if case .actions = mode { mode = .unified }
        if case .largeType = mode { mode = .unified }
        if scope == .code, !model.hasCode { scope = nil }

        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // Explicit `? ` prefix -> Ephemeral System-2 Synthesis lane
        if query.hasPrefix("? ") {
            quickBrowseMode = nil
            let intent = String(query.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            enterSynthesisMode(intent: intent)
            return
        }
        if mode == .synthesis {
            if typed.isEmpty {
                mode = .unified
                synthesisResult = nil
                showingPromoteStrip = false
            } else {
                synthesizeIntent(typed)
                return
            }
        }

        // Dedicated Unified Clipboard & Snippets mode (`⌘\` / `⌥⌘V`)
        if mode == .clipboard {
            results = .empty
            instantEntries = launcher.evaluateInstant(
                query: typed,
                clipboardOnly: true,
                snippetsDrillDown: snippetsDrillDown
            )
            resultsGeneration = current
            selection = rowIDs.first
            phase = .instant
            onFinalResults?()
            return
        }

        // Focused Tahoe-style Quick Browse Modes (`⌘1` Apps, `⌘2` Files, `⌘3` Actions, `⌘4` Clipboard)
        if let browse = quickBrowseMode {
            isCode = false
            if browse == .files {
                instantEntries = []
                if typed.isEmpty {
                    results = .empty
                    selection = nil
                    resultsGeneration = current
                    phase = .instant
                    ftsTask = Task {
                        let recent = await engine.recentFiles(limit: 30)
                        guard !Task.isCancelled, current == generation else { return }
                        latestLocalHits = recent
                        ftsDoneGeneration = current
                        spotlightDoneGeneration = current
                        dictionaryDoneGeneration = current
                        show(recent, query: "", phase: .instant, forGeneration: current)
                        onFinalResults?()
                    }
                    return
                }
                // Non-empty filter in Files browse mode: search local FTS5 + Spotlight files only
                results = .empty
                resultsGeneration = current
                selection = nil
                phase = .instant
                let parsed = QueryFilterParser.parse(typed)
                let highlightQuery = parsed.freeText.isEmpty ? typed : parsed.freeText
                let shouldRunSpotlight = model.settings.spotlightFallbackEnabled
                    && (parsed.hasMetadataFilters || parsed.freeText.count >= 2)
                if !shouldRunSpotlight { spotlightDoneGeneration = current }
                dictionaryDoneGeneration = current
                ftsTask = Task {
                    let hits = await engine.search(typed, vector: nil, prefixLast: true, kinds: nil, code: false)
                    guard !Task.isCancelled, current == generation else { return }
                    latestLocalHits = hits
                    ftsDoneGeneration = current
                    let merged = SpotlightMetadataBridge.merge(local: latestLocalHits, spotlight: latestSpotlightHits, limit: 40)
                    show(merged, query: highlightQuery, phase: .instant, forGeneration: current, preserveValidSelection: !latestSpotlightHits.isEmpty)
                    if spotlightDoneGeneration == current { onFinalResults?() }
                }
                if shouldRunSpotlight {
                    spotlightTask = Task {
                        let spotlightHits = await engine.searchSpotlight(typed, kinds: nil, limit: 30, timeoutMs: 250)
                        guard !Task.isCancelled, current == generation else { return }
                        latestSpotlightHits = spotlightHits
                        spotlightDoneGeneration = current
                        let merged = SpotlightMetadataBridge.merge(local: latestLocalHits, spotlight: latestSpotlightHits, limit: 40)
                        show(merged, query: highlightQuery, phase: .instant, forGeneration: current, preserveValidSelection: true)
                        if ftsDoneGeneration == current { onFinalResults?() }
                    }
                }
                return
            }

            results = .empty
            instantEntries = launcher.evaluateInstant(
                query: typed,
                clipboardOnly: false,
                snippetsDrillDown: snippetsDrillDown,
                browseMode: browse
            )
            resultsGeneration = current
            selection = rowIDs.first
            phase = .instant
            onFinalResults?()
            return
        }

        let codeText = CodeQuery.text(of: typed)
        isCode = (scope == .code) || (codeText != nil)
        let code = isCode
        let explicitSemantic = Self.isExplicitSemanticQuery(typed)
        let text = Self.stripSemanticPrefix(codeText ?? typed)
        let kinds: Set<FileKind>? = code ? nil : scope?.kinds

        guard !typed.isEmpty else {
            instantEntries = []
            results = .empty
            selection = nil
            resultsGeneration = current
            phase = .empty
            return
        }

        if code, !model.hasCode || text.isEmpty {
            instantEntries = []
            results = .empty
            selection = nil
            resultsGeneration = current
            phase = model.hasCode ? .codeHint : .codeOff
            return
        }

        // LANE 1: Synchronous in-memory Instant Provider Bus (<15 ms, zero worker spawn!)
        // Clear previous file results immediately so stale file rows are never actionable while async FTS5 runs.
        let parsedQuery = QueryFilterParser.parse(text)
        let highlightQuery = parsedQuery.freeText.isEmpty ? text : parsedQuery.freeText
        results = .empty
        if scope == nil && !code && !explicitSemantic && !parsedQuery.hasMetadataFilters {
            instantEntries = launcher.evaluateInstant(query: query, clipboardOnly: false)
        } else {
            instantEntries = []
        }
        resultsGeneration = current
        let firstID = rowIDs.first
        if let firstID {
            selection = firstID
            phase = .instant
        } else {
            selection = nil
        }

        // Dedicated exclusive instant prefixes (clip:, cb , ipa:/ipa , sym:/sym , snip:/snip , win:/win , path, dictionary) never touch FTS5 or worker.
        if scope == nil && !code && Self.isDedicatedInstantPrefix(query) {
            results = .empty
            if let explicitWord = launcher.explicitDictionaryWord(for: query) {
                if instantEntries.isEmpty, NativeDictionary.cachedLookup(explicitWord) == .notCached {
                    phase = .instant
                    dictionaryTask = Task {
                        let entry = await NativeDictionary.lookupAsync(explicitWord)
                        guard !Task.isCancelled, current == generation else { return }
                        dictionaryDoneGeneration = current
                        if let entry {
                            instantEntries = [.dictionary(entry)]
                            selection = rowIDs.first
                        }
                        phase = .instant
                        onFinalResults?()
                    }
                    return
                }
            }
            dictionaryDoneGeneration = current
            selection = rowIDs.first
            phase = .instant
            onFinalResults?()
            return
        }

        // LANE 1B: Non-blocking Zero-Prefix Inline Dictionary lookup on cache miss (ranked below Apps/Commands).
        let shouldRunSemantic = ((scope != nil) || code || explicitSemantic) && !parsedQuery.isFilterOnly
        let shouldRunSpotlight = !code
            && model.settings.spotlightFallbackEnabled
            && (parsedQuery.hasMetadataFilters || parsedQuery.freeText.count >= 2)
        if !shouldRunSpotlight {
            spotlightDoneGeneration = current
        }

        var startedAsyncDictionary = false
        if scope == nil && !code && !explicitSemantic && !parsedQuery.hasMetadataFilters,
           let dictCandidate = launcher.inlineDictionaryCandidate(for: typed, instantEntries: instantEntries),
           NativeDictionary.cachedLookup(dictCandidate) == .notCached {
            startedAsyncDictionary = true
            dictionaryTask = Task {
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled, current == generation else { return }
                let entry = await NativeDictionary.lookupAsync(dictCandidate)
                guard !Task.isCancelled, current == generation else { return }
                dictionaryDoneGeneration = current
                if let entry {
                    let alreadyPresent = instantEntries.contains {
                        if case .dictionary = $0 { return true }
                        return false
                    }
                    if !alreadyPresent {
                        let dictPanelEntry = PanelEntry.dictionary(entry)
                        instantEntries.append(dictPanelEntry)
                        // Never steal focus from a higher-ranked App/Settings/Command/File row or user navigation;
                        // promote Dictionary to selected when nothing higher is selected (or only fallback web search).
                        if !navigated {
                            let currentSelectionIsHigher = selection != nil
                                && !(selection?.hasPrefix("web:") ?? false)
                                && rowIDs.contains(where: { $0 == selection })
                            if !currentSelectionIsHigher {
                                selection = dictPanelEntry.id
                            }
                        }
                        if phase == .empty {
                            phase = .instant
                        }
                    }
                }
                if !shouldRunSemantic && ftsDoneGeneration == current && spotlightDoneGeneration == current {
                    onFinalResults?()
                }
            }
        }
        if !startedAsyncDictionary {
            dictionaryDoneGeneration = current
        }

        ftsTask = Task {
            let started = Date()
            let hits = await engine.search(text, vector: nil, prefixLast: true, kinds: kinds, code: code)
            guard !Task.isCancelled, current == generation, finalGeneration != current else { return }
            latestLocalHits = hits
            ftsDoneGeneration = current
            let merged = SpotlightMetadataBridge.merge(local: latestLocalHits, spotlight: latestSpotlightHits, limit: 40)
            show(
                merged,
                query: highlightQuery,
                phase: shouldRunSemantic ? .words : .instant,
                forGeneration: current,
                preserveValidSelection: !latestSpotlightHits.isEmpty || !instantEntries.isEmpty
            )
            log("search \"\(typed)\": words \(hits.count) hits in \(ms(since: started))")
            if !shouldRunSemantic && spotlightDoneGeneration == current && dictionaryDoneGeneration == current {
                onFinalResults?()
            }
        }

        // LANE 2B: Async cancellable whole-Mac Spotlight (`MDQuery`) bridge with strict timeout & deduplication.
        if shouldRunSpotlight {
            spotlightTask = Task {
                if !parsedQuery.hasMetadataFilters {
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled, current == generation else { return }
                }
                let started = Date()
                let spotlightHits = await engine.searchSpotlight(text, kinds: kinds, limit: 30, timeoutMs: 250)
                guard !Task.isCancelled, current == generation else { return }
                latestSpotlightHits = spotlightHits
                spotlightDoneGeneration = current
                let merged = SpotlightMetadataBridge.merge(local: latestLocalHits, spotlight: latestSpotlightHits, limit: 40)
                let nextPhase: SearchPhase = (finalGeneration == current)
                    ? self.phase
                    : (shouldRunSemantic ? .words : .instant)
                show(
                    merged,
                    query: highlightQuery,
                    phase: nextPhase,
                    forGeneration: current,
                    preserveValidSelection: true
                )
                log("search \"\(typed)\": spotlight \(spotlightHits.count) hits in \(ms(since: started))")
                if !shouldRunSemantic && ftsDoneGeneration == current && dictionaryDoneGeneration == current {
                    onFinalResults?()
                }
            }
        }

        // LANE 3 (Explicit Semantic ONLY): prewarm + embed ONLY when explicitly requested via scope orb,
        // `sem:` / `? ` prefix, or `code:`. Plain app launches & calculations NEVER spawn `perglasses worker`!
        if shouldRunSemantic {
            startSemanticLane(text: text, typed: typed, kinds: kinds, code: code, current: current)
        }
    }

    private func startSemanticLane(text: String, typed: String, kinds: Set<FileKind>?, code: Bool, current: Int) {
        meaningTask?.cancel()
        engine.prewarm()
        engine.embedAhead(text, code: code)
        let showAt = ContinuousClock.now + Self.typingPause
        meaningTask = Task {
            let embedStarted = Date()
            let vector = await engine.embedQuery(text, code: code)
            guard !Task.isCancelled, current == generation else { return }
            let searchStarted = Date()
            let hits = await engine.search(text, vector: vector, prefixLast: false, kinds: kinds, code: code)
            let searched = Date()
            try? await Task.sleep(until: showAt, tolerance: .milliseconds(1), clock: .continuous)
            guard !Task.isCancelled, current == generation else { return }
            finalGeneration = current
            latestLocalHits = hits
            let merged = code
                ? hits
                : SpotlightMetadataBridge.merge(local: latestLocalHits, spotlight: latestSpotlightHits, limit: 40)
            let parsed = QueryFilterParser.parse(text)
            let highlightQuery = parsed.freeText.isEmpty ? text : parsed.freeText
            show(merged, query: highlightQuery, phase: vector == nil ? .wordsOnly : .meaning, forGeneration: current)
            let shown = Date(), keystroke = typedAt
            log("search \"\(typed)\": \(vector == nil ? "words only" : "meaning") \(hits.count) hits "
                + "(\(results.strongRows.count) strong) · embed \(ms(since: embedStarted, until: searchStarted)) · "
                + "search \(ms(since: searchStarted, until: searched)) · shown \(ms(since: keystroke, until: shown))")
            onFinalResults?()
        }
    }

    private func show(
        _ hits: [SearchHit],
        query: String,
        phase: SearchPhase,
        forGeneration: Int,
        preserveValidSelection: Bool = false
    ) {
        resultsGeneration = forGeneration
        let rankedHits = rerankFileHitsWithQueryAffinity(hits)
        results = ResultSet(rankedHits, query: query, rowsPerGroup: isCode ? Self.rowsPerGroup * 3 : Self.rowsPerGroup)
        if !navigated { showWeaker = false }
        let ids = rowIDs
        let keepExisting = (navigated || preserveValidSelection)
            && selection != nil
            && ids.contains(where: { $0 == selection })
        if !keepExisting {
            selection = ids.first
        }
        self.phase = phase
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
    }

    private func rerankFileHitsWithQueryAffinity(_ hits: [SearchHit]) -> [SearchHit] {
        guard !isCode, mode == .unified, hits.count > 1, let frecency = launcher.frecency else { return hits }
        let activeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !activeQuery.isEmpty else { return hits }
        let annotated = hits.enumerated().map { index, hit -> (index: Int, hit: SearchHit, affinity: Double) in
            let canonicalPath = URL(fileURLWithPath: hit.path).standardizedFileURL.path
            let affinity = frecency.queryAffinityScore(for: "file:\(canonicalPath)", query: activeQuery)
            return (index, hit, affinity)
        }
        guard annotated.contains(where: { $0.affinity > 0 }) else { return hits }
        return annotated.sorted { lhs, rhs in
            if lhs.affinity != rhs.affinity { return lhs.affinity > rhs.affinity }
            return lhs.index < rhs.index
        }.map(\.hit)
    }

    func toggleWeaker() {
        showWeaker.toggle()
        selection = Self.weakerToggle
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.owns(event) else { return event }
            return self.handle(event) ? nil : event
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let held = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
            if self.isCommandHeld != held { self.isCommandHeld = held }
            return event
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let field, event.window === field.window else { return event }
            if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { navigated = false }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        if let window {
            panelResignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isPreviewing else { return }
                    let elapsed = Date().timeIntervalSince(self.shownAt)
                    if elapsed >= 0.25 {
                        self.hide()
                    } else {
                        // Recheck the same presentation after the 250ms first-show focus grace period
                        // so an early focus loss to another app cannot leave the nonactivating panel stuck open.
                        let capturedID = self.presentationID
                        let delay = max(0.05, 0.26 - elapsed)
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self,
                                  self.presentationID == capturedID,
                                  self.isVisible,
                                  !self.isPreviewing,
                                  self.window?.isKeyWindow == false else { return }
                            self.hide()
                        }
                    }
                }
            }
        }
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window, window !== self.window, !(window is QLPreviewPanel) else { return }
                if Date().timeIntervalSince(self.shownAt) < 0.5 {
                    self.window?.makeKey()
                } else {
                    self.hide()
                }
            }
        }
    }

    private func removeKeyMonitor() {
        for monitor in [keyMonitor, flagsMonitor, mouseMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        flagsMonitor = nil
        mouseMonitor = nil
        if isCommandHeld { isCommandHeld = false }
        for observer in [resignObserver, panelResignKeyObserver, keyWindowObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        resignObserver = nil
        panelResignKeyObserver = nil
        keyWindowObserver = nil
    }

    private func owns(_ event: NSEvent) -> Bool {
        if event.window === window { return true }
        guard QLPreviewPanel.sharedPreviewPanelExists(), let preview = QLPreviewPanel.shared() else { return false }
        return event.window === preview && preview.dataSource === window
    }

    private func handle(_ event: NSEvent) -> Bool {
        if (field?.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        if [36, 76, 49, 123, 124, 125, 126].contains(event.keyCode),
           let responder = window?.firstResponder,
           isNonSearchInteractiveFocus(responder) {
            return false
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        switch event.keyCode {
        case 53:  // Esc
            if previewing {
                QLPreviewPanel.shared().orderOut(nil)
            } else if case .largeType = mode {
                mode = .unified
            } else if case .actions = mode {
                mode = .unified
                pendingConfirmAction = nil
            } else if mode == .synthesis {
                synthesisTask?.cancel()
                if showingPromoteStrip {
                    showingPromoteStrip = false
                } else {
                    mode = .unified
                    synthesisResult = nil
                    isSynthesizing = false
                    dismiss()
                }
            } else if (mode == .clipboard || quickBrowseMode == .clipboard) && snippetsDrillDown {
                exitSnippetsDrillDown()
            } else if pendingConfirmCommand != nil {
                pendingConfirmCommand = nil
                flash(L10n.tr("Cancelled"))
            } else if quickBrowseMode != nil {
                setQuickBrowseMode(nil)
            } else {
                dismiss()
            }
            return true
        case 51 where modifiers.isEmpty && query.isEmpty && quickBrowseMode != nil:  // Backspace on empty browse mode returns to All
            setQuickBrowseMode(nil)
            return true
        case 48 where modifiers.isEmpty:  // Tab: contextual path completion / keyword expansion / Action Palette
            return handleTabKey()
        case 125, 126:  // ↓ ↑
            guard modifiers.isEmpty else { return false }
            moveSelection(by: event.keyCode == 125 ? 1 : -1)
            navigated = true
            return true
        case 124:  // → drill into Path Nav directory
            guard modifiers.isEmpty, case let .path(entry) = selectedEntry, entry.isDirectory else { return false }
            let next = tildePath(entry.url.path)
            query = next.hasSuffix("/") ? next : next + "/"
            return true
        case 36, 76:  // ↩, enter (ignore key-repeat so holding Return never bypasses double-confirm!)
            if event.isARepeat { return true }
            if mode == .synthesis {
                if modifiers == .command {
                    beginPromoteSynthesizedRecipe()
                } else if modifiers.isEmpty {
                    if showingPromoteStrip {
                        commitPromoteSynthesizedRecipe()
                    } else {
                        runSynthesizedRecipeOnce()
                    }
                } else {
                    return false
                }
                return true
            }
            if case .actions = mode, modifiers.isEmpty {
                performSelectedAction()
            } else if selection == Self.weakerToggle, modifiers.isEmpty {
                toggleWeaker()
            } else if modifiers == .control {
                openQuickWebSearch(aiMode: false)
            } else if modifiers == .option {
                openQuickWebSearch(aiMode: true)
            } else if modifiers == .shift {
                if case let .conversion(res) = selectedEntry {
                    copyConversionRaw(res)
                } else {
                    triggerSemanticSearch()
                }
            } else if modifiers == .command {
                if selectedEntry?.fileURL != nil {
                    revealSelected()
                } else {
                    enterSynthesisMode()
                }
            } else if modifiers.isEmpty {
                if Self.stripDeepPrefix(query) != nil {
                    promoteToDeepSearch()
                } else {
                    openSelected()
                }
            } else {
                return false
            }
            return true
        case 35 where modifiers == .command && mode == .synthesis:  // ⌘P Promote to Reflex
            if showingPromoteStrip {
                commitPromoteSynthesizedRecipe()
            } else {
                beginPromoteSynthesizedRecipe()
            }
            return true
        case 6 where modifiers == [.command, .shift]:  // ⇧⌘Z Undo Last Recipe
            undoLastRecipe()
            return true
        case 40 where modifiers == .command:  // ⌘K Action Palette
            toggleActionPalette()
            return true
        case 15 where modifiers == .command:  // ⌘R Reveal in Finder
            if selectedEntry?.fileURL != nil {
                revealSelected()
                return true
            }
            return false
        case 37 where modifiers == .command:  // ⌘L Large Type or Copy Link
            triggerLargeTypeOrCopyLink()
            return true
        case 12 where modifiers == .command:  // ⌘Q: quit selected running app if applicable, else hide panel (never quit Perglasses)
            if case let .app(item, true) = selectedEntry, let bundleID = item.bundleID {
                quitApp(bundleID: bundleID, name: item.name)
            } else {
                hide()
            }
            return true
        case 0 where modifiers == .command:  // ⌘A Select All inside focused editor
            activeTextEditor()?.selectAll(nil)
            return true
        case 9 where modifiers == .command:  // ⌘V Paste inside focused editor
            activeTextEditor()?.paste(nil)
            return true
        case 7 where modifiers == .command:  // ⌘X Cut inside focused editor
            activeTextEditor()?.cut(nil)
            return true
        case 6 where modifiers == .command:  // ⌘Z Undo inside focused editor
            activeTextEditor()?.undoManager?.undo()
            return true
        case 46 where modifiers == .command && mode == .clipboard:  // ⌘M fastAppend merge
            mergeLatestClipboard()
            return true
        case 49 where modifiers.isEmpty && (navigated || previewing) && selection != nil:  // Space
            if selection == Self.weakerToggle { toggleWeaker() } else { toggleQuickLook() }
            return true
        case 16 where modifiers == .command:  // ⌘Y
            toggleQuickLook()
            return true
        case 18 where modifiers == .command:  // ⌘1: Apps browse mode / All / Clipboard row 1
            handleCommandDigit(1)
            return true
        case 19 where modifiers == .command:  // ⌘2: Files browse mode / Images / Clipboard row 2
            handleCommandDigit(2)
            return true
        case 20 where modifiers == .command:  // ⌘3: Actions browse mode / Documents / Clipboard row 3
            handleCommandDigit(3)
            return true
        case 21 where modifiers == .command:  // ⌘4: Clipboard browse mode / Video / Clipboard row 4
            handleCommandDigit(4)
            return true
        case 23 where modifiers == .command:  // ⌘5: Audio (or row 5 in clipboard mode)
            if mode == .clipboard { activateClipboardIndex(4) } else { toggleScope(.audio) }
            return true
        case 22 where modifiers == .command:  // ⌘6: Code (or row 6 in clipboard mode)
            if mode == .clipboard {
                activateClipboardIndex(5)
                return true
            }
            guard model.hasCode else { return false }
            toggleScope(.code)
            return true
        case 26 where modifiers == .command && mode == .clipboard:  // ⌘7: row 7 in clipboard mode
            activateClipboardIndex(6)
            return true
        case 28 where modifiers == .command && mode == .clipboard:  // ⌘8: row 8 in clipboard mode
            activateClipboardIndex(7)
            return true
        case 25 where modifiers == .command && mode == .clipboard:  // ⌘9: row 9 in clipboard mode
            activateClipboardIndex(8)
            return true
        case 31 where modifiers == .command:  // ⌘O
            openInWindow()
            return true
        case 2 where modifiers == [.command, .option]:  // ⌥⌘D: Deep Search
            promoteToDeepSearch()
            return true
        case 17 where modifiers == .command && selectedEntry?.resultRow != nil:  // ⌘T: Talk to Result in Gravitas
            talkToSelectedResultInGravitas()
            return true
        case 8 where modifiers == .command:
            let editor = activeTextEditor()
            let textSelected = (editor?.selectedRange.length ?? 0) > 0
            if textSelected, !navigated || editor !== field?.currentEditor() {
                editor?.copy(nil)
                return true
            }
            copySelected()
            return true
        default:
            return false
        }
    }

    private func handleCommandDigit(_ digit: Int) {
        let action = QuickBrowseModeStateMachine.resolveCommandDigit(
            digit,
            isDedicatedClipboardMode: mode == .clipboard,
            activeMediaScope: scope != nil || isCode,
            currentBrowseMode: quickBrowseMode,
            queryIsEmpty: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
        switch action {
        case let .setBrowseMode(next):
            setQuickBrowseMode(next)
        case let .delegateToClipboardQuickPaste(index):
            activateClipboardIndex(index)
        case .delegateToMediaScope:
            switch digit {
            case 1: setScope(nil)
            case 2: toggleScope(.images)
            case 3: toggleScope(.documents)
            case 4: toggleScope(.video)
            default: break
            }
        }
    }

    private func handleTabKey() -> Bool {
        if case .largeType = mode {
            mode = .unified
            return true
        }
        guard mode == .unified || mode == .clipboard || {
            if case .actions = mode { return true }
            return false
        }() else {
            return false
        }
        let isActionsOpen: Bool = {
            if case .actions = mode { return true }
            return false
        }()
        let pathTilde: String?
        let pathIsDir: Bool
        if case let .path(entry) = selectedEntry {
            pathTilde = tildePath(entry.url.path)
            pathIsDir = entry.isDirectory
        } else {
            pathTilde = nil
            pathIsDir = false
        }
        let extraKeywords = Set(
            launcher.dataStore.webSearches.map { $0.keyword.lowercased() }
                + launcher.dataStore.webSearches.flatMap { $0.aliases.map { $0.lowercased() } }
        )
        let outcome = ContextualTabPlanner.plan(
            rawQuery: query,
            isActionPaletteOpen: isActionsOpen,
            hasSelectedEntryWithActions: !(selectedEntry?.paletteActions.isEmpty ?? true),
            navigatedIntoResults: navigated,
            selectedPathTildeString: pathTilde,
            selectedPathIsDirectory: pathIsDir,
            extraKeywords: extraKeywords
        )
        switch outcome {
        case .closeActionPalette, .openActionPalette:
            toggleActionPalette()
            return true
        case let .autocompleteQuery(next):
            query = next
            if let editor = field?.currentEditor() {
                editor.selectedRange = NSRange(location: (next as NSString).length, length: 0)
            }
            return true
        case .noOp:
            return false
        }
    }

    func triggerLargeTypeOrCopyLink() {
        if case .largeType = mode {
            mode = .unified
            return
        }
        guard let entry = selectedEntry else { return }
        if let linkURL = entry.copyLinkURL {
            writeTextToPasteboard(linkURL.absoluteString)
            flash(L10n.tr("Copied link"))
            return
        }
        if let payload = entry.largeTypePayload {
            mode = .largeType(title: payload.title, body: payload.body)
        }
    }

    private func activeTextEditor() -> NSText? {
        if let text = window?.firstResponder as? NSText { return text }
        if let tf = window?.firstResponder as? NSTextField, let editor = tf.currentEditor() { return editor }
        return field?.currentEditor()
    }

    private func isNonSearchInteractiveFocus(_ responder: NSResponder) -> Bool {
        if responder === window || responder === window?.contentView { return false }
        if responder === field || responder === field?.currentEditor() { return false }
        if let field, let view = responder as? NSView, view.isDescendant(of: field) { return false }
        if responder is NSScrollView || responder is NSClipView || responder is NSTextView { return false }
        return true
    }

    func moveSelection(by step: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        if case .actions = mode {
            let index = actionSelection.flatMap { ids.firstIndex(of: $0) } ?? -1
            actionSelection = ids[max(0, min(ids.count - 1, index + step))]
            pendingConfirmAction = nil
            return
        }
        let index = selection.flatMap { ids.firstIndex(of: $0) } ?? -1
        selection = ids[max(0, min(ids.count - 1, index + step))]
        pendingConfirmCommand = nil
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
    }

    func select(_ row: ResultRow) {
        selection = row.id
        navigated = true
    }

    func selectEntry(_ entry: PanelEntry) {
        selection = entry.id
        navigated = true
        pendingConfirmCommand = nil
    }

    func selectAction(_ action: PanelAction) {
        actionSelection = action.id
        pendingConfirmAction = nil
    }

    // MARK: Actions

    /// Instant zero-navigation web search: `⌃↩` (Google) or `⌥↩` (Google AI Mode `udm=50`) on any non-empty query.
    func openQuickWebSearch(aiMode: Bool) {
        guard launcher.pluginStore.isPackEnabled(.webSearch) else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let resolved = launcher.dataStore.quickWebSearchURL(for: trimmed, aiMode: aiMode) else { return }
        openURLActivating(resolved.url)
        hide()
    }

    func openSelected() {
        guard resultsGeneration == generation, let entry = selectedEntry else { return }
        let activeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let frecencyQuery: String? = (mode == .unified && !activeQuery.isEmpty) ? activeQuery : nil
        switch entry {
        case let .app(item, _):
            launcher.frecency?.recordUse(of: item.id, query: frecencyQuery)
            if item.isSystemSetting {
                openURLActivating(
                    item.url,
                    preferredBundleID: "com.apple.systempreferences",
                    fallbackAppPath: "/System/Applications/System Settings.app"
                )
            } else {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: item.url, configuration: config)
            }
            hide()
        case let .menuCommand(cmd):
            launcher.menuBarCatalog.invoke(cmd, hidePanel: { [weak self] in self?.hide() }) { ok, msg in
                log("menubar invoke (\(cmd.appName) · \(cmd.fullBreadcrumbDisplay)): \(ok ? "ok" : "failed") — \(msg)")
            }
        case let .shortcut(match):
            launcher.frecency?.recordUse(of: match.item.id)
            hide()
            launcher.shortcutsCatalog.run(match) { result in
                if result.succeeded {
                    log("shortcut \"\(match.item.name)\": completed")
                } else {
                    log("shortcut \"\(match.item.name)\": failed — \(result.errorMessage ?? "unknown error")")
                }
            }
        case let .calculation(res):
            writeTextToPasteboard(res.formattedValue)
            flash(L10n.fmt("Copied %@", L10n.ltr(res.formattedValue)))
        case let .conversion(res):
            writeTextToPasteboard(res.formattedValue)
            flash(L10n.fmt("Copied %@", L10n.ltr(res.formattedValue)))
        case .allSnippets:
            snippetsDrillDown = true
            query = ""
            queryChanged()
        case let .clipboard(item):
            pasteClipboardItem(item)
        case let .snippet(item):
            launcher.frecency?.recordUse(of: "snip:\(item.id)", query: frecencyQuery)
            pasteSnippet(item)
        case let .recipe(recipe, arg, _):
            if !recipe.isApproved || recipe.computedTier() >= .t2DestructiveOrExternal {
                presentRecipeConfirmation(recipe, context: capturedContext)
                return
            }
            launcher.frecency?.recordUse(of: "recipe:\(recipe.id)", query: frecencyQuery)
            let ctx = capturedContext
            let token = launcher.gestureIssuer.issue(forRecipeID: recipe.id)
            hide()
            Task {
                do {
                    let report = try await launcher.recipeExecutor.execute(
                        recipe: recipe,
                        context: ctx,
                        token: token,
                        queryArgument: arg
                    )
                    log("recipe \(recipe.id): completed \(report.stepsExecuted) step(s)")
                } catch {
                    log("recipe \(recipe.id): execution failed")
                }
            }
        case let .symbol(item):
            launcher.autoPaste.pasteText(
                item.glyph,
                autoPaste: true,
                clipboardMonitor: launcher.clipboardMonitor,
                hidePanel: { [weak self] in self?.hide() }
            ) { [weak self] outcome in
                if outcome == .copiedOnlyNoAccessibility {
                    self?.flash(L10n.fmt("Copied %@", item.glyph))
                }
            }
        case let .action(act, arg):
            launcher.frecency?.recordUse(of: "action:\(act.id)", query: frecencyQuery)
            launcher.executeAction(
                act,
                argument: arg,
                hidePanel: { [weak self] in self?.hide() },
                openPicker: { [weak self] picker in self?.app.openPicker(named: picker) },
                feedback: { [weak self] msg in self?.flash(msg) }
            )
        case let .windowAction(winAction):
            launcher.frecency?.recordUse(of: "win:\(winAction.rawValue)", query: frecencyQuery)
            let target = launcher.autoPaste.targetApplication
            hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                let msg = self.launcher.windowManager.perform(winAction, targetApp: target)
                log("window command \(winAction.rawValue): \(msg)")
            }
        case let .openWindow(openWin):
            launcher.frecency?.recordUse(of: openWin.id, query: frecencyQuery)
            launcher.windowSwitcher.raiseWindow(openWin, hidePanel: { [weak self] in self?.hide() })
        case let .audioOutput(device):
            let capturedPresentation = presentationID
            let capturedGeneration = generation
            launcher.audioDevices.selectOutputDevice(device) { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.launcher.frecency?.recordUse(of: "audio:\(device.uid)", query: frecencyQuery)
                }
                guard self.isVisible,
                      self.presentationID == capturedPresentation,
                      self.generation == capturedGeneration,
                      self.pendingConfirmCommand == nil,
                      self.pendingConfirmAction == nil else {
                    return
                }
                if ok {
                    self.refreshInstantProviders()
                    self.flash(L10n.fmt("Audio output switched to %@", device.name))
                } else {
                    self.flash(L10n.fmt("Could not switch audio output to %@", device.name))
                }
            }
        case let .command(cmd):
            if cmd.kind.requiresDoubleConfirm, pendingConfirmCommand != cmd.kind {
                pendingConfirmCommand = cmd.kind
                flash(L10n.fmt("Press Return again to confirm %@", cmd.title))
                return
            }
            pendingConfirmCommand = nil
            launcher.frecency?.recordUse(of: cmd.id, query: frecencyQuery)
            let keepPanelOpenForFeedback: Set<SystemCommandKind> = [
                .keepAwake, .toggleMute, .volumeUp, .volumeDown, .setVolume, .copyIPAddress, .copyMacOSVersion,
            ]
            let keepOpen = keepPanelOpenForFeedback.contains(cmd.kind)
            let capturedPresentation = presentationID
            let capturedGeneration = generation
            launcher.executeCommand(cmd) { [weak self] msg in
                guard let self else { return }
                guard self.isVisible,
                      self.presentationID == capturedPresentation,
                      self.generation == capturedGeneration,
                      self.pendingConfirmCommand == nil,
                      self.pendingConfirmAction == nil else {
                    return
                }
                self.flash(msg)
                if keepOpen {
                    self.refreshInstantProviders()
                }
            }
            if !keepOpen {
                hide()
            }
        case let .webSearch(match):
            openURLActivating(match.url)
            hide()
        case let .dictionary(dict):
            openDictionaryApp(dict)
        case let .contact(person):
            launcher.frecency?.recordUse(of: "contact:\(person.id)", query: frecencyQuery)
            openContact(person)
        case let .calendarEvent(ev):
            if let meeting = ev.meetingLink {
                joinMeeting(meeting)
            } else {
                openCalendarApp(ev)
            }
        case let .reminder(rem):
            toggleReminder(rem)
        case let .createReminder(cmd):
            createQuickReminder(cmd)
        case let .browserTab(tab):
            launcher.frecency?.recordUse(of: "tab:\(tab.normalizedURLKey)", query: frecencyQuery)
            activateBrowserTab(tab)
        case let .browserBookmark(bm):
            launcher.frecency?.recordUse(of: "bm:\(bm.normalizedURLKey)", query: frecencyQuery)
            openURLActivating(bm.url, preferredBundleID: bm.browser.bundleID)
            hide()
        case let .path(pathEntry):
            if pathEntry.isDirectory {
                let next = tildePath(pathEntry.url.path)
                query = next.hasSuffix("/") ? next : next + "/"
            } else {
                launcher.frecency?.recordUse(of: "file:\(pathEntry.url.standardizedFileURL.path)", query: frecencyQuery)
                NSWorkspace.shared.open(pathEntry.url)
                hide()
            }
        case let .textTransform(res):
            writeTextToPasteboard(res.output)
            flash(L10n.fmt("Copied %@", res.title))
            hide()
        case let .scriptResult(script):
            flash(L10n.fmt("Running %@…", script.manifest.title))
            launcher.runHumanScript(script) { [weak self] output in
                DispatchQueue.main.async {
                    self?.writeTextToPasteboard(output)
                    self?.flash(output)
                }
            }
        case let .file(row):
            launcher.frecency?.recordUse(of: "file:\(row.url.standardizedFileURL.path)", query: frecencyQuery)
            engine.open(row)
            hide()
        }
    }

    func performSelectedAction() {
        guard case let .actions(target) = mode, let action = selectedAction else { return }
        if action.requiresConfirm, pendingConfirmAction != action.kind {
            pendingConfirmAction = action.kind
            flash(L10n.fmt("Press Return again to confirm %@", action.title))
            return
        }
        pendingConfirmAction = nil
        switch action.kind {
        case .open:
            mode = .unified
            openSelected()
        case .talkInGravitas:
            mode = .unified
            talkToSelectedResultInGravitas()
        case .reveal:
            if let url = target.fileURL {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                hide()
            }
        case .copyPath:
            if let url = target.fileURL {
                writeTextToPasteboard(url.path)
                flash(L10n.tr("Copied path"))
                mode = .unified
            }
        case .copyFile:
            if let url = target.fileURL {
                pasteboard.clearContents()
                pasteboard.writeObjects([url as NSURL])
                launcher.clipboardMonitor?.ignoreCurrentChange()
                flash(L10n.fmt("Copied %@", url.lastPathComponent))
                mode = .unified
            }
        case .copyValue:
            mode = .unified
            copySelected()
        case .copyLink:
            if let url = target.copyLinkURL {
                writeTextToPasteboard(url.absoluteString)
                flash(L10n.tr("Copied link"))
            }
            mode = .unified
        case .largeType:
            if let payload = target.largeTypePayload {
                mode = .largeType(title: payload.title, body: payload.body)
            } else {
                mode = .unified
            }
        case .openInTerminal:
            if let url = target.fileURL {
                launcher.openTerminal(at: url)
                hide()
            }
        case .quickLook:
            mode = .unified
            toggleQuickLook()
        case .moveToTrash:
            if let url = target.fileURL {
                try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                flash(L10n.fmt("Moved %@ to Trash", url.lastPathComponent))
                mode = .unified
                queryChanged()
            }
        case .quitApp:
            if case let .app(item, _) = target, let bid = item.bundleID {
                quitApp(bundleID: bid, name: item.name)
                mode = .unified
            }
        case .openInDictionary:
            if case let .dictionary(dict) = target {
                mode = .unified
                openDictionaryApp(dict)
            }
        case .copyDefinition:
            if case let .dictionary(dict) = target {
                writeTextToPasteboard(dict.definition)
                flash(L10n.fmt("Copied definition of “%@”", dict.headword))
                mode = .unified
            }
        case .copyContactEmail:
            if case let .contact(person) = target, let email = person.primaryEmail {
                copyText(email, label: L10n.fmt("Copied %@", L10n.ltr(email)))
                mode = .unified
            }
        case .copyContactPhone:
            if case let .contact(person) = target, let phone = person.primaryPhone {
                copyText(phone, label: L10n.fmt("Copied %@", L10n.ltr(phone)))
                mode = .unified
            }
        case .composeMail:
            if case let .contact(person) = target, let url = person.mailtoURL {
                openExternalURL(url)
            }
        case .startFaceTime:
            if case let .contact(person) = target, let url = person.faceTimeURL {
                openExternalURL(url)
            }
        case .sendMessage:
            if case let .contact(person) = target, let url = person.messagesURL {
                openExternalURL(url)
            }
        case .openContact:
            if case let .contact(person) = target {
                mode = .unified
                openContact(person)
            }
        case .joinMeeting:
            if case let .calendarEvent(ev) = target, let meeting = ev.meetingLink {
                mode = .unified
                joinMeeting(meeting)
            }
        case .copyMeetingLink:
            if case let .calendarEvent(ev) = target, let meeting = ev.meetingLink {
                copyText(meeting.url.absoluteString, label: L10n.fmt("Copied %@ link", meeting.providerName))
                mode = .unified
            }
        case .openInCalendar:
            if case let .calendarEvent(ev) = target {
                mode = .unified
                openCalendarApp(ev)
            }
        case .toggleReminder:
            if case let .reminder(rem) = target {
                mode = .unified
                toggleReminder(rem)
            }
        case .openInReminders:
            mode = .unified
            openRemindersApp()
        case .switchToTab:
            if case let .browserTab(tab) = target {
                mode = .unified
                activateBrowserTab(tab)
            }
        case .copyURL:
            if case let .browserTab(tab) = target {
                copyText(tab.url.absoluteString, label: L10n.tr("Copied URL"))
                mode = .unified
            } else if case let .browserBookmark(bm) = target {
                copyText(bm.url.absoluteString, label: L10n.tr("Copied URL"))
                mode = .unified
            }
        case .openURL:
            if case let .browserTab(tab) = target {
                openExternalURL(tab.url)
            } else if case let .browserBookmark(bm) = target {
                openExternalURL(bm.url)
            }
        }
    }

    func copyText(_ text: String, label: String) {
        writeTextToPasteboard(text)
        flash(label)
    }

    /// Opens a URL via modern LaunchServices with explicit foreground activation, preventing
    /// silent background-only or dropped opens when triggered from a non-activating LSUIElement panel.
    private func openURLActivating(
        _ url: URL,
        preferredBundleID: String? = nil,
        fallbackAppPath: String? = nil
    ) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        var targetAppURL: URL?
        if let preferredBundleID, !preferredBundleID.isEmpty {
            targetAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preferredBundleID)
        }
        if targetAppURL == nil, let fallbackAppPath, FileManager.default.fileExists(atPath: fallbackAppPath) {
            targetAppURL = URL(fileURLWithPath: fallbackAppPath)
        }

        if let appURL = targetAppURL {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { runningApp, error in
                if let error {
                    log("openURLActivating(\(url.scheme ?? "url")) via \(appURL.lastPathComponent) failed: \(error.localizedDescription); falling back")
                    DispatchQueue.main.async {
                        let fallbackConfig = NSWorkspace.OpenConfiguration()
                        fallbackConfig.activates = true
                        NSWorkspace.shared.open(url, configuration: fallbackConfig) { fallbackApp, fallbackErr in
                            if let fallbackErr {
                                log("openURLActivating fallback failed: \(fallbackErr.localizedDescription)")
                            } else {
                                fallbackApp?.activate()
                            }
                        }
                    }
                } else {
                    runningApp?.activate()
                }
            }
            return
        }

        NSWorkspace.shared.open(url, configuration: config) { runningApp, error in
            if let error {
                log("openURLActivating(\(url.scheme ?? "url")) failed: \(error.localizedDescription)")
            } else {
                runningApp?.activate()
            }
        }
    }

    func openExternalURL(_ url: URL) {
        openURLActivating(url)
        hide()
    }

    func openContact(_ person: ContactRecord) {
        if let url = person.contactsAppURL {
            openURLActivating(
                url,
                preferredBundleID: "com.apple.AddressBook",
                fallbackAppPath: "/System/Applications/Contacts.app"
            )
            hide()
        } else if let primary = person.primaryPhone ?? person.primaryEmail {
            writeTextToPasteboard(primary)
            flash(L10n.fmt("Copied %@", L10n.ltr(primary)))
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AddressBook") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            hide()
        }
    }

    func joinMeeting(_ meeting: MeetingJoinLink) {
        openURLActivating(meeting.url)
        flash(L10n.fmt("Joining %@…", meeting.providerName))
        hide()
    }

    func openCalendarApp(_ ev: CalendarEventRecord) {
        if let url = ev.eventURL {
            openURLActivating(
                url,
                preferredBundleID: "com.apple.iCal",
                fallbackAppPath: "/System/Applications/Calendar.app"
            )
            hide()
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            hide()
        }
    }

    func toggleReminder(_ rem: ReminderRecord) {
        let index = launcher.calendarRemindersIndex
        let reminderID = rem.id
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = index.toggleReminderCompleted(id: reminderID)
            await MainActor.run {
                guard let self else { return }
                switch outcome {
                case let .success(updated):
                    self.flash(updated.isCompleted
                        ? L10n.fmt("Completed “%@”", updated.title)
                        : L10n.fmt("Reopened “%@”", updated.title))
                    self.queryChanged()
                case let .failure(err):
                    self.flash(err.localizedDescription)
                }
            }
        }
    }

    func createQuickReminder(_ cmd: QuickReminderCommand) {
        let index = launcher.calendarRemindersIndex
        let title = cmd.title
        let dueDate = cmd.dueDate
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = index.createReminder(title: title, dueDate: dueDate)
            await MainActor.run {
                guard let self else { return }
                switch outcome {
                case let .success(created):
                    self.flash(L10n.fmt("Added reminder “%@”", created.title))
                    self.query = ""
                    self.hide()
                case let .failure(err):
                    self.flash(err.localizedDescription)
                }
            }
        }
    }

    func openRemindersApp() {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            hide()
        }
    }

    func activateBrowserTab(_ tab: BrowserTab) {
        let index = launcher.browserIndex
        let fallbackURL = tab.url
        let bundleID = tab.browser.bundleID
        hide()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let switched = index.activateTab(tab)
            if !switched {
                DispatchQueue.main.async {
                    self?.openURLActivating(fallbackURL, preferredBundleID: bundleID)
                }
            }
        }
    }

    func openDictionaryApp(_ dict: DictionaryEntry) {
        let resolvedURL = NativeDictionary.dictionaryAppURL(for: dict.headword)
            ?? NativeDictionary.dictionaryAppURL(for: dict.word)
            ?? dict.dictionaryAppURL
        if let url = resolvedURL {
            openURLActivating(
                url,
                preferredBundleID: "com.apple.Dictionary",
                fallbackAppPath: "/System/Applications/Dictionary.app"
            )
            hide()
        } else {
            writeTextToPasteboard(dict.definition)
            flash(L10n.fmt("Copied definition of “%@”", dict.headword))
            hide()
        }
    }

    func revealSelected() {
        guard resultsGeneration == generation, let url = selectedEntry?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        hide()
    }

    func copySelected() {
        guard resultsGeneration == generation, let entry = selectedEntry else { return }
        switch entry {
        case let .file(row):
            pasteboard.clearContents()
            pasteboard.writeObjects([row.url as NSURL])
            launcher.clipboardMonitor?.ignoreCurrentChange()
            flash(L10n.fmt("Copied %@", row.name))
        case let .calculation(res):
            writeTextToPasteboard(res.formattedValue)
            flash(L10n.fmt("Copied %@", L10n.ltr(res.formattedValue)))
        case let .conversion(res):
            writeTextToPasteboard(res.formattedValue)
            flash(L10n.fmt("Copied %@", L10n.ltr(res.formattedValue)))
        case let .clipboard(item):
            restoreClipboardItem(item)
            flash(L10n.tr("Copied to clipboard"))
        case let .snippet(item):
            writeTextToPasteboard(item.content)
            flash(L10n.fmt("Copied %@", item.name))
        case let .symbol(item):
            writeTextToPasteboard(item.glyph)
            flash(L10n.fmt("Copied %@", item.glyph))
        case let .dictionary(dict):
            writeTextToPasteboard(dict.definition)
            flash(L10n.tr("Copied definition"))
        case let .contact(person):
            if let primary = person.primaryEmail ?? person.primaryPhone {
                writeTextToPasteboard(primary)
                flash(L10n.fmt("Copied %@", L10n.ltr(primary)))
            }
        case let .calendarEvent(ev):
            let copyVal = ev.meetingLink?.url.absoluteString ?? "\(ev.title) · \(ev.timeSummary())"
            writeTextToPasteboard(copyVal)
            flash(ev.meetingLink != nil ? L10n.tr("Copied meeting link") : L10n.tr("Copied event"))
        case let .reminder(rem):
            writeTextToPasteboard(rem.title)
            flash(L10n.tr("Copied reminder"))
        case let .browserTab(tab):
            writeTextToPasteboard(tab.url.absoluteString)
            flash(L10n.tr("Copied URL"))
        case let .browserBookmark(bm):
            writeTextToPasteboard(bm.url.absoluteString)
            flash(L10n.tr("Copied URL"))
        case let .textTransform(res):
            writeTextToPasteboard(res.output)
            flash(L10n.tr("Copied result"))
        case let .path(p):
            writeTextToPasteboard(p.url.path)
            flash(L10n.tr("Copied path"))
        case let .app(item, _):
            writeTextToPasteboard(item.url.path)
            flash(L10n.tr("Copied app path"))
        case let .webSearch(match):
            writeTextToPasteboard(match.url.absoluteString)
            flash(L10n.tr("Copied link"))
        case let .openWindow(win):
            writeTextToPasteboard(win.title)
            flash(L10n.tr("Copied window title"))
        case let .audioOutput(dev):
            writeTextToPasteboard(dev.name)
            flash(L10n.tr("Copied device name"))
        case let .command(cmd):
            writeTextToPasteboard(cmd.title)
            flash(L10n.tr("Copied command"))
        default:
            break
        }
    }

    private func activateClipboardIndex(_ index: Int) {
        let entries = allEntries
        guard index >= 0, index < entries.count else { return }
        let entry = entries[index]
        selection = entry.id
        openSelected()
    }

    private func pasteClipboardItem(_ item: ClipboardItem) {
        launcher.autoPaste.pasteClipboardItem(
            item,
            autoPaste: true,
            clipboardMonitor: launcher.clipboardMonitor,
            hidePanel: { [weak self] in self?.hide() }
        ) { [weak self] outcome in
            switch outcome {
            case .pasted:
                break
            case .copiedOnlyNoAccessibility:
                self?.flash(L10n.tr("Copied (enable Accessibility for Auto-Paste)"))
            case let .failed(msg):
                self?.flash(msg)
            }
        }
    }

    private func pasteSnippet(_ item: SnippetItem) {
        launcher.autoPaste.pasteText(
            item.content,
            autoPaste: item.autoPaste,
            clipboardMonitor: launcher.clipboardMonitor,
            hidePanel: { [weak self] in self?.hide() }
        ) { [weak self] outcome in
            switch outcome {
            case .pasted:
                break
            case .copiedOnlyNoAccessibility:
                self?.flash(L10n.fmt("Copied “%@” (enable Accessibility for Auto-Paste)", item.name))
            case let .failed(msg):
                self?.flash(msg)
            }
        }
    }

    func copyConversionRaw(_ res: ConversionResult) {
        writeTextToPasteboard(res.rawValue)
        flash(L10n.fmt("Copied %@", L10n.ltr(res.rawValue)))
    }

    private func writeTextToPasteboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        launcher.clipboardMonitor?.ignoreCurrentChange()
    }

    private func restoreClipboardItem(_ item: ClipboardItem) {
        switch item.kind {
        case .text:
            guard let text = item.text else { return }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            launcher.clipboardMonitor?.ignoreCurrentChange()
        case .fileURL:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else { return }
            pasteboard.clearContents()
            pasteboard.writeObjects(urls)
            launcher.clipboardMonitor?.ignoreCurrentChange()
        case .image:
            // Load image BEFORE clearing live clipboard so a missing/evicted blob never wipes user's clipboard!
            guard let path = item.blobPath, let img = NSImage(contentsOfFile: path) else {
                flash(L10n.tr("Image is no longer available"))
                return
            }
            pasteboard.clearContents()
            pasteboard.writeObjects([img])
            launcher.clipboardMonitor?.ignoreCurrentChange()
        }
    }

    private func mergeLatestClipboard() {
        guard case let .clipboard(item) = selectedEntry, item.kind == .text, let text = item.text else { return }
        if let merged = try? launcher.clipboard?.fastAppend(text, separator: "\n"), let body = merged.text {
            writeTextToPasteboard(body)
            flash(L10n.tr("Merged into latest clipboard item"))
            queryChanged()
        }
    }

    private func quitApp(bundleID: String, name: String) {
        for running in NSWorkspace.shared.runningApplications where running.bundleIdentifier == bundleID {
            running.terminate()
        }
        flash(L10n.fmt("Quitting %@…", name))
    }

    func openInWindow(_ kind: ResultGroupKind? = nil) {
        let text = query
        let resolvedKind = kind ?? scope?.windowKind
        hide()
        app.showSearchWindow(query: text, kind: resolvedKind)
    }

    func chooseFolders() {
        hide()
        app.chooseFolders()
    }

    func setUpCodeSearch() {
        hide()
        app.chooseCodeFolders()
    }

    func tryExample(_ text: String) {
        query = text
    }

    private func dismiss() {
        hide()
    }

    private func flash(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            note = nil
        }
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if hasCurrentResults, selectedEntry?.fileURL != nil {
            updateQuickLook()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func updateQuickLook() {
        window?.previewURL = selectedEntry?.fileURL
        QLPreviewPanel.shared().reloadData()
        if let row = selectedRow {
            QuickLookMoment.show(row, in: QLPreviewPanel.shared())
        }
    }

    // MARK: Window

    private(set) var resultsHeight = PerglassesTokens.panelResultsCardHeight

    func contentHeightChanged(_ height: CGFloat) {
        let before = window?.frame.origin
        window?.contentHeight = height
        window?.fitIfNeeded()
        if window?.frame.origin != before { persistPanelPositionIfNeeded() }
    }

    private func rememberPanelPosition() {
        hasSavedPanelPosition = true
        persistPanelPositionIfNeeded()
    }

    private func persistPanelPositionIfNeeded() {
        guard hasSavedPanelPosition, let origin = window?.frame.origin else { return }
        let defaults = AppSettings.defaults
        if PanelPlacementStore.origin(in: defaults) == origin { return }
        PanelPlacementStore.save(origin, in: defaults)
    }

    private func makeWindow() -> SearchPanelWindow {
        let window = SearchPanelWindow()
        let hosting = SearchPanelHostingView(rootView: SearchPanelView(controller: self))
        hosting.sizingOptions = []
        hosting.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        window.resizeCard = { [weak self, weak window] height in
            let size = PanelLayout.resultsHeight(for: height)
            guard let self, size != resultsHeight else { return }
            resultsHeight = size
            if showsResultsCard { window?.contentHeight = PanelLayout.capsuleHeight + PanelLayout.resultsGap + size }
        }
        window.onDragEnded = { [weak self] in self?.rememberPanelPosition() }
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        self.window = window
        return window
    }

    private func placeWindow() -> SearchPanelWindow {
        let screens = NSScreen.screens
        let pointerScreen = screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let fallbackArea = pointerScreen?.visibleFrame ?? NSRect(
            x: 0, y: 0, width: PerglassesTokens.fallbackScreenWidth, height: PerglassesTokens.fallbackScreenHeight
        )
        window?.suspendFitting()
        let savedOrigin = PanelPlacementStore.origin(in: AppSettings.defaults)
        let screenList = screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let targetArea = savedOrigin
            .flatMap { PanelWindowGeometry.screenIndex(forSavedOrigin: $0, screens: screenList, metrics: Self.windowMetrics) }
            .map { screens[$0].visibleFrame } ?? fallbackArea
        resultsHeight = PanelLayout.resultsHeight(for: targetArea.height)
        let window = self.window ?? makeWindow()
        window.contentHeight = PanelLayout.capsuleHeight + (showsResultsCard ? PanelLayout.resultsGap + resultsHeight : 0)
        let restored = savedOrigin.flatMap { origin in
            PanelWindowGeometry.restoredWindowFrame(
                savedOrigin: origin,
                screens: screenList,
                metrics: Self.windowMetrics,
                contentHeight: window.contentHeight
            )
        }
        hasSavedPanelPosition = restored != nil
        let frame = restored ?? PanelWindowGeometry.placedWindowFrame(visibleFrame: fallbackArea, metrics: Self.windowMetrics)
        window.setFrame(frame, display: true)
        return window
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url, cornerRadius: PerglassesTokens.panelCornerRadius, transparent: true)
    }
}

/// Respect native controls, including a visible scroller along the card rim.
final class SearchPanelHostingView: NSHostingView<SearchPanelView> {
    private func region(at local: CGPoint, hit: NSView?) -> PanelWindowGeometry.Region {
        let padding = PerglassesTokens.panelShadowPadding
        let p = CGPoint(x: local.x - padding, y: (isFlipped ? local.y : bounds.height - local.y) - padding)
        let controller = rootView.controller
        var view = hit
        while let candidate = view, candidate !== self {
            if candidate is NSControl || candidate is NSTextView { return .content }
            view = candidate.superview
        }
        let scroll = (hit as? NSScrollView) ?? hit?.enclosingScrollView
        let onScroller = [scroll?.horizontalScroller, scroll?.verticalScroller].compactMap { $0 }.contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 && $0.bounds.contains($0.convert(local, from: self))
        }
        return PanelLayout.hitRegion(at: p, rtl: userInterfaceLayoutDirection == .rightToLeft,
            scopeCount: controller.visibleScopes.count, cardHeight: controller.showsResultsCard ? controller.resultsHeight : nil,
            controlHit: onScroller)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        switch region(at: convert(point, from: superview), hit: hit) {
        case .outside: return nil
        case .drag: return self
        case .content: return hit
        }
    }

    private func startsDrag(_ event: NSEvent) -> Bool {
        let local = convert(event.locationInWindow, from: nil)
        return region(at: local, hit: super.hitTest(convert(local, to: superview))) == .drag
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event.map(startsDrag) == true || super.acceptsFirstMouse(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if startsDrag(event) {
            (window as? SearchPanelWindow)?.beginDrag(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// The floating panel. Unlike most floating panels it becomes key, because you type into it.
final class SearchPanelWindow: NSPanel, NSWindowDelegate, QLPreviewPanelDataSource {
    private enum Phase { case hidden, ready, fitting }
    private var phase = Phase.hidden
    private var dragAnchor: NSPoint?
    private var didMoveDuringDrag = false
    var contentHeight = PerglassesTokens.panelCapsuleHeight
    var resizeCard: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    func suspendFitting() {
        let interrupted = dragAnchor != nil && didMoveDuringDrag
        dragAnchor = nil
        didMoveDuringDrag = false
        phase = .hidden
        if interrupted { onDragEnded?() }
    }

    func resumeFitting() {
        phase = .ready
        fitIfNeeded()
    }

    // AppKit would otherwise stop the transparent top padding at the menu bar.
    // Placement and dragging constrain the visible content instead.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func beginDrag(with event: NSEvent) {
        guard phase == .ready else { return }
        dragAnchor = event.locationInWindow
        didMoveDuringDrag = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            dragAnchor = nil
            didMoveDuringDrag = false
        }
        if let anchor = dragAnchor, event.type == .leftMouseDragged || event.type == .leftMouseUp {
            // Keep the original grab point even when pinned against an edge. Native
            // performDrag moves the transparent backing offscreen before we can fit it.
            let pointer = convertPoint(toScreen: event.locationInWindow)
            var proposed = frame
            proposed.origin = NSPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y)
            let before = frame.origin
            if event.type == .leftMouseUp { dragAnchor = nil }
            // The drag mouseDown was consumed, so never forward its unpaired mouseUp.
            fitIfNeeded(proposed, pointer: pointer)
            if frame.origin != before { didMoveDuringDrag = true }
            if event.type == .leftMouseUp {
                let moved = didMoveDuringDrag
                didMoveDuringDrag = false
                // A plain click on a drag surface must not pin an untouched panel to this screen.
                if moved { onDragEnded?() }
            }
            return
        }
        super.sendEvent(event)
    }

    func windowDidMove(_ notification: Notification) { fitIfNeeded() }
    func windowDidResignKey(_ notification: Notification) {
        guard dragAnchor != nil else { return }
        let moved = didMoveDuringDrag
        dragAnchor = nil
        didMoveDuringDrag = false
        if moved { onDragEnded?() }
    }
    func windowDidChangeScreen(_ notification: Notification) { fitIfNeeded() }

    func fitIfNeeded(_ proposed: NSRect? = nil, pointer: NSPoint? = nil) {
        guard phase == .ready, isVisible else { return }
        let cursor = pointer ?? (dragAnchor == nil ? nil : NSEvent.mouseLocation)
        let destination = cursor.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
        guard let area = (destination ?? screen)?.visibleFrame else { return }
        phase = .fitting
        defer { if phase == .fitting { phase = .ready } }
        resizeCard?(area.height)
        let fitted = PanelWindowGeometry.fittingContent(in: proposed ?? frame, visibleFrame: area,
            contentHeight: contentHeight, shadowPadding: PerglassesTokens.panelShadowPadding)
        if fitted != frame { setFrameOrigin(fitted.origin) }
    }

    var previewURL: URL?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: SearchPanelController.width,
                                       height: SearchPanelController.expandedHeight),
                   styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        delegate = self
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Returns true if the panel is already key and the search field's field editor is first responder.
    func isEditingSearchField(_ preferredField: NSTextField?) -> Bool {
        guard isKeyWindow, let target = preferredField ?? Self.findEditableTextField(in: contentView) else {
            return false
        }
        if let editor = target.currentEditor(), firstResponder === editor {
            return true
        }
        return firstResponder === target
    }

    /// Forces initial SwiftUI layout if needed and makes the search field first responder without activating NSApp.
    @discardableResult
    func focusSearchField(_ preferredField: NSTextField? = nil) -> Bool {
        contentView?.layoutSubtreeIfNeeded()
        layoutIfNeeded()
        guard let target = preferredField ?? Self.findEditableTextField(in: contentView) else {
            return false
        }
        makeKey()
        let ok = makeFirstResponder(target)
        target.currentEditor()?.selectAll(nil)
        return ok
    }

    private static func findEditableTextField(in root: NSView?) -> NSTextField? {
        guard let root else { return nil }
        if let field = root as? NSTextField, field.isEditable, !field.isHidden {
            return field
        }
        for child in root.subviews {
            if let found = findEditableTextField(in: child) {
                return found
            }
        }
        return nil
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}
