import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import Observation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, workflows, indexing, permissions, aiStorage, about

    var title: String {
        switch self {
        case .general: L10n.tr("General")
        case .workflows: L10n.tr("Plugins & Workflows")
        case .indexing: L10n.tr("Folders & Code")
        case .permissions: L10n.tr("Permissions & Trust")
        case .aiStorage: L10n.tr("AI & Storage")
        case .about: L10n.tr("About")
        }
    }

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .workflows: "puzzlepiece.extension.fill"
        case .indexing: "folder.fill"
        case .permissions: "hand.raised.fill"
        case .aiStorage: "sparkles"
        case .about: "info"
        }
    }

    var badgeTint: Color {
        switch self {
        case .general: .gray
        case .workflows: .indigo
        case .indexing: .blue
        case .permissions: .orange
        case .aiStorage: .purple
        case .about: .teal
        }
    }
}

/// Native macOS 27 Sidebar Settings (`NavigationSplitView`) with 6 timeless panes.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let state: SettingsState
    /// Folders → Add Folders…, a sheet on this window.
    let addSheet: AddFoldersController
    /// Code → Add Folders… (code search's folders), a sheet on this window.
    let codeSheet: AddFoldersController
    private unowned let app: AppController
    private var window: NSWindow?

    init(app: AppController) {
        self.app = app
        state = SettingsState(app: app)
        addSheet = AddFoldersController(app: app)
        codeSheet = AddFoldersController(app: app, code: true)
        super.init()
        state.addFolders = { [weak self] in self?.addFolders() }
        state.addCodeFolders = { [weak self] in self?.addCodeFolders() }
        for sheet in [addSheet, codeSheet] {
            sheet.onAdded = { [weak self] in
                guard let self else { return }
                Task { await self.state.refresh() }
            }
        }
    }

    /// Opens Add Folders on the Folders tab.
    func addFolders() {
        addSheet.begin(on: window)
    }

    /// Opens the code folders' sheet on the Code tab.
    func addCodeFolders() {
        codeSheet.begin(on: window)
    }

    private static let autosaveName = NSWindow.FrameAutosaveName(WindowFramePlacer.settingsAutosaveName)
    private static let defaultWindowSize = CGSize(
        width: PerglassesTokens.settingsWindowDefaultWidth,
        height: PerglassesTokens.settingsWindowDefaultHeight
    )
    private static let minWindowSize = CGSize(
        width: PerglassesTokens.settingsWindowMinWidth,
        height: PerglassesTokens.settingsWindowMinHeight
    )

    var isVisible: Bool { window?.isVisible == true }
    var liveWindow: NSWindow? { window }

    func show(_ tab: SettingsTab = .general) {
        let window = self.window ?? makeWindow()
        ensureValidFrame(for: window)
        state.tab = tab
        Task { await state.refresh() }
        app.present(window)
    }

    var selectedTab: SettingsTab { state.tab }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsRootView(state: state).appLayoutDirection())
        hosting.sizingOptions = []
        hosting.view.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        hosting.view.frame = NSRect(origin: .zero, size: Self.defaultWindowSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("Settings")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = Self.minWindowSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = hosting

        let visibleFrame = currentVisibleFrame(for: window)
        let effectiveMin = WindowFramePlacer.effectiveMinimumSize(Self.minWindowSize, in: visibleFrame)
        let savedFrame = WindowFramePlacer.parseAutosaveFrame(
            UserDefaults.standard.string(forKey: WindowFramePlacer.settingsAutosaveDefaultsKey)
        )

        if let savedFrame, WindowFramePlacer.isValidFrame(savedFrame, minimumSize: effectiveMin),
           window.setFrameUsingName(Self.autosaveName) {
            let resolved = WindowFramePlacer.restoredOrDefaultFrame(
                restoredFrame: window.frame,
                defaultSize: Self.defaultWindowSize,
                minimumSize: Self.minWindowSize,
                in: visibleFrame
            )
            if resolved.frame != window.frame {
                window.setFrame(resolved.frame, display: false)
            }
        } else {
            let centered = WindowFramePlacer.centeredFrame(size: Self.defaultWindowSize, in: visibleFrame)
            window.setFrame(centered, display: false)
        }
        persistFrameIfValid(window)

        self.window = window
        state.selectTab = { [weak self] tab in
            self?.state.tab = tab
        }
        return window
    }

    private func currentVisibleFrame(for window: NSWindow? = nil) -> NSRect {
        (window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(
                x: 0,
                y: 0,
                width: PerglassesTokens.fallbackScreenWidth,
                height: PerglassesTokens.fallbackScreenHeight
            )
    }

    private func ensureValidFrame(for window: NSWindow) {
        let visibleFrame = currentVisibleFrame(for: window)
        let resolved = WindowFramePlacer.restoredOrDefaultFrame(
            restoredFrame: window.frame,
            defaultSize: Self.defaultWindowSize,
            minimumSize: Self.minWindowSize,
            in: visibleFrame
        )
        if resolved.frame != window.frame {
            window.setFrame(resolved.frame, display: false)
            persistFrameIfValid(window)
        }
    }

    private func persistFrameIfValid(_ window: NSWindow) {
        let visibleFrame = currentVisibleFrame(for: window)
        let effectiveMin = WindowFramePlacer.effectiveMinimumSize(Self.minWindowSize, in: visibleFrame)
        guard WindowFramePlacer.shouldPersistFrame(window.frame, minimumSize: effectiveMin) else {
            return
        }
        window.saveFrame(usingName: Self.autosaveName)
    }

    func windowDidMove(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            persistFrameIfValid(window)
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            persistFrameIfValid(window)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window {
            persistFrameIfValid(window)
        }
        state.waitingForSpotlightHandoff = false
        addSheet.end()
        codeSheet.end()
        window?.contentViewController = nil
        window = nil
        app.windowClosed()
    }

    func snapshot(to url: URL) throws {
        if let window, window.isVisible, (try? Snapshot.capture(window, to: url)) != nil {
            return
        }
        try Snapshot.write(window, to: url)
    }
}

@Observable
final class SettingsState {
    var tab = SettingsTab.general
    private(set) var summaries: [Engine.RootSummary]?
    private(set) var codeSummaries: [Engine.RootSummary] = []
    private(set) var indexSize: Int64 = 0
    private(set) var codeIndexSize: Int64 = 0
    var launchAtLogin = false
    var loginProblem: String?
    var checksForUpdates = false
    var clipboardPaused = false
    var defaultCurrency = "USD"
    var liveFXRatesEnabled = true
    var doubleTapCommandEnabled = false
    var contactsSearchEnabled = false
    var calendarSearchEnabled = false
    var remindersSearchEnabled = false
    var contactsAuthStatus: PersonalDataAuthorizationStatus = .notRequested
    var calendarAuthStatus: PersonalDataAuthorizationStatus = .notRequested
    var remindersAuthStatus: PersonalDataAuthorizationStatus = .notRequested
    var browserBookmarksEnabled = false
    var browserOpenTabsEnabled = false
    var enabledBrowsers: Set<BrowserKind> = Set(BrowserKind.allCases)
    var fxRateAttribution = L10n.tr("Offline reference rate")
    var menuBarSearchEnabled = true
    var shortcuts: [ShortcutItem] = []
    private(set) var clipboardCount = 0
    private(set) var clipboardBlobBytes: Int64 = 0
    private(set) var handoffStatus: SpotlightHandoff.Status = .available
    var waitingForSpotlightHandoff = false
    var handoffMessage: String?
    var handoffSuccessNote: String?
    var importSummary: String?
    var snippets: [SnippetItem] = []
    var actions: [LauncherAction] = []
    var webSearches: [WebSearchTemplate] = []
    var recipes: [RecipeIR] = []
    var packState = PluginPackState()
    var workflows: [PGFlowDocument] = []
    var pendingImportFlow: PGFlowDocument?
    var configuringPack: PluginPackID?
    var indexingSegment = 0
    var aiStorageSegment = 0
    var synthesisConfig = SynthesisConfig()
    var windowConfig = WindowShortcutsConfig()
    var rectangleImportSummary: String?
    @ObservationIgnored let app: AppController
    @ObservationIgnored var selectTab: (SettingsTab) -> Void = { _ in }
    @ObservationIgnored var addFolders: () -> Void = {}
    @ObservationIgnored var addCodeFolders: () -> Void = {}

    init(app: AppController) {
        self.app = app
    }

    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var refreshPending = false

    var model: AppModel { app.model }

    func refresh() async {
        lastRefresh = Date()
        launchAtLogin = app.launchesAtLogin
        checksForUpdates = app.updates.automaticallyChecks
        clipboardPaused = app.model.settings.clipboardPaused
        defaultCurrency = app.model.settings.defaultCurrency
        liveFXRatesEnabled = app.model.settings.liveFXRatesEnabled
        doubleTapCommandEnabled = app.model.settings.doubleTapCommandEnabled
        contactsSearchEnabled = app.model.settings.contactsSearchEnabled
        calendarSearchEnabled = app.model.settings.calendarSearchEnabled
        remindersSearchEnabled = app.model.settings.remindersSearchEnabled
        contactsAuthStatus = ContactsIndex.authorizationStatus()
        calendarAuthStatus = CalendarRemindersIndex.calendarAuthorizationStatus()
        remindersAuthStatus = CalendarRemindersIndex.remindersAuthorizationStatus()
        await app.permissions.refresh(includeBroker: true)
        browserBookmarksEnabled = app.model.settings.browserBookmarksEnabled
        browserOpenTabsEnabled = app.model.settings.browserOpenTabsEnabled
        let loadedBrowsers = Set(app.model.settings.enabledBrowsers.compactMap(BrowserKind.init(rawValue:)))
        enabledBrowsers = loadedBrowsers.isEmpty ? Set(BrowserKind.allCases) : loadedBrowsers
        fxRateAttribution = app.launcher.currencyRates.snapshot.localizedAttributionText
        menuBarSearchEnabled = app.model.settings.menuBarSearchEnabled
        shortcuts = app.launcher.shortcutsCatalog.allShortcuts
        app.launcher.shortcutsCatalog.onUpdate = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.shortcuts = self.app.launcher.shortcutsCatalog.allShortcuts
            }
        }
        app.launcher.shortcutsCatalog.refreshInBackground()
        let clipStats = app.launcher.clipboard?.stats() ?? (count: 0, blobBytes: 0)
        clipboardCount = clipStats.count
        clipboardBlobBytes = clipStats.blobBytes
        handoffStatus = SpotlightHandoff.status(currentHotkey: app.model.hotkey)
        if handoffStatus == .claimedByPerglasses {
            waitingForSpotlightHandoff = false
        }
        snippets = app.launcher.dataStore.snippets
        actions = app.launcher.dataStore.actions
        webSearches = app.launcher.dataStore.webSearches
        recipes = app.launcher.recipeStore.recipes
        packState = app.launcher.pluginStore.packState
        workflows = app.launcher.pluginStore.workflows
        synthesisConfig = app.launcher.synthesisConfig
        windowConfig = app.launcher.windowManager.config
        app.control.refresh()
        indexSize = app.engine.indexSize
        codeIndexSize = app.engine.codeIndexSize
        codeSummaries = await app.engine.rootSummaries(code: true)
        summaries = await app.engine.rootSummaries()
    }

    /// The index changed: refresh the folder counts, at most every 2 s while files are being indexed.
    func statusChanged() {
        guard !refreshPending else { return }
        refreshPending = true
        let wait = max(0, 2 - Date().timeIntervalSince(lastRefresh))
        Task {
            try? await Task.sleep(for: .seconds(wait))
            refreshPending = false
            await refresh()
        }
    }

    /// Ready to be drawn (debug snapshots wait for this).
    var isLoaded: Bool { summaries != nil }

    /// Live-polls macOS `com.apple.symbolichotkeys` (key `64`) + `CopySymbolicHotKeys`.
    /// When the user opened Keyboard Shortcuts from Perglasses and disables Spotlight's `⌘Space`,
    /// Perglasses automatically claims `⌘Space` without requiring a restart.
    func pollSpotlightHandoff() {
        let nextStatus = SpotlightHandoff.status(currentHotkey: app.model.hotkey)
        if handoffStatus != nextStatus {
            handoffStatus = nextStatus
        }
        if nextStatus == .claimedByPerglasses {
            waitingForSpotlightHandoff = false
            handoffMessage = nil
        } else if waitingForSpotlightHandoff, nextStatus == .available {
            claimCommandSpace(automatic: true)
        }
    }

    func openKeyboardShortcutsForHandoff() {
        waitingForSpotlightHandoff = true
        handoffMessage = nil
        handoffSuccessNote = nil
        SpotlightHandoff.openKeyboardShortcutsSettings()
    }

    func claimCommandSpace(automatic: Bool = false) {
        guard let combo = KeyCombo("cmd+space") else { return }
        if let err = app.setHotkey(combo) {
            handoffMessage = err
            handoffSuccessNote = nil
        } else {
            handoffMessage = nil
            waitingForSpotlightHandoff = false
            handoffSuccessNote = automatic
                ? L10n.tr("⌘Space was freed and claimed automatically.")
                : L10n.tr("⌘Space is now active for Quick Search.")
        }
        handoffStatus = SpotlightHandoff.status(currentHotkey: app.model.hotkey)
    }

    func refreshPersonalDataAuthStatuses() {
        contactsAuthStatus = ContactsIndex.authorizationStatus()
        calendarAuthStatus = CalendarRemindersIndex.calendarAuthorizationStatus()
        remindersAuthStatus = CalendarRemindersIndex.remindersAuthorizationStatus()
    }

    func toggleContactsSearch(_ enabled: Bool) {
        contactsSearchEnabled = enabled
        app.setContactsSearchEnabled(enabled)
        guard enabled else {
            contactsAuthStatus = ContactsIndex.authorizationStatus()
            return
        }
        Task {
            let status = await ContactsIndex.requestAuthorization()
            contactsAuthStatus = status
            if status == .authorized {
                app.launcher.contactsIndex.refreshIfEnabled(force: true)
            }
        }
    }

    func toggleCalendarSearch(_ enabled: Bool) {
        calendarSearchEnabled = enabled
        app.setCalendarSearchEnabled(enabled)
        guard enabled else {
            calendarAuthStatus = CalendarRemindersIndex.calendarAuthorizationStatus()
            return
        }
        Task {
            let status = await CalendarRemindersIndex.requestCalendarAuthorization()
            calendarAuthStatus = status
            if status == .authorized {
                app.launcher.calendarRemindersIndex.refreshCalendarIfEnabled(force: true)
            }
        }
    }

    func toggleRemindersSearch(_ enabled: Bool) {
        remindersSearchEnabled = enabled
        app.setRemindersSearchEnabled(enabled)
        guard enabled else {
            remindersAuthStatus = CalendarRemindersIndex.remindersAuthorizationStatus()
            return
        }
        Task {
            let status = await CalendarRemindersIndex.requestRemindersAuthorization()
            remindersAuthStatus = status
            if status == .authorized {
                app.launcher.calendarRemindersIndex.refreshRemindersIfEnabled(force: true)
            }
        }
    }

    func toggleBrowserBookmarks(_ enabled: Bool) {
        browserBookmarksEnabled = enabled
        app.setBrowserBookmarksEnabled(enabled)
    }

    func toggleBrowserOpenTabs(_ enabled: Bool) {
        browserOpenTabsEnabled = enabled
        app.setBrowserOpenTabsEnabled(enabled)
    }

    func toggleBrowser(_ browser: BrowserKind, enabled: Bool) {
        if enabled {
            enabledBrowsers.insert(browser)
        } else {
            enabledBrowsers.remove(browser)
        }
        app.setBrowserEnabled(browser, enabled)
    }
}

/// Native macOS 27 Sidebar Settings shell (`NavigationSplitView` + grouped detail forms).
private struct SettingsRootView: View {
    @Bindable var state: SettingsState

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsTab?>(
                get: { state.tab },
                set: { if let next = $0 { state.tab = next } }
            )) {
                sidebarRow(.general)
                sidebarRow(.workflows)
                sidebarRow(.indexing)
                sidebarRow(.permissions)
                sidebarRow(.aiStorage)
                sidebarRow(.about)
            }
            .listStyle(.sidebar)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(
                min: PerglassesTokens.settingsSidebarMinWidth,
                ideal: PerglassesTokens.settingsSidebarIdealWidth,
                max: PerglassesTokens.settingsSidebarMaxWidth
            )
        } detail: {
            Group {
                switch state.tab {
                case .general: GeneralSettings(state: state)
                case .workflows: PluginsWorkflowsSettings(state: state)
                case .indexing: IndexingSettings(state: state)
                case .permissions: PermissionsTrustSettings(state: state)
                case .aiStorage: AIStorageSettings(state: state)
                case .about: AboutSettings()
                }
            }
            .navigationTitle(state.tab.title)
        }
        .frame(
            minWidth: PerglassesTokens.settingsWindowMinWidth,
            minHeight: PerglassesTokens.settingsWindowMinHeight
        )
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        HStack(spacing: PerglassesTokens.settingsSidebarRowSpacing) {
            SettingsIconBadge(symbol: tab.symbol, tint: tab.badgeTint, style: .sidebar)
            Text(tab.title)
                .lineLimit(1)
        }
        .tag(tab)
    }
}

struct ClipboardSnippetsSettings: View {
    @Bindable var state: SettingsState
    @AppStorage(AutoPasteService.restoreClipboardDefaultsKey, store: AppSettings.defaults)
    private var restoreClipboardAfterPaste = false
    @State private var showingNewSnippet = false
    @State private var editingSnippet: SnippetItem?

    var body: some View {
        Form {
            Section(L10n.tr("Clipboard History")) {
                HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                        Text(L10n.tr("Open Clipboard & Snippets"))
                        Text(L10n.tr("Press this shortcut from any app to browse history and snippets."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                    ShortcutRecorder(
                        combo: state.model.clipboardHotkey ?? KeyCombo(state.model.settings.clipboardHotkey),
                        apply: { state.app.setClipboardHotkey($0) },
                        listening: { state.app.hotkeyRecording($0) },
                        alignment: .trailing
                    )
                }
                SettingsToggleRow(
                    title: L10n.tr("Restore clipboard after auto-paste"),
                    subtitle: L10n.tr("Restores your previous clipboard contents after pasting a snippet or history item."),
                    isOn: $restoreClipboardAfterPaste
                )
                LabeledContent(L10n.tr("Auto-Paste Permission")) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        let trusted = state.app.launcher.autoPaste.isAccessibilityTrusted
                        SettingsStatusIndicator(
                            label: trusted ? L10n.tr("Granted") : L10n.tr("Not Granted"),
                            tint: trusted ? .green : .orange
                        )
                        if !trusted {
                            Button(L10n.tr("Open Settings…")) {
                                state.app.control.openAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                SettingsToggleRow(
                    title: L10n.tr("Pause clipboard capture"),
                    subtitle: L10n.tr("Stores history locally for 30 days (up to 1,000 items). Never shared with AI agents."),
                    isOn: Binding(get: { state.clipboardPaused }, set: { paused in
                        state.clipboardPaused = paused
                        state.app.setClipboardPaused(paused)
                    })
                )
                LabeledContent(L10n.tr("Privacy Filter")) {
                    Text(L10n.tr("Passwords and concealed items are excluded automatically"))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                LabeledContent(L10n.tr("Stored History")) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(L10n.fmt("%@ items · %@", state.clipboardCount.formatted(), LocaleFormatters.byteCount(state.clipboardBlobBytes)))
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button(L10n.tr("Clear History"), role: .destructive) {
                            try? state.app.launcher.clipboard?.clearAll()
                            Task { await state.refresh() }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(L10n.tr("Snippets")) {
                if state.snippets.isEmpty {
                    Text(L10n.tr("No snippets yet. Add one here or create a paste workflow."))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.snippets) { snippet in
                        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                            SettingsIconBadge(symbol: "text.quote", tint: .orange, style: .row)
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                Text(snippet.name)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                    .lineLimit(1)
                                Text(snippet.keyword.isEmpty ? snippet.category : "\(snippet.keyword) · \(snippet.category)")
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            HStack(spacing: PerglassesTokens.settingsWorkflowActionSpacing) {
                                if let hk = snippet.hotkey, let combo = KeyCombo(hk) {
                                    SettingsShortcutPill(text: combo.display)
                                }
                                Menu {
                                    Button {
                                        editingSnippet = snippet
                                    } label: {
                                        Label(L10n.tr("Edit…"), systemImage: "pencil")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        deleteSnippet(snippet)
                                    } label: {
                                        Label(L10n.tr("Delete"), systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.system(size: PerglassesTokens.fontBodyPlus))
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help(L10n.tr("Snippet actions"))
                                .accessibilityLabel(L10n.fmt("Actions for %@", snippet.name))
                            }
                        }
                        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        showingNewSnippet = true
                    } label: {
                        Label(L10n.tr("Add Snippet…"), systemImage: "plus")
                    }
                    .controlSize(.small)
                    Spacer()
                }
                if let summary = state.importSummary {
                    Text(summary)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingNewSnippet) {
            SnippetEditorSheet(
                existing: nil,
                onValidateHotkey: { state.app.hotkeyConflictMessage(for: $0) },
                onListening: { state.app.hotkeyRecording($0) },
                onSave: { saveSnippet($0) }
            )
        }
        .sheet(item: $editingSnippet) { item in
            SnippetEditorSheet(
                existing: item,
                onValidateHotkey: { state.app.hotkeyConflictMessage(for: $0, excluding: "snippet:\(item.id)") },
                onListening: { state.app.hotkeyRecording($0) },
                onSave: { saveSnippet($0) }
            )
        }
    }

    @discardableResult
    private func saveSnippet(_ item: SnippetItem) -> String? {
        var list = state.app.launcher.dataStore.snippets
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
        } else {
            list.append(item)
        }
        do {
            try state.app.launcher.dataStore.saveSnippets(list)
            state.snippets = state.app.launcher.dataStore.snippets
            state.app.reloadDynamicHotkeys()
            return nil
        } catch {
            let msg = L10n.fmt("Could not save snippet: %@", error.localizedDescription)
            state.importSummary = msg
            return msg
        }
    }

    private func deleteSnippet(_ item: SnippetItem) {
        let list = state.app.launcher.dataStore.snippets.filter { $0.id != item.id }
        do {
            try state.app.launcher.dataStore.saveSnippets(list)
            state.snippets = state.app.launcher.dataStore.snippets
            state.app.reloadDynamicHotkeys()
        } catch {
            state.importSummary = L10n.fmt("Could not delete snippet: %@", error.localizedDescription)
        }
    }

}

struct WindowManagementSettings: View {
    @Bindable var state: SettingsState
    @AppStorage(WindowManager.dragSnapDefaultsKey, store: AppSettings.defaults)
    private var dragSnapEnabled = false
    @State private var newIgnoredBundleID = ""

    var body: some View {
        Form {
            Section(L10n.tr("Behavior")) {
                LabeledContent(L10n.tr("Shortcut Presets")) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Button(L10n.tr("Import from Rectangle")) {
                            state.rectangleImportSummary = state.app.launcher.windowManager.importRectangleShortcuts()
                            state.app.reloadDynamicHotkeys()
                            state.windowConfig = state.app.launcher.windowManager.config
                        }
                        .controlSize(.small)
                        Button(L10n.tr("Reset Defaults")) {
                            state.app.launcher.windowManager.resetToDefaults()
                            state.app.reloadDynamicHotkeys()
                            state.windowConfig = state.app.launcher.windowManager.config
                            state.rectangleImportSummary = L10n.tr("Restored default window shortcuts.")
                        }
                        .controlSize(.small)
                    }
                }
                if let msg = state.rectangleImportSummary {
                    Text(msg)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }

                LabeledContent(L10n.tr("Window gap")) {
                    Stepper(
                        value: Binding(
                            get: { state.windowConfig.windowGap },
                            set: { next in
                                state.app.launcher.windowManager.setWindowGap(next)
                                state.windowConfig = state.app.launcher.windowManager.config
                            }
                        ),
                        in: 0...PerglassesTokens.windowGapMax,
                        step: PerglassesTokens.windowGapStep
                    ) {
                        Text(L10n.fmt("%lld pt", Int(state.windowConfig.windowGap)))
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                    }
                }

                SettingsToggleRow(
                    title: L10n.tr("Cycle halves and thirds on repeated press"),
                    subtitle: L10n.tr("Pressing Left Half or Right Half again cycles between 1/2, 2/3, and 1/3 width."),
                    isOn: Binding(
                        get: { state.windowConfig.cycleOnRepeat },
                        set: { on in
                            state.app.launcher.windowManager.setCycleOnRepeat(on)
                            state.windowConfig = state.app.launcher.windowManager.config
                        }
                    )
                )

                SettingsToggleRow(
                    title: L10n.tr("Drag windows to screen edges to snap"),
                    subtitle: L10n.tr("Shows a translucent snap preview when dragging a window to screen edges or corners."),
                    isOn: Binding(
                        get: { dragSnapEnabled },
                        set: { on in
                            dragSnapEnabled = on
                            state.app.launcher.windowManager.dragSnapEnabled = on
                        }
                    )
                )
            }

            Section(L10n.tr("Window Shortcuts")) {
                ForEach(WindowAction.allCases) { action in
                    HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                        Image(systemName: action.symbol)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                        Text(action.localizedTitle)
                            .font(.system(size: PerglassesTokens.fontBody))
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        ShortcutRecorder(
                            combo: state.windowConfig.shortcutSpec(for: action).flatMap(KeyCombo.init),
                            apply: { combo in
                                if let conflict = state.app.hotkeyConflictMessage(for: combo, excluding: "window:\(action.rawValue)") {
                                    return conflict
                                }
                                state.app.launcher.windowManager.setShortcut(combo.spec, for: action)
                                state.app.reloadDynamicHotkeys()
                                state.windowConfig = state.app.launcher.windowManager.config
                                return nil
                            },
                            listening: { state.app.hotkeyRecording($0) },
                            onClear: {
                                state.app.launcher.windowManager.setShortcut(nil, for: action)
                                state.app.reloadDynamicHotkeys()
                                state.windowConfig = state.app.launcher.windowManager.config
                            },
                            alignment: .trailing
                        )
                    }
                }
            }

            Section(L10n.tr("Ignored Apps")) {
                HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                    TextField("", text: $newIgnoredBundleID, prompt: Text(verbatim: L10n.tr("Bundle ID, e.g. com.apple.Terminal")))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .ltrPinned()
                        .accessibilityLabel(L10n.tr("Ignored app bundle identifier"))
                    Button(L10n.tr("Ignore")) {
                        state.app.launcher.windowManager.addIgnoredBundleID(newIgnoredBundleID)
                        state.windowConfig = state.app.launcher.windowManager.config
                        newIgnoredBundleID = ""
                    }
                    .disabled(newIgnoredBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(state.windowConfig.ignoredBundleIDs, id: \.self) { bid in
                    HStack {
                        Text(verbatim: bid)
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .ltrPinned()
                        Spacer()
                        Button {
                            state.app.launcher.windowManager.removeIgnoredBundleID(bid)
                            state.windowConfig = state.app.launcher.windowManager.config
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.fmt("Remove %@ from ignore list", bid))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct SynthesisRecipesSettings: View {
    @Bindable var state: SettingsState
    @State private var showingImportRecipe = false
    @State private var apiKeyInput = ""
    @State private var apiKeyStatus: String?
    @State private var mcpInstalled = GravitasMCPInstaller.isInstalled()
    @State private var mcpStatusMessage: String?

    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                        Text(L10n.tr("Gravitas MCP Server"))
                            .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                        SettingsStatusIndicator(
                            label: mcpInstalled ? L10n.tr("Installed") : L10n.tr("Not configured"),
                            tint: mcpInstalled ? .green : .orange
                        )
                    }
                    Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Button(mcpInstalled ? L10n.tr("Reinstall MCP") : L10n.tr("Install Perglasses MCP in Gravitas")) {
                            let helperPath = GravitasMCPInstaller.resolvedHelperPath()
                            do {
                                try GravitasMCPInstaller.install(helperPath: helperPath)
                                mcpInstalled = GravitasMCPInstaller.isInstalled()
                                mcpStatusMessage = L10n.tr("Registered Perglasses MCP in Gravitas config")
                            } catch {
                                mcpStatusMessage = L10n.fmt("Could not update MCP config: %@", error.localizedDescription)
                            }
                        }
                        .controlSize(.small)
                        Button(L10n.tr("Copy Config")) {
                            let snippet = GravitasMCPInstaller.configSnippet(helperPath: GravitasMCPInstaller.resolvedHelperPath())
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(snippet, forType: .string)
                            mcpStatusMessage = L10n.tr("Copied MCP JSON snippet to clipboard")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                if let mcpStatusMessage {
                    Text(mcpStatusMessage)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L10n.tr("Integrations & MCP"))
            } footer: {
                Text(L10n.tr("Registers Perglasses in ~/.gemini/antigravity/mcp_config.json so Talk to Result (⌘T) works in Gravitas without editing JSON manually."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker(L10n.tr("Provider"), selection: Binding(
                    get: { state.synthesisConfig.provider },
                    set: { provider in
                        let next = SynthesisConfig(provider: provider)
                        state.synthesisConfig = next
                        state.app.launcher.updateSynthesisConfig(next)
                        apiKeyStatus = SynthesisKeychain.loadAPIKey(for: provider) != nil
                            ? L10n.tr("API key stored in macOS Keychain") : nil
                    }
                )) {
                    ForEach(SynthesisProvider.allCases) { p in
                        Text(p.localizedTitle).tag(p)
                    }
                }

                if state.synthesisConfig.provider != .offline {
                    TextField(
                        L10n.tr("Base URL"),
                        text: Binding(
                            get: { state.synthesisConfig.baseURL },
                            set: { val in
                                var next = state.synthesisConfig
                                next.baseURL = val
                                state.synthesisConfig = next
                                state.app.launcher.updateSynthesisConfig(next)
                            }
                        ),
                        prompt: Text(verbatim: "http://127.0.0.1:11434/v1")
                    )
                    .ltrPinned()
                    TextField(
                        L10n.tr("Model"),
                        text: Binding(
                            get: { state.synthesisConfig.model },
                            set: { val in
                                var next = state.synthesisConfig
                                next.model = val
                                state.synthesisConfig = next
                                state.app.launcher.updateSynthesisConfig(next)
                            }
                        ),
                        prompt: Text(verbatim: "qwen2.5:7b")
                    )
                    .ltrPinned()
                }

                if state.synthesisConfig.provider.requiresAPIKey {
                    HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                        SecureField(
                            L10n.tr("API Key"),
                            text: $apiKeyInput,
                            prompt: Text(verbatim: L10n.tr("Stored in macOS Keychain"))
                        )
                        Button(L10n.tr("Save")) {
                            let ok = SynthesisKeychain.saveAPIKey(apiKeyInput, for: state.synthesisConfig.provider)
                            apiKeyInput = ""
                            apiKeyStatus = ok ? L10n.tr("Saved in macOS Keychain") : L10n.tr("Could not save key to Keychain")
                        }
                        .controlSize(.small)
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button(L10n.tr("Clear")) {
                            SynthesisKeychain.deleteAPIKey(for: state.synthesisConfig.provider)
                            apiKeyInput = ""
                            apiKeyStatus = L10n.tr("Cleared Keychain entry")
                        }
                        .controlSize(.small)
                    }
                    if let apiKeyStatus {
                        Text(apiKeyStatus)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L10n.tr("AI Synthesis"))
            } footer: {
                Text(L10n.tr("Used when you type “? ” in Quick Search or press ⌘↩ to generate a workflow from plain language."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("Saved Recipes")) {
                if state.recipes.isEmpty {
                    Text(L10n.tr("No saved recipes yet. Type “? ” in Quick Search and press ⌘P to save one."))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.recipes) { recipe in
                        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                            SettingsIconBadge(
                                symbol: recipe.usesAI ? "sparkles" : "bolt.fill",
                                tint: recipe.usesAI ? .purple : .accentColor,
                                style: .row
                            )
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                                    Text(recipe.name)
                                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                        .lineLimit(1)
                                    if recipe.usesAI {
                                        Text(L10n.tr("AI"))
                                            .font(.system(size: PerglassesTokens.fontMicro, weight: .bold))
                                            .foregroundStyle(Color.purple)
                                            .padding(.horizontal, PerglassesTokens.synthesisAIBadgePaddingH)
                                            .padding(.vertical, PerglassesTokens.synthesisAIBadgePaddingV)
                                            .background(
                                                RoundedRectangle(cornerRadius: PerglassesTokens.synthesisAIBadgeCornerRadius, style: .continuous)
                                                    .fill(Color.purple.opacity(PerglassesTokens.synthesisAIBadgeOpacity))
                                            )
                                    }
                                }
                                let actionLabel = recipe.steps.count == 1
                                    ? L10n.tr("1 action")
                                    : L10n.fmt("%@ actions", recipe.steps.count.formatted())
                                Text(recipe.isApproved ? L10n.fmt("%@ · Verified", actionLabel) : L10n.fmt("%@ · Needs approval", actionLabel))
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            HStack(spacing: PerglassesTokens.settingsWorkflowActionSpacing) {
                                if let hk = recipe.hotkey, let combo = KeyCombo(hk) {
                                    SettingsShortcutPill(text: combo.display)
                                }
                                Menu {
                                    Button {
                                        let md = RecipePortability.exportMarkdown(recipe)
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(md, forType: .string)
                                        state.app.launcher.clipboardMonitor?.ignoreCurrentChange()
                                        state.importSummary = L10n.fmt("Copied “%@” as Markdown.", recipe.name)
                                    } label: {
                                        Label(L10n.tr("Copy as Markdown"), systemImage: "doc.on.doc")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        try? state.app.launcher.recipeStore.delete(id: recipe.id)
                                        state.recipes = state.app.launcher.recipeStore.recipes
                                        state.app.reloadDynamicHotkeys()
                                    } label: {
                                        Label(L10n.tr("Delete Recipe"), systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.system(size: PerglassesTokens.fontBodyPlus))
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help(L10n.tr("Recipe actions"))
                                .accessibilityLabel(L10n.fmt("Actions for %@", recipe.name))
                            }
                        }
                        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                        .help("\(recipe.name) · \(recipe.computedTier().localizedBadgeTitle)")
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        showingImportRecipe = true
                    } label: {
                        Label(L10n.tr("Import Recipe…"), systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    Spacer()
                }
                if let summary = state.importSummary {
                    Text(summary)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if state.synthesisConfig.provider.requiresAPIKey {
                apiKeyStatus = SynthesisKeychain.loadAPIKey(for: state.synthesisConfig.provider) != nil
                    ? L10n.tr("API key stored in macOS Keychain") : nil
            }
        }
        .sheet(isPresented: $showingImportRecipe) {
            AdaptiveRecipeImportSheet(
                existingHotkeys: state.app.allAssignedHotkeys(),
                existingRecipeIDs: Set(state.recipes.map(\.id)),
                installedApps: state.app.launcher.appCatalog.allApps,
                onApproveAndPin: { pinned in
                    do {
                        try state.app.launcher.recipeStore.save(pinned)
                        state.recipes = state.app.launcher.recipeStore.recipes
                        state.app.reloadDynamicHotkeys()
                        state.importSummary = L10n.fmt("Imported & pinned “%@” (SHA-256 verified).", pinned.name)
                        return nil
                    } catch {
                        return L10n.fmt("Could not save recipe: %@", error.localizedDescription)
                    }
                }
            )
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        Form {
            Section(L10n.tr("Quick Search")) {
                HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                        Text(L10n.tr("Search shortcut"))
                        Text(L10n.tr("Opens Quick Search from any app."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                    ShortcutRecorder(combo: state.model.hotkey, apply: { combo in
                        let problem = state.app.setHotkey(combo)
                        if problem == nil {
                            state.handoffMessage = nil
                            state.handoffSuccessNote = nil
                            state.pollSpotlightHandoff()
                        }
                        return problem
                    },
                    listening: { state.app.hotkeyRecording($0) },
                    alignment: .trailing)
                }
                spotlightHandoffRow
                if let message = state.handoffMessage {
                    Text(message)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.red)
                }
                SettingsToggleRow(
                    title: L10n.tr("Double-Tap ⌘ to open Quick Search"),
                    subtitle: L10n.tr("Press and release ⌘ twice quickly (<320 ms) without other keys or clicks. Normal shortcuts like ⌘C and ⌘V are ignored."),
                    isOn: Binding(
                        get: { state.doubleTapCommandEnabled },
                        set: { on in
                            state.doubleTapCommandEnabled = on
                            state.app.setDoubleTapCommandEnabled(on)
                        }
                    )
                )
                SettingsToggleRow(
                    title: L10n.tr("Search active app menu bar"),
                    subtitle: L10n.tr("Find and run enabled menu commands from the frontmost app with breadcrumbs and keyboard shortcuts."),
                    isOn: Binding(
                        get: { state.menuBarSearchEnabled },
                        set: { on in
                            state.menuBarSearchEnabled = on
                            state.app.setMenuBarSearchEnabled(on)
                        }
                    )
                )
                if state.menuBarSearchEnabled {
                    LabeledContent(L10n.tr("Menu Bar Access")) {
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            let trusted = state.app.launcher.menuBarCatalog.isAccessibilityTrusted
                            SettingsStatusIndicator(
                                label: trusted ? L10n.tr("Granted") : L10n.tr("Accessibility Required"),
                                tint: trusted ? .green : .orange
                            )
                            if !trusted {
                                Button(L10n.tr("Open Settings…")) {
                                    state.app.control.openAccessibilitySettings()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            Section(L10n.tr("Converter")) {
                Picker(L10n.tr("Default currency"), selection: Binding(
                    get: { state.defaultCurrency },
                    set: { code in
                        state.defaultCurrency = code
                        state.app.setDefaultCurrency(code)
                    }
                )) {
                    ForEach(CurrencyRateStore.pickerCurrencies, id: \.self) { code in
                        Text(verbatim: code).tag(code)
                    }
                }
                SettingsToggleRow(
                    title: L10n.tr("Refresh daily exchange rates"),
                    subtitle: state.liveFXRatesEnabled
                        ? L10n.fmt("%@ · refreshes lazily once per 24 hours (zero keystroke network calls).", state.fxRateAttribution)
                        : L10n.tr("Offline reference rates only · zero network requests."),
                    isOn: Binding(
                        get: { state.liveFXRatesEnabled },
                        set: { on in
                            state.liveFXRatesEnabled = on
                            state.app.setLiveFXRatesEnabled(on)
                            state.fxRateAttribution = state.app.launcher.currencyRates.snapshot.localizedAttributionText
                        }
                    )
                )
            }
            Section(L10n.tr("Startup")) {
                SettingsToggleRow(
                    title: L10n.tr("Open Perglasses when you log in"),
                    subtitle: state.loginProblem ?? L10n.tr("Keeps Quick Search and your shortcuts ready automatically."),
                    subtitleIsError: state.loginProblem != nil,
                    isOn: Binding(get: { state.launchAtLogin }, set: { on in
                        state.loginProblem = state.app.setLaunchAtLogin(on)
                        state.launchAtLogin = state.app.launchesAtLogin
                    })
                )
            }
            if state.app.updates.enabled {
                Section(L10n.tr("Software Updates")) {
                    SettingsToggleRow(
                        title: L10n.tr("Check for updates automatically"),
                        subtitle: L10n.tr("Checks once a day without sending any information about your files."),
                        isOn: Binding(get: { state.checksForUpdates }, set: { on in
                            state.app.updates.automaticallyChecks = on
                            state.checksForUpdates = on
                        })
                    )
                    LabeledContent {
                        Button(L10n.tr("Check Now")) { state.app.updates.checkNow() }
                            .controlSize(.small)
                    } label: {
                        Text(state.model.updateAvailable.map { L10n.fmt("Perglasses %@ is available", $0) }
                             ?? L10n.fmt("Perglasses %@", AppVersionInfo().shortVersion))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: state.tab) {
            guard state.tab == .general else { return }
            state.pollSpotlightHandoff()
            while !Task.isCancelled {
                let delayMs = state.waitingForSpotlightHandoff
                    ? PerglassesTokens.spotlightHandoffPollActiveMs
                    : PerglassesTokens.spotlightHandoffPollIdleMs
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { break }
                state.pollSpotlightHandoff()
            }
        }
        .onDisappear {
            state.waitingForSpotlightHandoff = false
        }
    }

    @ViewBuilder
    private var spotlightHandoffRow: some View {
        switch state.handoffStatus {
        case .claimedByPerglasses:
            HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(state.handoffSuccessNote ?? L10n.tr("⌘Space is active for Quick Search."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        case .available:
            HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(L10n.tr("⌘Space is free — Claim ⌘Space"))
                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                    .foregroundStyle(.green)
                Spacer(minLength: 0)
                Button(L10n.tr("Claim ⌘Space")) {
                    state.claimCommandSpace(automatic: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            }
        case .takenBySpotlight, .takenByOther:
            HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                if state.waitingForSpotlightHandoff {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                }
                Text(handoffConflictPrompt)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(L10n.tr("Keyboard Shortcuts…")) {
                    state.openKeyboardShortcutsForHandoff()
                }
                .controlSize(.small)
            }
        }
    }

    private var handoffConflictPrompt: String {
        if state.waitingForSpotlightHandoff {
            return L10n.tr("Listening for ⌘Space… untick Spotlight in Keyboard Shortcuts to claim it automatically.")
        }
        if case let .takenByOther(conflict) = state.handoffStatus {
            return L10n.fmt("%@. Free ⌘Space in Keyboard Shortcuts to claim it.", conflict)
        }
        return L10n.tr("Disable Spotlight’s ⌘Space in Keyboard Shortcuts to claim it automatically.")
    }
}

struct FolderSettings: View {
    @Bindable var state: SettingsState
    @State private var removing: Engine.RootSummary?

    var body: some View {
        Form {
            Section {
                IndexProgress(model: state.model) { state.app.engine.setPaused(!state.model.status.paused) }
            }
            Section(L10n.tr("Whole-Mac Search")) {
                SettingsToggleRow(
                    title: L10n.tr("Include whole-Mac Spotlight metadata"),
                    subtitle: L10n.tr("Finds files outside your indexed folders (Downloads, Applications, external drives, and Finder tags) with filters like kind:pdf, modified:today, in:downloads, size:>10mb, and tag:work."),
                    isOn: Binding(
                        get: { state.model.settings.spotlightFallbackEnabled },
                        set: { state.app.setSpotlightFallbackEnabled($0) }
                    )
                )
            }
            Section {
                if let summaries = state.summaries {
                    if summaries.isEmpty {
                        Text(L10n.tr("No folders yet. Add the ones Perglasses should search."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(summaries) { summary in
                        FolderStatusRow(summary: summary) { removing = summary }
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            } header: {
                Text(L10n.tr("Indexed Folders"))
            } footer: {
                HStack {
                    Button(action: state.addFolders) {
                        Label(L10n.tr("Add Folders…"), systemImage: "plus")
                    }
                    Spacer()
                }
            }
            Section {
                ForEach(state.model.settings.excludedFolders, id: \.path) { folder in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                            .resizable()
                            .frame(
                                width: PerglassesTokens.settingsExcludedRowIconSize,
                                height: PerglassesTokens.settingsExcludedRowIconSize
                            )
                        Text(verbatim: tildePath(folder.path)).lineLimit(1).truncationMode(.middle).ltrPinned()
                        Spacer()
                        Button {
                            state.app.setExcluded(state.model.settings.excludedFolders.filter { $0 != folder })
                        } label: {
                            Image(systemName: "minus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L10n.tr("Search this folder again"))
                        .accessibilityLabel(L10n.fmt("Search %@ again", (folder.path as NSString).lastPathComponent))
                    }
                }
                if state.model.settings.excludedFolders.isEmpty {
                    Text(L10n.tr("No excluded folders. Code projects, app bundles, and caches are skipped automatically."))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L10n.tr("Excluded Folders"))
            } footer: {
                HStack {
                    Button {
                        state.app.pickFolders(
                            for: NSApp.keyWindow,
                            prompt: L10n.tr("Skip"),
                            message: L10n.tr("Choose folders for Perglasses to skip.")
                        ) { folders in
                            guard !folders.isEmpty else { return }
                            state.app.setExcluded(state.model.settings.excludedFolders
                                + folders.filter { !state.model.settings.excludedFolders.contains($0) })
                        }
                    } label: {
                        Label(L10n.tr("Exclude Folder…"), systemImage: "plus")
                    }
                    Spacer()
                }
            }
            Section {
                TypeExclusions(types: state.model.settings.excludedTypes) { state.app.setExcludedTypes($0) }
            } header: {
                Text(L10n.tr("Excluded File Types"))
            } footer: {
                Text(L10n.tr("Perglasses indexes pictures, PDFs, documents (txt, md, typ, rtf, docx, odt, html), audio, and video here; source code is indexed separately under Code Search. Hidden subfolders like ~/.ssh, keys, certificates, and password files are always skipped."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(L10n.tr("Indexing Schedule")) {
                SettingsToggleRow(
                    title: AppSettings.batteryTitle,
                    subtitle: AppSettings.batteryDetail,
                    isOn: Binding(get: { state.model.settings.indexOnBattery },
                                  set: { state.app.setIndexOnBattery($0) })
                )
                SettingsToggleRow(
                    title: L10n.tr("Index only at set hours"),
                    subtitle: L10n.tr("Files are read only between these times, and what changed meanwhile is picked up when they begin. Search works all day."),
                    isOn: Binding(get: { state.model.settings.indexHoursOn }, set: { on in
                        state.app.setIndexHours(on: on, hours: state.model.settings.indexHours)
                    })
                )
                if state.model.settings.indexHoursOn {
                    LabeledContent(L10n.tr("From")) {
                        HStack(spacing: PerglassesTokens.settingsHoursSpacing) {
                            DatePicker(L10n.tr("From"), selection: time(\.start), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            Text(L10n.tr("to"))
                            DatePicker(L10n.tr("To"), selection: time(\.end), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.model.status) { state.statusChanged() }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { removing != nil },
                                                               set: { if !$0 { removing = nil } })) {
            Button(L10n.tr("Remove"), role: .destructive) {
                guard let removing else { return }
                state.app.removeFolder(URL(fileURLWithPath: removing.path))
                Task { await state.refresh() }
            }
        } message: {
            Text(L10n.fmt("Its %@ files leave the index. Adding it back later indexes them again.", removing?.files.formatted() ?? ""))
        }
    }

    private var removalTitle: String {
        L10n.fmt("Stop searching “%@”?", removing.map { ($0.path as NSString).lastPathComponent } ?? "")
    }

    /// One end of the set hours, as a time of day for a date picker.
    private func time(_ end: KeyPath<IndexHours, Int>) -> Binding<Date> {
        Binding(get: {
            let minute = state.model.settings.indexHours[keyPath: end]
            return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let hours = state.model.settings.indexHours
            state.app.setIndexHours(on: true, hours: end == \IndexHours.start ? IndexHours(start: minute, end: hours.end)
                                                                              : IndexHours(start: hours.start, end: minute))
        })
    }
}

/// Extensions typed as "heic, txt": applied on Return or when the field loses focus.
private struct TypeExclusions: View {
    let types: [String]
    let apply: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(L10n.tr("Extensions")) {
            TextField(L10n.tr("Extensions"), text: $text, prompt: Text(verbatim: L10n.tr("e.g. heic, txt")))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .focused($focused)
                .onSubmit { apply(text) }
                .onChange(of: focused) { _, now in if !now { apply(text) } }
                .onAppear { text = types.joined(separator: ", ") }
                .onChange(of: types) { _, now in text = now.joined(separator: ", ") }
        }
    }
}

/// What the index is doing, with Pause/Resume.
private struct IndexProgress: View {
    let model: AppModel
    let togglePause: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsProgressSpacing) {
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsProgressTextSpacing) {
                Text(model.statusLine).font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                if let progress = model.progress {
                    ProgressView(value: progress).controlSize(.small)
                }
                Text(detail)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.hasFolders {
                Button(model.status.paused ? L10n.tr("Resume") : L10n.tr("Pause"), action: togglePause)
            }
        }
    }

    /// "357 of 365 files searchable · 8 waiting · 2 long files to finish"
    private var detail: String {
        let status = model.status
        var parts = [L10n.fmt("%@ of %@ files searchable", status.searchable.formatted(), status.files.formatted())]
        if status.pending > 0 { parts.append(L10n.fmt("%@ waiting", status.pending.formatted())) }
        if status.unfinished > 0 {
            parts.append(status.unfinished == 1
                         ? L10n.tr("1 long file to finish")
                         : L10n.fmt("%@ long files to finish", status.unfinished.formatted()))
        }
        if model.download.isActive { parts.append(L10n.fmt("model %@", model.download.progressText)) }
        return parts.joined(separator: " · ")
    }
}

private struct FolderStatusRow: View {
    let summary: Engine.RootSummary
    let remove: () -> Void
    @State private var showingReasons = false

    var body: some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: summary.missing ? "/Volumes" : summary.path))
                .resizable()
                .frame(width: PerglassesTokens.settingsRowIconSize, height: PerglassesTokens.settingsRowIconSize)
                .opacity(summary.missing ? PerglassesTokens.settingsMissingOpacity : 1)
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsRowTextSpacing) {
                HStack(spacing: PerglassesTokens.settingsRowTitleSpacing) {
                    Text((summary.path as NSString).lastPathComponent)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                    if summary.missing || summary.unreadable {
                        Text(summary.missing ? L10n.tr("Not connected") : L10n.tr("No access"))
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .padding(.horizontal, PerglassesTokens.settingsBadgeHorizontalPadding)
                            .padding(.vertical, PerglassesTokens.settingsBadgeVerticalPadding)
                            .background(Capsule().fill(Color.orange.opacity(PerglassesTokens.settingsBadgeOpacity)))
                    }
                    if summary.unreadable {
                        Button(L10n.tr("Allow in Settings…"), action: openFolderPrivacySettings)
                            .buttonStyle(.link)
                            .font(.system(size: PerglassesTokens.fontCaption))
                    }
                }
                Text(verbatim: tildePath(summary.path))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .ltrPinned()
                if !summary.kinds.isEmpty {
                    KindCounts(counts: summary.kinds).padding(.top, PerglassesTokens.settingsKindTopPadding)
                }
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            VStack(alignment: .trailing, spacing: PerglassesTokens.settingsRowTextSpacing) {
                Text(summary.missing || summary.unreadable ? L10n.tr("Kept for when it's back")
                     : L10n.fmt("%@ of %@ indexed", summary.indexed.formatted(), summary.files.formatted()))
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium).monospacedDigit())
                if !states.isEmpty {
                    if reasons.isEmpty {
                        Text(states).font(.system(size: PerglassesTokens.fontCaption)).foregroundStyle(.secondary)
                    } else {
                        Button { showingReasons.toggle() } label: {
                            HStack(spacing: PerglassesTokens.settingsReasonSpacing) {
                                Text(states)
                                Image(systemName: "info.circle")
                            }
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("Why some files aren't searchable"))
                        .popover(isPresented: $showingReasons, arrowEdge: .bottom) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: PerglassesTokens.settingsPopoverSpacing) {
                                    ForEach(reasons, id: \.self) { Text($0) }
                                }
                                .font(.system(size: PerglassesTokens.fontSubhead))
                                .padding(PerglassesTokens.codeListPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(width: PerglassesTokens.settingsPopoverWidth, height: PerglassesTokens.settingsPopoverHeight)
                        }
                    }
                }
            }
            Button(action: remove) {
                Image(systemName: "minus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.tr("Stop searching this folder"))
            .accessibilityLabel(L10n.fmt("Remove %@", (summary.path as NSString).lastPathComponent))
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    private var states: String {
        [summary.pending > 0 ? L10n.fmt("%@ waiting", summary.pending.formatted()) : nil,
         summary.unfinished > 0
            ? (summary.unfinished == 1
               ? L10n.tr("1 long file to finish")
               : L10n.fmt("%@ long files to finish", summary.unfinished.formatted())) : nil,
         summary.skipped > 0 ? L10n.fmt("%@ skipped", summary.skipped.formatted()) : nil,
         summary.failed > 0 ? L10n.fmt("%@ couldn't be read", summary.failed.formatted()) : nil,
         summary.leftOutCount > 0 ? L10n.fmt("%@ not read", summary.leftOutCount.formatted()) : nil].compactMap { $0 }
            .joined(separator: " · ")
    }

    /// One line per reason: what the crawl never queued from this folder, then what was skipped once read.
    private var reasons: [String] {
        let crawl: [String: String] = [
            "other type": L10n.tr("of types Perglasses doesn't read"),
            "app or bundle": L10n.tr("inside apps or bundles"),
            "Photos library": L10n.tr("in a Photos library (its photos aren't read yet)"),
            "link or special file": L10n.tr("links or special files"),
            "in the cloud, not downloaded": L10n.tr("only in the cloud, not downloaded"),
            "inside a code project": L10n.tr("inside code projects, where only screenshots count"),
            "dataset": L10n.tr("in folders that look like datasets"),
            "code or data file": L10n.tr("code or data files"),
            "excluded type": L10n.tr("of the file types you skip"),
        ]
        let leftOut = summary.leftOut.sorted { $0.value > $1.value }.map { reason, count in
            let countStr = LocaleFormatters.integer(count, locale: L10n.activeLocale)
            return reason.hasPrefix("folders ")
                ? L10n.fmt("%@ folders weren't opened (%@)", countStr, String(reason.dropFirst(8)))
                : "\(countStr) \(crawl[reason] ?? reason)"
        }
        let skipped = summary.skippedReasons.sorted { $0.value > $1.value }.map { reason, count in
            L10n.fmt("%@ skipped: %@", LocaleFormatters.integer(count, locale: L10n.activeLocale), reason)
        }
        return leftOut + skipped
    }
}

struct StorageSettings: View {
    let state: SettingsState

    var body: some View {
        Form {
            Section {
                LabeledContent("EmbeddingGemma 2") {
                    Text(verbatim: "Google · Apache 2.0 · 865 MB")
                        .ltrPinned()
                }
                LabeledContent(L10n.tr("Status")) {
                    HStack(spacing: PerglassesTokens.settingsStorageSpacing) {
                        if state.model.download.isActive {
                            if state.model.download.isIndeterminate || state.model.download.phase == .verifying {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                ProgressView(value: state.model.download.fraction)
                                    .controlSize(.small)
                                    .frame(width: PerglassesTokens.settingsDownloadBarWidth)
                            }
                            Text(state.model.download.progressText)
                                .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            SettingsStatusIndicator(
                                label: state.model.download.isReady ? L10n.tr("Downloaded") : state.model.download.progressText,
                                tint: state.model.download.isReady ? .green : .orange
                            )
                        }
                        switch state.model.download.phase {
                        case .needed, .failed:
                            Button(L10n.tr("Download Model")) { state.model.download.start() }
                                .controlSize(.small)
                            Button(L10n.tr("Use Files…")) { state.model.download.chooseFiles(for: NSApp.keyWindow) }
                                .controlSize(.small)
                        default:
                            EmptyView()
                        }
                    }
                }
                LabeledContent(L10n.tr("Location")) {
                    PathButton(url: state.model.settings.modelsDirectory)
                }
            } header: {
                Text(L10n.tr("On-Device Embedding Model"))
            } footer: {
                if !state.model.download.isReady {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L10n.tr("If your network blocks Hugging Face, download the two files on another network and click Use Files… to choose them. Perglasses checks them before it uses them."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L10n.tr("Copy Links")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ModelDownload.links, forType: .string)
                        }
                        .controlSize(.small)
                        .help(L10n.tr("Copies the addresses of the two files"))
                    }
                }
            }
            Section(L10n.tr("Search Index")) {
                LabeledContent(L10n.tr("Documents index")) {
                    Text(bytes(state.indexSize))
                        .font(.system(size: PerglassesTokens.fontBody).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if state.model.hasCode {
                    LabeledContent(L10n.tr("Code index")) {
                        Text(bytes(state.codeIndexSize))
                            .font(.system(size: PerglassesTokens.fontBody).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent(L10n.tr("Location")) {
                    PathButton(url: state.model.settings.indexDirectory)
                }
            }
            Section(L10n.tr("Privacy")) {
                Text(state.app.updates.enabled
                     ? L10n.tr("Perglasses reads the folders you choose and keeps what it learns in its index, on this Mac. It goes online to download its model and check for updates. Neither sends information about your files.")
                     : L10n.tr("Perglasses reads the folders you choose and keeps what it learns in its index, on this Mac. It goes online to download its model. The download sends no information about your files."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Text(L10n.fmt("Perglasses %@ · EmbeddingGemma 2 by Google (Apache 2.0), run by llama.cpp (MIT).", AppVersionInfo().shortVersion))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Code search: its folders and how far along their index is, the editor results open in, and turning it off.
struct CodeSettings: View {
    @Bindable var state: SettingsState
    @State private var turningOff = false
    @State private var removing: Engine.RootSummary?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsCodeSpacing) {
                    Text(L10n.tr("Search your code")).font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                    Text(L10n.tr("Find code by what it does, or by a name in it: type code: in the search panel, as in “code: retry with backoff”. Code has an index of its own, and it never shows up in other searches."))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state.model.hasCode {
                    HStack {
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsCodeStatusSpacing) {
                            Text(state.model.codeStatusLine).font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            if let indexing = state.model.status.code.indexing, indexing.total > 0 {
                                ProgressView(value: Double(indexing.done) / Double(indexing.total)).controlSize(.small)
                            }
                        }
                        Spacer()
                        Text(bytes(state.codeIndexSize))
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if state.codeSummaries.isEmpty {
                    Text(L10n.tr("No code folders yet. Add the folders that hold your projects."))
                        .foregroundStyle(.secondary)
                }
                ForEach(state.codeSummaries) { summary in
                    FolderStatusRow(summary: summary) { removing = summary }
                }
            } header: {
                Text(L10n.tr("Code Folders"))
            } footer: {
                HStack {
                    Button(action: state.addCodeFolders) {
                        Label(state.model.hasCode ? L10n.tr("Add Folders…") : L10n.tr("Choose Code Folders…"), systemImage: "plus")
                    }
                    Spacer()
                }
            }
            if state.model.hasCode {
                Section {
                    ForEach(state.model.settings.codeExcluded, id: \.path) { folder in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                                .resizable()
                                .frame(
                                    width: PerglassesTokens.settingsExcludedRowIconSize,
                                    height: PerglassesTokens.settingsExcludedRowIconSize
                                )
                            Text(verbatim: tildePath(folder.path)).lineLimit(1).truncationMode(.middle).ltrPinned()
                            Spacer()
                            Button {
                                state.app.applyCodeFolders(state.model.settings.codeRoots,
                                                           excluded: state.model.settings.codeExcluded.filter { $0 != folder })
                            } label: {
                                Image(systemName: "minus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(L10n.tr("Search this folder's code again"))
                            .accessibilityLabel(L10n.fmt("Search %@ code again", (folder.path as NSString).lastPathComponent))
                        }
                    }
                    if state.model.settings.codeExcluded.isEmpty {
                        Text(L10n.tr("No excluded folders. Git-ignored, vendored, and generated files are skipped automatically."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L10n.tr("Excluded Folders"))
                } footer: {
                    HStack {
                        Button {
                            state.app.pickFolders(
                                for: NSApp.keyWindow,
                                prompt: L10n.tr("Skip"),
                                message: L10n.tr("Choose code folders for Perglasses to skip.")
                            ) { folders in
                                guard !folders.isEmpty else { return }
                                let excluded = state.model.settings.codeExcluded
                                state.app.applyCodeFolders(state.model.settings.codeRoots,
                                                           excluded: excluded + folders.filter { !excluded.contains($0) })
                            }
                        } label: {
                            Label(L10n.tr("Exclude Folder…"), systemImage: "plus")
                        }
                        Spacer()
                    }
                }
            }
            Section {
                Picker(L10n.tr("Open code in"), selection: Binding(get: { CodeEditor.chosen(state.model.settings.codeEditor).id },
                                                          set: { state.app.setCodeEditor($0) })) {
                    ForEach(CodeEditor.installed) { editor in Text(editor.name).tag(editor.id) }
                    Text(CodeEditor.defaultApp.name).tag(CodeEditor.defaultApp.id)
                }
            } header: {
                Text(L10n.tr("Editor"))
            } footer: {
                Text(L10n.tr("A result opens there at the line that matched. Space shows the whole file in Quick Look."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
            Section {
                Text(L10n.tr("The code index keeps your code's text on this Mac, as the main index keeps your documents'. It skips what git ignores, vendored and generated code, data files, and anything that looks like a key or a password."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.model.hasCode {
                    HStack {
                        Spacer()
                        Button(L10n.tr("Turn Off Code Search…"), role: .destructive) { turningOff = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.model.status) { state.statusChanged() }
        .confirmationDialog(L10n.tr("Turn off code search?"), isPresented: $turningOff) {
            Button(L10n.tr("Turn Off"), role: .destructive) {
                state.app.applyCodeFolders([], excluded: [])
                Task { await state.refresh() }
            }
        } message: {
            Text(L10n.fmt("The code index (%@) is deleted. Turning it on again reads the code again.", bytes(state.codeIndexSize)))
        }
        .confirmationDialog(L10n.fmt("Stop searching the code in “%@”?", removing.map { ($0.path as NSString).lastPathComponent } ?? ""),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L10n.tr("Remove"), role: .destructive) {
                guard let removing else { return }
                state.app.removeCodeFolder(URL(fileURLWithPath: removing.path))
                Task { await state.refresh() }
            }
        } message: {
            Text(L10n.fmt("Its %@ code files leave the code index.", removing?.files.formatted() ?? ""))
        }
    }
}

private struct AboutSettings: View {
    private let versionInfo = AppVersionInfo()

    var body: some View {
        Form {
            Section {
                VStack(spacing: PerglassesTokens.aboutHeaderSpacing) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: PerglassesTokens.aboutIconSize, height: PerglassesTokens.aboutIconSize)
                        .accessibilityHidden(true)
                    Text(versionInfo.name)
                        .font(.title2.weight(.bold))
                    Text(verbatim: versionInfo.displayVersion)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .ltrPinned()
                    Text(L10n.tr("On-device semantic search, launcher, and workflows for Apple Silicon Macs."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, PerglassesTokens.aboutHeaderVerticalPadding)
            }
            Section(L10n.tr("Credits")) {
                LabeledContent(L10n.tr("Website")) {
                    if let url = URL(string: "https://perglasses.com") {
                        Link("perglasses.com", destination: url)
                            .ltrPinned()
                    }
                }
                LabeledContent(L10n.tr("License"), value: "MIT License (© 2026)")
                LabeledContent(L10n.tr("Embedding Model"), value: "EmbeddingGemma 2 (Apache 2.0)")
                LabeledContent(L10n.tr("Inference Engine"), value: "llama.cpp & ggml (MIT)")
                LabeledContent(L10n.tr("Updates"), value: "Sparkle (MIT)")
            }
            if acknowledgementsURL != nil || licenseURL != nil {
                Section {
                    HStack(spacing: PerglassesTokens.aboutCreditSpacing) {
                        if let acknowledgementsURL {
                            Button(L10n.tr("Acknowledgements…")) {
                                NSWorkspace.shared.open(acknowledgementsURL)
                            }
                        }
                        if let licenseURL {
                            Button(L10n.tr("License…")) {
                                NSWorkspace.shared.open(licenseURL)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var acknowledgementsURL: URL? {
        Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt")
    }

    private var licenseURL: URL? {
        Bundle.main.url(forResource: "LICENSE", withExtension: nil)
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    var subtitleIsError = false
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text(title)
                Text(subtitle)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(subtitleIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// "~/Library/…/Models" that shows the folder in Finder.
private struct PathButton: View {
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            HStack(spacing: PerglassesTokens.settingsPopoverSpacing) {
                Text(verbatim: tildePath(url.path)).lineLimit(1).truncationMode(.middle).ltrPinned()
                Image(systemName: "arrow.forward.circle.fill").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(L10n.tr("Show in Finder"))
    }
}
