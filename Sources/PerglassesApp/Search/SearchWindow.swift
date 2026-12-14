import AppKit
import PerglassesCore
import PerglassesLauncher
import Observation
import SwiftUI

/// The window's query: keyword and meaning results together after a short pause in typing, optionally of one kind.
@Observable
final class SearchModel {
    var query = "" {
        didSet {
            if query != oldValue {
                if deepMode {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        clearDeepState()
                    }
                } else {
                    run()
                }
            }
        }
    }
    var filter: ResultGroupKind? {
        didSet {
            if filter != oldValue, !deepMode { run() }
        }
    }
    var deepMode = false {
        didSet {
            guard deepMode != oldValue else { return }
            if deepMode {
                task?.cancel()
                isSearching = false
                clearDeepState()
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selection = nil
                }
            } else {
                deepTask?.cancel()
                clearDeepState()
                run()
            }
        }
    }
    private(set) var deepHops: [DeepHop] = []
    private(set) var deepConfirmedRelations: [DeepRelation] = []
    private(set) var deepUnresolvedRelations: [String] = []
    private(set) var deepRows: [ResultRow] = []
    private(set) var deepFallbackMessage: String?
    private(set) var deepErrorMessage: String?
    private(set) var deepIsRunning = false
    private(set) var deepHasSubmitted = false
    private(set) var deepStage: DeepSearchStage = .idle
    private(set) var deepSynthesis: DeepSynthesisResult?
    var deepHeaderExpanded = true
    @ObservationIgnored private var deepTask: Task<Void, Never>?
    @ObservationIgnored private var deepGeneration = 0
    private(set) var results = ResultSet.empty
    /// Results per kind for the query, whatever the filter (the counts on the kind buttons).
    private(set) var counts: [ResultGroupKind: Int] = [:]
    private(set) var hasResults = false
    private(set) var isSearching = false
    /// What the window shows instead of results: "code:" alone (what to type), or code search that's off.
    private(set) var codePhase: SearchPhase?
    var selection: String? {
        didSet {
            if let selection, !selectedIDs.contains(selection) {
                selectedIDs = [selection]
            } else if selection == nil {
                selectedIDs = []
            }
            schedulePublishActiveContext()
        }
    }
    var selectedIDs: Set<String> = []
    private(set) var aiFolders: [AIFolder] = []
    var activeAIFolder: AIFolder? {
        didSet {
            if activeAIFolder?.id != oldValue?.id, !deepMode { run() }
        }
    }
    var showingSaveAIFolderSheet = false
    private(set) var handoffNotice: String?
    @ObservationIgnored private var sessionID = UUID().uuidString
    @ObservationIgnored private var contextPublishTask: Task<Void, Never>?
    @ObservationIgnored private var noticeClearTask: Task<Void, Never>?
    var showWeaker = false
    var showsPreview = true
    /// You moved the selection with the arrow keys since the last edit: Space and ← → act on results then.
    private(set) var navigated = false
    /// The grid's columns right now (↑ ↓ move by a row).
    var columns = 4
    var focusTrigger = 0
    var pendingFocus = false
    @ObservationIgnored weak var field: NSTextField?
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init(engine: Engine) {
        self.engine = engine
        Task { await loadAIFolders() }
    }

    /// Every result shown, in order (strong ones, then the weaker ones once they're unfolded, or Deep evidence cards).
    var rows: [ResultRow] {
        if deepMode { return deepRows }
        return results.ranked + (showWeaker ? results.weaker : [])
    }

    var effectiveHasResults: Bool {
        deepMode ? !deepRows.isEmpty : hasResults
    }

    func switchToStandardSearch() {
        deepMode = false
    }

    func clearDeepState() {
        deepTask?.cancel()
        deepTask = nil
        deepHops = []
        deepConfirmedRelations = []
        deepUnresolvedRelations = []
        deepRows = []
        deepFallbackMessage = nil
        deepErrorMessage = nil
        deepIsRunning = false
        deepHasSubmitted = false
        deepStage = .idle
        deepSynthesis = nil
    }

    func submitDeepSearch() {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            clearDeepState()
            return
        }
        deepGeneration += 1
        let current = deepGeneration
        deepTask?.cancel()
        navigated = false
        deepHops = []
        deepConfirmedRelations = []
        deepUnresolvedRelations = []
        deepRows = []
        deepFallbackMessage = nil
        deepErrorMessage = nil
        deepHasSubmitted = true
        deepIsRunning = true
        deepStage = .planning
        deepSynthesis = nil
        deepHeaderExpanded = true
        selection = nil
        selectedIDs = []
        sessionID = UUID().uuidString

        let filter = self.filter
        let code = isCode
        let text = CodeQuery.text(of: typed) ?? typed
        let terms = Searcher.terms(text)
        let indexDirectory = engine.indexDirectory
        let scope = engine.activeRoots

        deepTask = Task {
            let stream = DeepSearchRunner.stream(
                question: text,
                indexDirectory: indexDirectory,
                roots: scope.roots,
                codeRoots: scope.codeRoots,
                filter: filter,
                isCode: code
            )
            for await event in stream {
                guard !Task.isCancelled, current == deepGeneration else { return }
                switch event {
                case .start:
                    deepStage = .planning
                case let .hop(hop, hits, confirmed, unresolved):
                    deepHops.append(hop)
                    deepConfirmedRelations = confirmed
                    deepUnresolvedRelations = unresolved
                    deepStage = (confirmed.isEmpty && unresolved.isEmpty) ? .retrieving : .verifying
                    let newRows = hits.map {
                        ResultRow($0, terms: terms, id: "\($0.path)#seg:\($0.segmentID)")
                    }
                    if !newRows.isEmpty {
                        var existing = Set(deepRows.map(\.id))
                        for row in newRows where existing.insert(row.id).inserted {
                            deepRows.append(row)
                        }
                        if selection == nil { selection = deepRows.first?.id }
                    }
                case let .fallback(reason):
                    deepFallbackMessage = reason
                case let .done(_, hits, confirmed, unresolved, _, fallbackReason):
                    deepConfirmedRelations = confirmed
                    deepUnresolvedRelations = unresolved
                    if let fallbackReason, !fallbackReason.isEmpty {
                        deepFallbackMessage = fallbackReason
                    }
                    var seenIDs = Set<String>()
                    let finalRows = hits.compactMap { hit -> ResultRow? in
                        let rowID = "\(hit.path)#seg:\(hit.segmentID)"
                        guard seenIDs.insert(rowID).inserted else { return nil }
                        return ResultRow(hit, terms: terms, id: rowID)
                    }
                    if !finalRows.isEmpty {
                        deepRows = finalRows
                    }
                    if !deepRows.contains(where: { $0.id == selection }) {
                        selection = deepRows.first?.id
                    }
                    deepStage = .synthesizing
                    deepSynthesis = GravitasHandoff.extractiveSynthesis(
                        question: text,
                        rows: deepRows,
                        relations: deepConfirmedRelations
                    )
                    deepStage = .complete
                    deepIsRunning = false
                    schedulePublishActiveContext()
                case let .error(message):
                    deepErrorMessage = message
                    deepStage = .complete
                    deepIsRunning = false
                }
            }
            guard !Task.isCancelled, current == deepGeneration else { return }
            deepIsRunning = false
        }
    }

    /// A search of code: the Code filter, or "code:" typed.
    var isCode: Bool { filter == .code || CodeQuery.text(of: query) != nil }
    var selectedRow: ResultRow? { rows.first { $0.id == selection } ?? rows.first }

    /// Ordered subset of currently selected rows (falls back to primary `selectedRow` if multi-select is empty).
    var selectedRows: [ResultRow] {
        let picked = rows.filter { selectedIDs.contains($0.id) }
        if !picked.isEmpty { return picked }
        return selectedRow.map { [$0] } ?? []
    }

    func isSelected(_ row: ResultRow) -> Bool {
        if selectedIDs.contains(row.id) { return true }
        return selectedIDs.isEmpty && row.id == selectedRow?.id
    }

    /// A click on a result: like the arrow keys, it makes Space and ← → act on the results.
    func select(_ row: ResultRow) {
        selectedIDs = [row.id]
        selection = row.id
        navigated = true
    }

    /// Modifier-aware click handler supporting `⌘`-click toggle and `⇧`-click range selection.
    func handleClick(_ row: ResultRow) {
        let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if flags.contains(.command) {
            if selectedIDs.contains(row.id), selectedIDs.count > 1 {
                selectedIDs.remove(row.id)
                if selection == row.id { selection = selectedIDs.first }
            } else {
                selectedIDs.insert(row.id)
                selection = row.id
            }
            navigated = true
            schedulePublishActiveContext()
        } else if flags.contains(.shift),
                  let anchorID = selection,
                  let anchorIndex = rows.firstIndex(where: { $0.id == anchorID }),
                  let targetIndex = rows.firstIndex(where: { $0.id == row.id }) {
            let lo = min(anchorIndex, targetIndex)
            let hi = max(anchorIndex, targetIndex)
            selectedIDs.formUnion(rows[lo...hi].map(\.id))
            selection = row.id
            navigated = true
            schedulePublishActiveContext()
        } else {
            select(row)
        }
    }

    func selectAll() {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        selectedIDs = Set(ids)
        if selection == nil { selection = ids.first }
        navigated = true
        schedulePublishActiveContext()
    }

    func jumpToCitation(_ citation: DeepCitation) {
        guard let match = rows.first(where: { $0.id == citation.rowID }) else { return }
        select(match)
        if !showsPreview { showsPreview = true }
    }

    func talkToResults() {
        let currentSelected = selectedRows
        let currentAll = rows
        guard !currentAll.isEmpty else { return }
        let surface = deepMode ? "deep_search" : "window"
        let currentQuery = query
        let currentRelations = deepMode ? deepConfirmedRelations : []
        let sid = sessionID
        let indexDir = engine.indexDirectory
        Task {
            let gen = await engine.currentIndexGenID()
            let notice = GravitasHandoff.handoffToGravitas(
                indexDirectory: indexDir,
                sessionID: sid,
                surface: surface,
                query: currentQuery,
                indexGenID: gen,
                selectedRows: currentSelected,
                allRows: currentAll,
                deepRelations: currentRelations
            )
            showNotice(notice)
        }
    }

    func loadAIFolders() async {
        aiFolders = await engine.aiFolders()
    }

    func selectAIFolder(_ folder: AIFolder?) {
        activeAIFolder = folder
        if let folder, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !folder.query.isEmpty {
            query = folder.query
        }
    }

    func presentSaveAIFolderSheet() {
        guard effectiveHasResults else { return }
        showingSaveAIFolderSheet = true
    }

    func saveAIFolder(name: String, mode: AIFolder.Mode) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let chosenRows = selectedRows.count > 1 ? selectedRows : rows
        let pinnedPaths = chosenRows.map(\.url.path)
        let folder = AIFolder(
            name: trimmed,
            mode: mode,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            pinnedPaths: pinnedPaths
        )
        Task {
            if let saved = await engine.saveAIFolder(folder) {
                await loadAIFolders()
                showNotice(L10n.fmt("Saved AI Folder “%@”", saved.name))
            }
        }
    }

    func deleteAIFolder(_ folder: AIFolder) {
        if activeAIFolder?.id == folder.id { activeAIFolder = nil }
        Task {
            await engine.deleteAIFolder(id: folder.id)
            await loadAIFolders()
        }
    }

    func dismissNotice() {
        noticeClearTask?.cancel()
        handoffNotice = nil
    }

    func showNotice(_ text: String) {
        handoffNotice = text
        noticeClearTask?.cancel()
        noticeClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            handoffNotice = nil
        }
    }

    private func schedulePublishActiveContext() {
        let currentSelected = selectedRows
        let currentAll = rows
        let surface = deepMode ? "deep_search" : "window"
        let currentQuery = query
        let currentRelations = deepMode ? deepConfirmedRelations : []
        let sid = sessionID
        let indexDir = engine.indexDirectory
        contextPublishTask?.cancel()
        contextPublishTask = Task {
            let gen = await engine.currentIndexGenID()
            guard !Task.isCancelled else { return }
            GravitasHandoff.publishContext(
                indexDirectory: indexDir,
                sessionID: sid,
                surface: surface,
                query: currentQuery,
                indexGenID: gen,
                selectedRows: currentSelected,
                allRows: currentAll,
                deepRelations: currentRelations
            )
        }
    }

    /// Selects a scope tab; choosing All while a `code:` prefix is active clears the prefix.
    func selectScope(_ kind: ResultGroupKind?) {
        if kind != .code, let stripped = CodeQuery.text(of: query) {
            query = stripped
        }
        guard filter != kind else { return }
        results = .empty
        selection = nil
        hasResults = false
        filter = kind
    }

    /// A click in the search field: keys are the text's again.
    func editing() {
        navigated = false
    }

    /// Puts the cursor in the search field (a click on the empty window or ⌘F lands there).
    func focusField() {
        editing()
        pendingFocus = true
        focusTrigger += 1
        if let field, field.currentEditor() == nil {
            field.window?.makeFirstResponder(field)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = self.field, field.currentEditor() == nil else { return }
            field.window?.makeFirstResponder(field)
        }
    }

    /// The file in its app, at the page or moment that matched when the app can be told where.
    func open(_ row: ResultRow) {
        guard !isSearching else { return }
        engine.open(row)
    }

    func reveal(_ row: ResultRow) {
        guard !isSearching else { return }
        NSWorkspace.shared.activateFileViewerSelecting([row.url])
    }

    func move(by step: Int) {
        let ids = rows.map(\.id)
        guard !ids.isEmpty else { return }
        let index = selection.flatMap { ids.firstIndex(of: $0) } ?? -1
        selection = ids[max(0, min(ids.count - 1, index + step))]
        navigated = true
    }

    private func run() {
        generation += 1
        let current = generation
        task?.cancel()
        navigated = false
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = isCode
        let text = CodeQuery.text(of: typed) ?? typed
        codePhase = nil
        guard !typed.isEmpty else {
            results = .empty
            counts = [:]
            hasResults = false
            isSearching = false
            return
        }
        if code, !engine.hasCode || text.isEmpty {
            results = .empty
            counts = [:]
            hasResults = false
            isSearching = false
            codePhase = engine.hasCode ? .codeHint : .codeOff
            return
        }
        isSearching = true
        engine.prewarm()
        engine.embedAhead(text, code: code)
        let filter = self.filter
        let showAt = ContinuousClock.now + SearchPanelController.typingPause
        if code {
            task = Task {
                let vector = await engine.embedQuery(text, code: true)
                guard !Task.isCancelled, current == generation else { return }
                let hits = await engine.search(text, vector: vector, prefixLast: false, limit: 120, code: true)
                try? await Task.sleep(until: showAt, tolerance: .milliseconds(1), clock: .continuous)
                guard !Task.isCancelled, current == generation else { return }
                counts = [.code: Searcher.strongCount(hits)]
                results = ResultSet(hits, query: text)
                showWeaker = false
                if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
                hasResults = true
                isSearching = false
                log("window: code \"\(text)\": \(results.ranked.count) results + \(results.weaker.count) weaker")
            }
            return
        }
        task = Task {
            let vector = await engine.embedQuery(text)
            guard !Task.isCancelled, current == generation else { return }
            let spotlightEnabled = engine.isSpotlightFallbackEnabled
            async let localAllTask = engine.search(text, vector: vector, prefixLast: false, limit: 120)
            async let spotlightAllTask: [SearchHit] = spotlightEnabled
                ? await engine.searchSpotlight(text, kinds: nil, limit: 60, timeoutMs: 300)
                : []
            async let localFilteredTask: [SearchHit]? = {
                guard let filter else { return nil }
                return await engine.search(text, vector: vector, prefixLast: false, kinds: filter.kinds, limit: 120)
            }()
            async let spotlightFilteredTask: [SearchHit]? = {
                guard let filter, spotlightEnabled else { return nil }
                return await engine.searchSpotlight(text, kinds: filter.kinds, limit: 60, timeoutMs: 300)
            }()

            let (localAll, spotlightAll, localFiltered, spotlightFiltered) = await (
                localAllTask,
                spotlightAllTask,
                localFilteredTask,
                spotlightFilteredTask
            )
            guard !Task.isCancelled, current == generation else { return }
            let allRaw = SpotlightMetadataBridge.merge(local: localAll, spotlight: spotlightAll, limit: 120)
            let shownRaw: [SearchHit]
            if filter != nil {
                shownRaw = SpotlightMetadataBridge.merge(
                    local: localFiltered ?? [],
                    spotlight: spotlightFiltered ?? [],
                    limit: 120
                )
            } else {
                shownRaw = allRaw
            }
            let activeFolder = self.activeAIFolder
            let applyAIFolder: ([SearchHit]) -> [SearchHit] = { hits in
                guard let folder = activeFolder,
                      folder.mode == .pinned || (folder.mode == .hybrid && !folder.pinnedPaths.isEmpty) else {
                    return hits
                }
                let allowed = folder.normalizedPinnedPathSet
                let filtered = hits.filter { hit in
                    allowed.contains(hit.path)
                        || allowed.contains((hit.path as NSString).standardizingPath)
                        || allowed.contains(FolderSelection.realPath(hit.path))
                }
                return folder.mode == .pinned ? filtered : (filtered.isEmpty ? hits : filtered)
            }
            let all = applyAIFolder(allRaw)
            let shown = applyAIFolder(shownRaw)
            try? await Task.sleep(until: showAt, tolerance: .milliseconds(1), clock: .continuous)
            guard !Task.isCancelled, current == generation else { return }
            var counts: [ResultGroupKind: Int] = [:]
            for hit in all.prefix(Searcher.strongCount(all)) { counts[ResultGroupKind(hit.kind), default: 0] += 1 }
            self.counts = counts
            let parsed = QueryFilterParser.parse(text)
            results = ResultSet(shown, query: parsed.freeText.isEmpty ? text : parsed.freeText)
            showWeaker = false
            if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
            hasResults = true
            isSearching = false
            sessionID = UUID().uuidString
            schedulePublishActiveContext()
            log("window: \"\(text)\"\(filter.map { " in \($0.title)" } ?? ""): \(results.ranked.count) results "
                + "+ \(results.weaker.count) weaker")
        }
    }
}

// MARK: Views

struct SearchWindowView: View {
    @Bindable var search: SearchModel
    let model: AppModel
    let app: AppController
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let aiFolder = search.activeAIFolder {
                    ActiveAIFolderBanner(folder: aiFolder) {
                        search.selectAIFolder(nil)
                    }
                    Divider()
                }
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !search.deepMode, search.effectiveHasResults {
                            Divider()
                            SearchResultsActionBar(search: search)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if search.showsPreview, let row = search.selectedRow, search.effectiveHasResults {
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: PerglassesTokens.gridColumnSpacing) {
                                PreviewPane(row: row, imageSize: PerglassesTokens.previewImageSize,
                                            open: { search.open(row) })
                                PreviewActions(row: row, open: { search.open(row) },
                                               reveal: { search.reveal(row) })
                            }
                            .padding(PerglassesTokens.previewPanePadding)
                        }
                        .frame(width: PerglassesTokens.previewPaneWidth)
                        .background(Color(nsColor: .underPageBackgroundColor)
                            .opacity(PerglassesTokens.previewPaneBackgroundOpacity))
                    }
                }
                statusBar
            }
            .overlay(alignment: .bottom) {
                if let notice = search.handoffNotice {
                    HStack(spacing: PerglassesTokens.handoffToastSpacing) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(notice)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            .lineLimit(1)
                        Button {
                            search.dismissNotice()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("Dismiss"))
                    }
                    .padding(.horizontal, PerglassesTokens.handoffToastPaddingH)
                    .padding(.vertical, PerglassesTokens.handoffToastPaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.handoffToastCornerRadius, style: .continuous)
                            .fill(.regularMaterial)
                            .overlay(
                                RoundedRectangle(cornerRadius: PerglassesTokens.handoffToastCornerRadius, style: .continuous)
                                    .strokeBorder(
                                        Color.primary.opacity(PerglassesTokens.handoffToastStrokeOpacity),
                                        lineWidth: PerglassesTokens.hairlineWidth
                                    )
                            )
                            .shadow(
                                color: Color.black.opacity(PerglassesTokens.handoffToastShadowOpacity),
                                radius: PerglassesTokens.handoffToastShadowRadius,
                                y: PerglassesTokens.handoffToastShadowY
                            )
                    )
                    .padding(.bottom, PerglassesTokens.handoffToastBottomPadding)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(minWidth: PerglassesTokens.windowMinWidth, minHeight: PerglassesTokens.windowMinHeight)
            .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            .searchable(text: $search.query, placement: .toolbarPrincipal, prompt: searchPlaceholder)
            .onSubmit(of: .search) {
                if search.deepMode { search.submitDeepSearch() }
            }
            .modifier(SearchFocusModifier(search: search, isSearchFocused: $isSearchFocused))
            .background(SearchFieldLocator { field in
                if search.field !== field { search.field = field }
            })
            .modifier(SearchToolbarModifier(
                titlebarMark: titlebarMark,
                filterMenu: filterMenu,
                deepToggle: deepToggle,
                previewButtonTitle: previewButtonTitle,
                previewTooltip: previewTooltip,
                canTogglePreview: canTogglePreview,
                showsPreview: $search.showsPreview,
                openSettings: { app.showSettings() }
            ))
            .sheet(isPresented: $search.showingSaveAIFolderSheet) {
                SaveAIFolderSheet(
                    defaultName: search.query.trimmingCharacters(in: .whitespacesAndNewlines),
                    itemCount: search.selectedRows.count > 1 ? search.selectedRows.count : search.rows.count,
                    onSave: { name, mode in
                        search.saveAIFolder(name: name, mode: mode)
                    }
                )
            }
        }
    }

    private var titlebarMark: some View {
        Image(nsImage: StatusIcon.titlebarImage())
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .scaleEffect(x: PerglassesTokens.titlebarIconFlipX, y: 1)
            .padding(.horizontal, PerglassesTokens.titlebarMarkHorizontalPadding)
            .accessibilityLabel("Perglasses")
    }

    private var canTogglePreview: Bool {
        search.effectiveHasResults && search.selectedRow != nil
    }

    private var previewButtonTitle: String {
        search.showsPreview ? L10n.tr("Hide Preview") : L10n.tr("Show Preview")
    }

    private var previewTooltip: String {
        guard canTogglePreview else { return L10n.tr("Show/Hide Preview Pane") }
        return search.showsPreview ? L10n.tr("Hide Preview Pane (⌥⌘P)") : L10n.tr("Show Preview Pane (⌥⌘P)")
    }

    private var deepToggle: some View {
        Toggle(isOn: $search.deepMode) {
            Label(L10n.tr("Deep"), systemImage: "point.3.connected.trianglepath.dotted")
                .labelStyle(.titleAndIcon)
        }
        .toggleStyle(.button)
        .help(search.deepMode ? L10n.tr("Exit Deep Search (⌥⌘D)") : L10n.tr("Deep Search — multi-hop evidence chain (⌥⌘D)"))
        .accessibilityLabel(L10n.tr("Deep Search"))
    }

    private var searchPlaceholder: String {
        if search.deepMode {
            return L10n.tr("Ask a multi-hop question, press Return…")
        }
        if search.filter == .code {
            return L10n.tr("Describe the code or a symbol in it…")
        }
        return model.hasCode
            ? L10n.tr("Describe it: “zebra in a video”, “code: retry”…")
            : L10n.tr("Describe it: “receipt”, “zebra in a video”…")
    }

    private var filterBinding: Binding<ResultGroupKind?> {
        Binding(
            get: { search.isCode ? (model.hasCode ? .code : nil) : search.filter },
            set: { search.selectScope($0) }
        )
    }

    private var availableFilters: [ResultGroupKind] {
        ResultGroupKind.files + (model.hasCode ? [.code] : [])
    }

    private var activeFilterTitle: String {
        filterBinding.wrappedValue?.localizedTitle ?? L10n.tr("All")
    }

    private var activeFilterSymbol: String {
        filterBinding.wrappedValue?.symbol ?? "line.3.horizontal.decrease"
    }

    private var activeFilterTooltip: String {
        let current = filterBinding.wrappedValue
        guard let current else { return L10n.tr("Filter by category (All, ⌘1)") }
        let shortcut = availableFilters.firstIndex(of: current).map { "⌘\($0 + 2)" } ?? ""
        return L10n.fmt("Filtering: %@ (%@)", current.localizedTitle, L10n.ltr(shortcut))
    }

    private func dropdownLabel(for kind: ResultGroupKind) -> String {
        let hasQuery = !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasQuery else { return kind.localizedTitle }
        if kind == .code {
            guard search.isCode, let count = search.counts[.code] else { return kind.localizedTitle }
            return "\(kind.localizedTitle) (\(count.formatted()))"
        }
        guard !search.isCode, let count = search.counts[kind] else { return kind.localizedTitle }
        return "\(kind.localizedTitle) (\(count.formatted()))"
    }

    private var filterMenu: some View {
        Menu {
            Picker(L10n.tr("Filter by category"), selection: filterBinding) {
                Text(L10n.tr("All")).tag(ResultGroupKind?.none)
                Divider()
                ForEach(availableFilters, id: \.self) { kind in
                    Label(dropdownLabel(for: kind), systemImage: kind.symbol)
                        .tag(Optional(kind))
                }
            }
            .pickerStyle(.inline)
            if !search.aiFolders.isEmpty {
                Divider()
                Section(L10n.tr("AI Folders")) {
                    if search.activeAIFolder != nil {
                        Button(L10n.tr("All Folders")) {
                            search.selectAIFolder(nil)
                        }
                    }
                    ForEach(search.aiFolders) { folder in
                        Button {
                            search.selectAIFolder(folder)
                        } label: {
                            Label(
                                search.activeAIFolder?.id == folder.id ? "✓ \(folder.name)" : folder.name,
                                systemImage: folder.icon
                            )
                        }
                    }
                }
            }
        } label: {
            Label(activeFilterTitle, systemImage: activeFilterSymbol)
                .labelStyle(.titleAndIcon)
        }
        .help(activeFilterTooltip)
        .accessibilityLabel(L10n.fmt("Filter: %@", activeFilterTitle))
    }

    @ViewBuilder private var content: some View {
        if !model.hasFolders {
            VStack(spacing: 0) {
                BrandMark()
                Text(L10n.tr("Choose folders to search"))
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .bold))
                    .padding(.top, PerglassesTokens.chooseFoldersTitleTopPadding)
                Text(L10n.tr("Perglasses only looks where you tell it to."))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                    .padding(.top, PerglassesTokens.chooseFoldersSubtitleTopPadding)
                Button(L10n.tr("Choose Folders…")) { app.chooseFolders() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, PerglassesTokens.chooseFoldersButtonTopPadding)
            }
            .padding(.bottom, PerglassesTokens.chooseFoldersBottomPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if search.deepMode {
            DeepSearchContentView(search: search)
        } else if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchHome(search: search, model: model, engine: app.engine)
        } else if let phase = search.codePhase {
            CodeOffOrHint(phase: phase, search: search) { app.chooseCodeFolders() }
        } else if !search.hasResults {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if search.results.isEmpty {
            EmptyState(symbol: search.isCode ? FileKind.code.symbol : "magnifyingglass",
                       title: L10n.fmt("No good matches for “%@”", search.query.trimmingCharacters(in: .whitespaces)),
                       message: search.isCode ? L10n.tr("Try saying what the code does, or a name that's in it.")
                           : L10n.tr("Try describing what's in it: what you'd see or hear, or words you remember."))
        } else if search.isCode {
            CodeResultsList(search: search)
        } else {
            ResultsGrid(search: search)
        }
    }

    private var statusBar: some View {
        HStack(spacing: PerglassesTokens.statusBarSpacing) {
            if let progress = model.calmProgress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.mini)
            }
            // What's indexed: a click shows the folders and their progress.
            Button(model.calmStatusLine) { app.showSettings(.indexing) }
                .buttonStyle(.plain)
                .lineLimit(1)
                .help(L10n.tr("Folders and indexing"))
            Spacer()
            if search.effectiveHasResults, !search.query.isEmpty {
                Text(model.resultsCaveat ?? resultCount).lineLimit(1)
            }
            if let version = model.updateAvailable {
                Button {
                    app.updates.checkNow()
                } label: {
                    Label(L10n.fmt("Perglasses %@ is available", version), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(Brand.cobalt)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("See what's new and update"))
            }
        }
        .font(.system(size: PerglassesTokens.fontCaption))
        .foregroundStyle(.secondary)
        .padding(.horizontal, PerglassesTokens.statusBarHorizontalPadding)
        .frame(height: PerglassesTokens.statusBarHeight)
    }

    private var resultCount: String {
        if search.deepMode {
            let count = search.deepRows.count
            return count == 1 ? L10n.tr("1 evidence item") : L10n.fmt("%@ evidence items", count.formatted())
        }
        let count = search.results.ranked.count
        let base = count == 1 ? L10n.tr("1 result") : L10n.fmt("%@ results", count.formatted())
        return search.results.weaker.isEmpty ? base : L10n.fmt("%@ · %@ weaker", base, search.results.weaker.count.formatted())
    }
}

private struct SearchToolbarModifier<Mark: View, Filter: View, Deep: View>: ViewModifier {
    let titlebarMark: Mark
    let filterMenu: Filter
    let deepToggle: Deep
    let previewButtonTitle: String
    let previewTooltip: String
    let canTogglePreview: Bool
    @Binding var showsPreview: Bool
    let openSettings: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.toolbar {
                ToolbarItem(placement: .navigation) {
                    titlebarMark
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItemGroup(placement: .primaryAction) {
                    filterMenu
                    deepToggle
                }
                ToolbarSpacer(.flexible, placement: .primaryAction)
                trailingItems
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .navigation) {
                    titlebarMark
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    filterMenu
                    deepToggle
                }
                trailingItems
            }
        }
    }

    @ToolbarContentBuilder
    private var trailingItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showsPreview.toggle()
            } label: {
                Label(previewButtonTitle, systemImage: "sidebar.trailing")
            }
            .disabled(!canTogglePreview)
            .help(previewTooltip)

            Button {
                openSettings()
            } label: {
                Label(L10n.tr("Settings"), systemImage: "gearshape")
            }
            .help(L10n.tr("Settings (⌘,)"))
        }
    }
}

/// Applies `.searchFocused` on macOS 15+ and focuses whenever `focusTrigger` increments or on initial appearance.
private struct SearchFocusModifier: ViewModifier {
    var search: SearchModel
    var isSearchFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .searchFocused(isSearchFocused)
                .onAppear {
                    if search.pendingFocus || search.focusTrigger > 0 {
                        search.pendingFocus = false
                        DispatchQueue.main.async {
                            isSearchFocused.wrappedValue = true
                        }
                    }
                }
                .onChange(of: search.focusTrigger) { _, _ in
                    search.pendingFocus = false
                    isSearchFocused.wrappedValue = true
                }
                .onChange(of: isSearchFocused.wrappedValue) { _, focused in
                    if focused { search.editing() }
                }
        } else {
            content
        }
    }
}

/// Locates the native `NSSearchField` backing SwiftUI `.searchable` so key/IME handlers can inspect it.
private struct SearchFieldLocator: NSViewRepresentable {
    let onLocate: (NSSearchField) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, let field = Self.findSearchField(in: window) else { return }
            onLocate(field)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window, let field = Self.findSearchField(in: window) else { return }
            onLocate(field)
        }
    }

    private static func findSearchField(in window: NSWindow) -> NSSearchField? {
        if let items = window.toolbar?.items {
            for item in items {
                if let searchItem = item as? NSSearchToolbarItem {
                    return searchItem.searchField
                }
                if let field = findSearchField(in: item.view) {
                    return field
                }
            }
        }
        return findSearchField(in: window.contentView?.superview)
    }

    private static func findSearchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let found = findSearchField(in: subview) { return found }
        }
        return nil
    }
}

private struct ResultsGrid: View {
    @Bindable var search: SearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let cell = CGSize(width: SearchTokens.gridMinCellWidth, height: SearchTokens.gridCellHeight)

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(minimum: Self.cell.width, maximum: SearchTokens.gridMaxCellWidth),
                            spacing: SearchTokens.gridColumnSpacing
                        )],
                        alignment: .leading,
                        spacing: SearchTokens.gridRowSpacing
                    ) {
                        ForEach(search.results.ranked) { row in cell(row) }
                    }
                    .padding(SearchTokens.gridPadding)
                    if !search.results.weaker.isEmpty {
                        WeakerToggle(count: search.results.weaker.count, expanded: search.showWeaker) {
                            search.showWeaker.toggle()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PerglassesTokens.panelHeaderHorizontalPadding)
                        if search.showWeaker {
                            LazyVGrid(
                                columns: [GridItem(
                                    .adaptive(minimum: Self.cell.width, maximum: PerglassesTokens.gridMaxCellWidth),
                                    spacing: PerglassesTokens.gridColumnSpacing
                                )],
                                alignment: .leading,
                                spacing: PerglassesTokens.gridRowSpacing
                            ) {
                                ForEach(search.results.weaker) { row in cell(row).opacity(PerglassesTokens.weakerOpacity) }
                            }
                            .padding(PerglassesTokens.gridPadding)
                        }
                    }
                }
                .onChange(of: search.selection) { _, id in
                    guard let id else { return }
                        if reduceMotion {
                            proxy.scrollTo(id)
                        } else {
                            withAnimation(.easeOut(duration: PerglassesTokens.scrollRevealDuration)) { proxy.scrollTo(id) }
                        }
                }
            }
            .onAppear { updateColumns(geometry.size.width) }
            .onChange(of: geometry.size.width) { _, width in updateColumns(width) }
        }
    }

    private func updateColumns(_ width: CGFloat) {
        let padding = SearchTokens.gridPadding * 2
        let spacing = SearchTokens.gridColumnSpacing
        search.columns = max(1, Int((width - padding + spacing) / (Self.cell.width + spacing)))
    }

    private func cell(_ row: ResultRow) -> some View {
        GridCell(row: row, selected: search.isSelected(row), open: { search.open(row) })
            .id(row.id)
            .overlay(FileDragArea(
                url: row.url,
                openTitle: row.openTitle,
                canAct: { !search.isSearching },
                onClick: { search.handleClick(row) },
                onOpen: { search.open(row) }
            ))
    }
}

private struct GridCell: View {
    let row: ResultRow
    let selected: Bool
    var open: () -> Void = {}
    @Environment(\.controlActiveState) private var controlActiveState

    private var isEmphasized: Bool { controlActiveState != .inactive }
    private var selectionFill: Color {
        Color(nsColor: isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
    }
    private var selectionText: Color {
        isEmphasized ? Color(nsColor: .alternateSelectedControlTextColor) : .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.gridCellSpacing) {
            // A fixed box the picture fills and is clipped to: a picture's own shape must never size the cell.
            Color.primary.opacity(PerglassesTokens.gridSelectionFillOpacity)
                .frame(height: PerglassesTokens.gridCellHeight)
                .frame(maxWidth: .infinity)
                .overlay {
                    if row.kind == .audio {
                        Image(systemName: "waveform")
                            .font(.system(size: PerglassesTokens.fontAudioSymbol, weight: .light))
                            .foregroundStyle(Brand.gradient)
                    } else {
                        MomentThumbnail(row: row)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: PerglassesTokens.gridCornerRadius, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if row.kind != .image && row.kind != .screenshot {
                        Image(systemName: row.kind.symbol)
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(PerglassesTokens.gridKindBadgePadding)
                            .background(Circle().fill(.black.opacity(PerglassesTokens.gridKindBadgeFillOpacity)))
                            .padding(PerglassesTokens.gridBadgeInset)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let place = row.place {
                        PlaceBadge(text: place, onImage: true).padding(PerglassesTokens.gridBadgeInset)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: PerglassesTokens.gridSelectionCornerRadius, style: .continuous)
                        .strokeBorder(
                            selected ? selectionFill : Color.primary.opacity(PerglassesTokens.gridUnselectedStrokeOpacity),
                            lineWidth: selected ? PerglassesTokens.gridSelectionLineWidth : 0.5
                        )
                        .padding(selected ? -PerglassesTokens.gridSelectionLineWidth : 0)
                )
            VStack(alignment: .leading, spacing: PerglassesTokens.gridTitleSubtitleSpacing) {
                Text(row.title)
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                    .foregroundStyle(selected ? selectionText : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, selected ? PerglassesTokens.gridTitleHorizontalPadding : 0)
                    .padding(.vertical, selected ? PerglassesTokens.gridTitleVerticalPadding : 0)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.gridTitleCornerRadius, style: .continuous)
                            .fill(selected ? selectionFill : .clear)
                    )
                Text(verbatim: row.folder)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .ltrPinned()
            }
            .padding(.horizontal, PerglassesTokens.gridSubtitleHorizontalPadding)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.kind.localizedTitle), \(row.name), \(row.reason)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: row.openTitle, open)
    }
}

/// Code results, one under another: the file, where in its repo, the lines that matched, and why.
private struct CodeResultsList: View {
    @Bindable var search: SearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PerglassesTokens.codeListRowSpacing) {
                    ForEach(search.results.ranked) { row in item(row) }
                    if !search.results.weaker.isEmpty {
                        WeakerToggle(count: search.results.weaker.count, expanded: search.showWeaker) {
                            search.showWeaker.toggle()
                        }
                        .padding(.horizontal, PerglassesTokens.codeRowHorizontalPadding)
                        .padding(.vertical, PerglassesTokens.scopeBarVerticalPadding)
                        if search.showWeaker {
                            ForEach(search.results.weaker) { row in item(row).opacity(PerglassesTokens.weakerOpacity) }
                        }
                    }
                }
                .padding(PerglassesTokens.codeListPadding)
            }
            .onChange(of: search.selection) { _, id in
                guard let id else { return }
                if reduceMotion {
                    proxy.scrollTo(id)
                } else {
                    withAnimation(.easeOut(duration: PerglassesTokens.scrollRevealDuration)) { proxy.scrollTo(id) }
                }
            }
            .onAppear { search.columns = 1 }
        }
    }

    private func item(_ row: ResultRow) -> some View {
        CodeResultRow(row: row, selected: row.id == search.selectedRow?.id, open: { search.open(row) })
            .id(row.id)
            .overlay(FileDragArea(
                url: row.url,
                openTitle: row.openTitle,
                canAct: { !search.isSearching },
                onClick: { search.select(row) },
                onOpen: { search.open(row) }
            ))
    }
}

private struct CodeResultRow: View {
    let row: ResultRow
    let selected: Bool
    var open: () -> Void = {}
    @Environment(\.controlActiveState) private var controlActiveState

    private var isEmphasized: Bool { controlActiveState != .inactive }
    private var selectionFill: Color {
        Color(nsColor: isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
    }
    private var selectionText: Color {
        isEmphasized ? Color(nsColor: .alternateSelectedControlTextColor) : .primary
    }

    var body: some View {
        HStack(alignment: .top, spacing: PerglassesTokens.codeRowSpacing) {
            ThumbnailView(url: row.url, side: PerglassesTokens.codeRowIconSide, iconOnly: true)
            VStack(alignment: .leading, spacing: PerglassesTokens.codeRowTextSpacing) {
                HStack(spacing: PerglassesTokens.codeRowMetaSpacing) {
                    Text(row.title)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                        .foregroundStyle(selected ? selectionText : .primary)
                        .lineLimit(1)
                    if let place = row.place { PlaceBadge(text: place) }
                    Text(verbatim: row.folder)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(selected ? selectionText.opacity(PerglassesTokens.codeRowSelectedFolderOpacity) : .secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .ltrPinned()
                }
                if let excerpt = row.excerpt {
                    Text(highlighted(excerpt, size: PerglassesTokens.fontCaption))
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(selected ? selectionText.opacity(PerglassesTokens.codeRowSelectedExcerptOpacity) : .secondary)
                        .lineLimit(2)
                        .ltrPinned()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SearchTokens.codeRowHorizontalPadding)
        .padding(.vertical, SearchTokens.codeRowVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: SearchTokens.codeRowCornerRadius, style: .continuous)
                .fill(selected ? selectionFill : Color.clear)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(L10n.tr("Code")), \(row.name), \(row.reason)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: row.openTitle, open)
    }
}

/// "code:" typed without code search on (how to turn it on), or with nothing after it (what to type).
private struct CodeOffOrHint: View {
    let phase: SearchPhase
    let search: SearchModel
    let chooseFolders: () -> Void

    var body: some View {
        VStack(spacing: PerglassesTokens.emptyStateSpacing) {
            Image(systemName: FileKind.code.symbol)
                .font(.system(size: PerglassesTokens.fontAudioSymbol, weight: .medium))
                .foregroundStyle(Brand.gradient)
            if phase == .codeOff {
                Text(L10n.tr("Code search is off")).font(.system(size: PerglassesTokens.fontTitle3, weight: .semibold))
                Text(L10n.tr("Perglasses can find code by what it does, in the folders you pick. Code gets an index of its own and never shows up in other searches."))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: PerglassesTokens.codeHintWindowMaxWidth)
                Button(L10n.tr("Choose Code Folders…"), action: chooseFolders)
                    .padding(.top, PerglassesTokens.codeHintWindowButtonTop)
            } else {
                Text(L10n.tr("Search your code")).font(.system(size: PerglassesTokens.fontTitle3, weight: .semibold))
                Text(L10n.tr("Say what the code does, or type a name that's in it."))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A grid cell's picture: the video frame or PDF page that matched (from the preview cache), else Quick Look's.
private struct MomentThumbnail: View {
    let row: ResultRow
    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image {
                // A page shows its top (its title), anything else its middle.
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: row.page == nil ? .center : .top)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: row.url.path))
                    .resizable()
                    .frame(width: PerglassesTokens.gridFallbackIconSize, height: PerglassesTokens.gridFallbackIconSize)
            }
        }
        .task(id: row.previewKey) {
            let side = PerglassesTokens.gridPreviewSide
            image = Previews.shared.cached(row, side: side)
            if image == nil { image = await Previews.shared.load(row, side: side, scale: scale) }
        }
    }
}

struct WeakerToggle: View {
    let count: Int
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: PerglassesTokens.gridCellSpacing) {
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                Text(expanded
                     ? L10n.tr("Weaker matches")
                     : (count == 1 ? L10n.tr("1 weaker match") : L10n.fmt("%@ weaker matches", count.formatted())))
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// After a search: a big quiet symbol, what happened, what to try.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: PerglassesTokens.emptyStateSpacing) {
            Image(systemName: symbol)
                .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: PerglassesTokens.fontTitle3, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: PerglassesTokens.emptyStateTitleMaxWidth)
            Text(message)
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: PerglassesTokens.emptyStateMessageMaxWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Nothing typed yet: the app's mark (not a magnifier, which reads as a second search field), a pointer to the field
/// above, examples to click (each with the kind it finds), what's in the index, and the shortcut. A click anywhere else
/// puts the cursor in the field.
private struct SearchHome: View {
    let search: SearchModel
    let model: AppModel
    let engine: Engine
    @State private var kinds: [FileKind: Int] = [:]

    private static let examples: [(text: String, kind: ResultGroupKind)] = [
        ("a screenshot of an error message", .images), ("receipt", .documents), ("whiteboard notes", .images),
        ("someone laughing", .audio), ("a dog on the beach", .video), ("slides about the budget", .documents),
    ]

    var body: some View {
        VStack(spacing: 0) {
            BrandMark()
            Text(L10n.tr("Find files by what’s inside."))
                .font(.system(size: PerglassesTokens.fontLargeTitle, weight: .bold))
                .padding(.top, PerglassesTokens.homeTitleTopPadding)
            Text(L10n.tr("Type what you remember in the search field above: what's in it, what it looks or sounds like, or words from it."))
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: PerglassesTokens.homeSubtitleMaxWidth)
                .padding(.top, PerglassesTokens.homeSubtitleTopPadding)
            Text(L10n.tr("TRY"))
                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                .tracking(PerglassesTokens.homeTryTracking)
                .foregroundStyle(.tertiary)
                .padding(.top, PerglassesTokens.homeTryTopPadding)
            FlowRow(spacing: PerglassesTokens.homeKindRowSpacing) {
                ForEach(examples, id: \.text) { example in
                    ExampleChip(text: example.text, kind: example.kind) { search.query = example.text }
                }
            }
            .frame(maxWidth: PerglassesTokens.homeExamplesMaxWidth)
            .padding(.top, PerglassesTokens.homeExamplesTopPadding)
            VStack(spacing: PerglassesTokens.homeFooterSpacing) {
                if !kinds.isEmpty {
                    HStack(spacing: PerglassesTokens.homeKindRowSpacing) {
                        KindCounts(counts: kinds)
                        Text(L10n.fmt("in %@", folders))
                    }
                } else if model.status.searchable > 0 {
                    Text(L10n.fmt("%@ files to search in %@", model.status.searchable.formatted(), folders))
                }
                if let hotkey = model.hotkey {
                    HStack(spacing: PerglassesTokens.homeHotkeySpacing) {
                        Keycaps(caps: hotkey.caps, size: PerglassesTokens.homeHotkeyCapSize)
                        Text(L10n.tr("opens Perglasses from any app"))
                    }
                }
            }
            .font(.system(size: PerglassesTokens.fontCaption))
            .foregroundStyle(.tertiary)
            .padding(.top, PerglassesTokens.homeFooterTopPadding)
        }
        .padding(.bottom, PerglassesTokens.homeBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { search.focusField() }
        .task(id: model.status.files) {
            var counts: [FileKind: Int] = [:]
            for summary in await engine.rootSummaries() { counts.merge(summary.kinds, uniquingKeysWith: +) }
            kinds = counts
        }
    }

    /// With code search on, one of code's too.
    private var examples: [(text: String, kind: ResultGroupKind)] {
        Self.examples + (model.hasCode ? [("code: where the settings are saved", .code)] : [])
    }

    private var folders: String {
        let names = model.settings.roots.map(\.lastPathComponent)
        return names.count <= 3 ? names.formatted(.list(type: .and)) : L10n.fmt("%@ folders", names.count.formatted())
    }
}

/// The app's icon with its own glow (the find in the D) spread soft around it: the window's empty states.
private struct BrandMark: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: PerglassesTokens.homeBrandSize, height: PerglassesTokens.homeBrandSize)
            .shadow(color: Brand.indigo.opacity(PerglassesTokens.homeBrandShadowOpacity),
                    radius: PerglassesTokens.homeBrandShadowRadius,
                    y: PerglassesTokens.homeBrandShadowY)
            .background {
                Circle()
                    .fill(RadialGradient(
                        colors: [
                            Brand.sky.opacity(PerglassesTokens.homeGlowStrongOpacity),
                            Brand.blue.opacity(PerglassesTokens.homeGlowSoftOpacity),
                            .clear
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: PerglassesTokens.homeBrandGlowRadius
                    ))
                    .frame(width: PerglassesTokens.homeBrandGlowSize, height: PerglassesTokens.homeBrandGlowSize)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

/// An example query: the kind it finds, the words; a click searches for it.
private struct ExampleChip: View {
    let text: String
    let kind: ResultGroupKind
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: PerglassesTokens.homeChipSpacing) {
                Image(systemName: kind.symbol)
                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                    .foregroundStyle(Brand.blue)
                Text(text)
            }
            .font(.system(size: PerglassesTokens.homeFontChip))
            .padding(.horizontal, PerglassesTokens.homeChipHorizontalPadding)
            .padding(.vertical, PerglassesTokens.homeChipVerticalPadding)
            .background(Capsule().fill(Brand.blue.opacity(hovering ? PerglassesTokens.homeChipHoverOpacity : PerglassesTokens.homeChipRestOpacity)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.fmt("Search for “%@”", text))
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onDisappear { if hovering { NSCursor.pop() } }
    }
}

/// Lays children out in rows, wrapping like text.
struct FlowRow: Layout {
    var spacing: CGFloat = PerglassesTokens.flowRowDefaultSpacing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.items.isEmpty {
                rows.append(current)
                current = ([index], size.width, size.height)
            } else {
                current = (current.items + [index], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// Dismissible scope banner shown when filtering inside a saved AI Folder.
private struct ActiveAIFolderBanner: View {
    let folder: AIFolder
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: PerglassesTokens.aiFolderChipSpacing) {
            Image(systemName: folder.icon)
                .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(L10n.fmt("AI Folder: %@", folder.name))
                .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
            if !folder.pinnedPaths.isEmpty {
                Text(L10n.fmt("%@ pinned", folder.pinnedPaths.count.formatted()))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button(action: onClear) {
                Label(L10n.tr("Clear"), systemImage: "xmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: PerglassesTokens.fontCaption))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, PerglassesTokens.scopeBarHorizontalPadding)
        .padding(.vertical, PerglassesTokens.scopeBarVerticalPadding)
        .background(Color.accentColor.opacity(PerglassesTokens.aiFolderChipFillOpacity))
    }
}

/// Native macOS sheet for saving the current search or Deep Search result set as an AI Folder.
private struct SaveAIFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var mode: AIFolder.Mode = .hybrid
    let itemCount: Int
    let onSave: (String, AIFolder.Mode) -> Void

    init(defaultName: String, itemCount: Int, onSave: @escaping (String, AIFolder.Mode) -> Void) {
        _name = State(initialValue: defaultName.isEmpty ? L10n.tr("Untitled AI Folder") : defaultName)
        self.itemCount = itemCount
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L10n.tr("Save as AI Folder")) {
                    TextField(L10n.tr("Folder Name"), text: $name)
                    Picker(L10n.tr("Mode"), selection: $mode) {
                        Text(L10n.tr("Hybrid (Pinned + Live)")).tag(AIFolder.Mode.hybrid)
                        Text(L10n.tr("Pinned Results Only")).tag(AIFolder.Mode.pinned)
                        Text(L10n.tr("Live Query")).tag(AIFolder.Mode.liveQuery)
                    }
                    Text(L10n.fmt("Includes %@ result items from the current view.", itemCount.formatted()))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer(minLength: 0)
                Button(L10n.tr("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    onSave(name, mode)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(PerglassesTokens.aiFolderSheetPadding)
        }
        .frame(
            minWidth: PerglassesTokens.aiFolderSheetMinWidth,
            idealWidth: PerglassesTokens.aiFolderSheetIdealWidth,
            minHeight: PerglassesTokens.aiFolderSheetMinHeight,
            idealHeight: PerglassesTokens.aiFolderSheetIdealHeight
        )
    }
}
