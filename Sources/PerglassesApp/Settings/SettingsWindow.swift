import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import Observation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, launcher, clipboard, windows, synthesis, folders, code, control, storage, about

    var title: String {
        switch self {
        case .general: "General"
        case .launcher: "Launcher & Actions"
        case .clipboard: "Clipboard & Snippets"
        case .windows: "Window Management"
        case .synthesis: "AI & Recipes"
        case .folders: "Folders"
        case .code: "Code"
        case .control: "OS Control"
        case .storage: "Storage"
        case .about: "About"
        }
    }

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .launcher: "command"
        case .clipboard: "doc.on.clipboard"
        case .windows: "macwindow.on.rectangle"
        case .synthesis: "sparkles"
        case .folders: "folder"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .control: "hand.raised.circle"
        case .storage: "internaldrive"
        case .about: "info.circle"
        }
    }
}

/// Native macOS 27 Sidebar Settings (`NavigationSplitView`) with 10 focused panes.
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

    var isVisible: Bool { window?.isVisible == true }
    var liveWindow: NSWindow? { window }

    func show(_ tab: SettingsTab = .general) {
        let window = self.window ?? makeWindow()
        state.tab = tab
        Task { await state.refresh() }
        app.present(window)
    }

    var selectedTab: SettingsTab { state.tab }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsRootView(state: state))
        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: PerglassesTokens.settingsWindowDefaultWidth,
                height: PerglassesTokens.settingsWindowDefaultHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.title = "Settings"
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(
            width: PerglassesTokens.settingsWindowMinWidth,
            height: PerglassesTokens.settingsWindowMinHeight
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        state.selectTab = { [weak self] tab in
            self?.state.tab = tab
        }
        return window
    }

    func windowWillClose(_ notification: Notification) {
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
    private(set) var clipboardCount = 0
    private(set) var clipboardBlobBytes: Int64 = 0
    private(set) var handoffStatus: SpotlightHandoff.Status = .available
    var handoffMessage: String?
    var importSummary: String?
    var snippets: [SnippetItem] = []
    var actions: [LauncherAction] = []
    var webSearches: [WebSearchTemplate] = []
    var recipes: [RecipeIR] = []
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
        let clipStats = app.launcher.clipboard?.stats() ?? (count: 0, blobBytes: 0)
        clipboardCount = clipStats.count
        clipboardBlobBytes = clipStats.blobBytes
        handoffStatus = SpotlightHandoff.status(currentHotkey: app.model.hotkey)
        snippets = app.launcher.dataStore.snippets
        actions = app.launcher.dataStore.actions
        webSearches = app.launcher.dataStore.webSearches
        recipes = app.launcher.recipeStore.recipes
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

                Section("Launcher & Workflows") {
                    sidebarRow(.launcher)
                    sidebarRow(.clipboard)
                    sidebarRow(.windows)
                    sidebarRow(.synthesis)
                }

                Section("Search & Index") {
                    sidebarRow(.folders)
                    sidebarRow(.code)
                }

                Section("System") {
                    sidebarRow(.control)
                    sidebarRow(.storage)
                    sidebarRow(.about)
                }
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
                case .launcher: LauncherSettings(state: state)
                case .clipboard: ClipboardSnippetsSettings(state: state)
                case .windows: WindowManagementSettings(state: state)
                case .synthesis: SynthesisRecipesSettings(state: state)
                case .folders: FolderSettings(state: state)
                case .code: CodeSettings(state: state)
                case .control: ControlSettings(state: state)
                case .storage: StorageSettings(state: state)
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
        Label(tab.title, systemImage: tab.symbol)
            .tag(tab)
    }
}

private struct ControlSettings: View {
    @Bindable var state: SettingsState
    @State private var selectedBundleID = "com.apple.finder"
    @State private var selectedMode: ControlGrantMode = .safe

    private var control: ControlClient { state.app.control }

    var body: some View {
        Form {
            Section("Human-Minted OS-Control Session") {
                if let grant = control.activeGrant {
                    let isPaused = grant.pausedReason != nil
                    let modeTitle = grant.mode == .interactive ? "Interactive Control" : "Safe Control"
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsRowSpacing) {
                        HStack(alignment: .top, spacing: PerglassesTokens.settingsRowSpacing) {
                            Image(systemName: isPaused ? "pause.circle.fill" : "hand.raised.circle.fill")
                                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                Text(isPaused
                                     ? "\(modeTitle) Paused: \(grant.appName)"
                                     : "\(modeTitle) Active: \(grant.appName)")
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                                Text(isPaused
                                     ? "Paused (\(grant.pausedReason ?? "paused")) · Bound to \(grant.bundleID) · Human resume required."
                                     : "Bound to \(grant.bundleID) · \(Int(grant.expiresInSeconds() / PerglassesTokens.secondsPerMinute))m remaining · Press ⌃⌥⌘. anytime to revoke.")
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            if isPaused {
                                Button("Resume Grant") {
                                    control.resumeActiveGrant()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            Button("Revoke All Grants (⌃⌥⌘.)", role: .destructive) {
                                control.revokeAll(reason: "settings_revoke")
                            }
                        }
                    }
                    .padding(PerglassesTokens.launcherHandoffBannerPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherHandoffBannerCornerRadius, style: .continuous)
                            .fill(Color.orange.opacity(PerglassesTokens.launcherHandoffBannerOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsRowSpacing) {
                        Text("No active OS-Control grant. MCP clients cannot inspect or control any app until you mint a 15-minute Safe or opt-in Interactive Control grant.")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        Picker("Grant Mode", selection: $selectedMode) {
                            Text("Safe Control").tag(ControlGrantMode.safe)
                            Text("Interactive Control (Opt-In)").tag(ControlGrantMode.interactive)
                        }
                        .pickerStyle(.segmented)
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            Picker("Target App", selection: $selectedBundleID) {
                                ForEach(control.eligibleApps, id: \.bundleID) { item in
                                    Text(item.name).tag(item.bundleID)
                                }
                            }
                            .labelsHidden()
                            Button(selectedMode == .interactive ? "Mint 15m Interactive Grant" : "Mint 15m Safe Grant") {
                                let name = control.eligibleApps.first { $0.bundleID == selectedBundleID }?.name ?? selectedBundleID
                                _ = control.mintGrant(bundleID: selectedBundleID, appName: name, mode: selectedMode)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            Section("Broker & Security Invariants") {
                LabeledContent("Accessibility TCC") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(control.tccTrusted ? "Granted" : "Not Granted")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(control.tccTrusted ? Color.green : Color.orange)
                        if !control.tccTrusted {
                            Button("Open Accessibility Settings…") {
                                control.openAccessibilitySettings()
                            }
                        }
                    }
                }
                LabeledContent("XPC Code-Signing Pin") {
                    Text("Team \(ControlXPCConstants.teamID) (bidirectional)")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Kill-Switch & Takeover") {
                    Text("⌃⌥⌘. Carbon hotkey + listen-only mouse/key pause")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Irreversible Confirm") {
                    Text("Anti-spoof native sheet (global broker lockout)")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Hard Denylist") {
                    Text("Claviger, Keychain, Passwords, SecurityAgent, Shells, Perglasses PID")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            }

            Section("Recent Control Audit (~/.perglasses/control-audit.jsonl · 0600)") {
                if control.auditEntries.isEmpty {
                    Text("No control events recorded yet.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(control.auditEntries.prefix(6)) { entry in
                        HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                            Text(entry.operation)
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .fontWeight(.semibold)
                            if let bid = entry.bundleID {
                                Text(bid)
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Text(entry.errorCode ?? entry.outcome)
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                                .foregroundStyle(entry.outcome == "ok" ? Color.green : Color.orange)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct LauncherSettings: View {
    @Bindable var state: SettingsState
    @State private var showingNewAction = false
    @State private var editingAction: LauncherAction?
    @State private var showingNewWebSearch = false
    @State private var editingWebSearch: WebSearchTemplate?

    private var handoffTitle: String {
        switch state.handoffStatus {
        case .claimedByPerglasses: "Perglasses owns ⌘Space"
        case .available: "⌘Space is free to claim"
        case .takenBySpotlight: "macOS Spotlight currently uses ⌘Space"
        case let .takenByOther(msg): msg
        }
    }

    private var handoffSubtitle: String {
        switch state.handoffStatus {
        case .claimedByPerglasses:
            return "Pressing ⌘Space opens Perglasses in under 15 ms with zero background worker spawn."
        case .available:
            return "Spotlight's ⌘Space shortcut is disabled. Click Claim ⌘Space to bind Perglasses as your primary launcher."
        case .takenBySpotlight:
            return "Disable “Show Spotlight search” in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, then click Claim ⌘Space."
        case .takenByOther:
            return "Disable the conflicting shortcut in System Settings → Keyboard, then refresh."
        }
    }

    private var handoffTint: Color {
        switch state.handoffStatus {
        case .claimedByPerglasses, .available: return .green
        case .takenBySpotlight, .takenByOther: return .orange
        }
    }

    var body: some View {
        Form {
            Section("⌘Space Spotlight Handoff") {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsRowSpacing) {
                    HStack(alignment: .top, spacing: PerglassesTokens.settingsRowSpacing) {
                        Image(systemName: state.handoffStatus == .claimedByPerglasses ? "checkmark.circle.fill" : "command.circle.fill")
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .foregroundStyle(handoffTint)
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            Text(handoffTitle)
                                .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                            Text(handoffSubtitle)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        if state.handoffStatus == .available {
                            Button("Claim ⌘Space") {
                                if let cmdSpace = KeyCombo("cmd+space") {
                                    state.handoffMessage = state.app.setHotkey(cmdSpace) ?? "Perglasses now uses ⌘Space."
                                    Task { await state.refresh() }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        } else if state.handoffStatus != .claimedByPerglasses {
                            Button("Open Keyboard Shortcuts…") {
                                SpotlightHandoff.openKeyboardShortcutsSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Re-check") {
                                Task { await state.refresh() }
                            }
                        }
                    }
                    if let msg = state.handoffMessage {
                        Text(msg)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(PerglassesTokens.launcherHandoffBannerPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherHandoffBannerCornerRadius, style: .continuous)
                        .fill(handoffTint.opacity(PerglassesTokens.launcherHandoffBannerOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Launcher Sync Folder") {
                LabeledContent("Sync folder") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(tildePath(state.model.settings.launcherSyncDirectory.path))
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                if let err = state.app.setLauncherSyncDirectory(url) {
                                    state.importSummary = err
                                } else {
                                    Task { await state.refresh() }
                                }
                            }
                        }
                    }
                }
            }

            Section {
                if state.actions.isEmpty {
                    Text("No hotkey actions yet. Create declarative actions or import safe Alfred workflows.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.actions) { action in
                        HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                            Toggle("", isOn: Binding(
                                get: { action.enabled },
                                set: { enabled in toggleAction(action, enabled: enabled) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            Image(systemName: action.action.symbol)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                Text(action.title)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                Text(actionSubtitle(action))
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            if let hk = action.hotkey, let combo = KeyCombo(hk) {
                                Text(combo.display)
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                                    .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                                    )
                            }
                            Button("Edit") { editingAction = action }
                                .controlSize(.small)
                            Button {
                                deleteAction(action)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Delete action")
                            .accessibilityLabel("Delete \(action.title)")
                        }
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        showingNewAction = true
                    } label: {
                        Label("Add Action…", systemImage: "plus")
                    }
                    Spacer()
                    Button("Import Alfred Workflows…") {
                        importAlfredWorkflows()
                    }
                }
                if let summary = state.importSummary {
                    Text(summary)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Hotkey Actions (actions.json)")
            }

            Section {
                Text("Quick Search shortcuts: ⌃↩ Search Google · ⌥↩ Ask Google AI Mode · ⌘↩ AI Reflex Synthesis.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)

                ForEach(state.webSearches) { template in
                    HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                        Toggle("", isOn: Binding(
                            get: { template.isFallback },
                            set: { enabled in toggleWebSearchFallback(template, isFallback: enabled) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .help("Show as fallback row in Quick Search")
                        Image(systemName: template.isGoogleAIMode ? "sparkles" : "globe")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                                Text(template.name)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                if template.isFallback {
                                    Text("Fallback")
                                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(template.urlTemplate)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        Text(template.keyword)
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                            .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                                    .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                            )
                        Button("Edit") { editingWebSearch = template }
                            .controlSize(.small)
                        Button {
                            deleteWebSearch(template)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Delete web search")
                        .accessibilityLabel("Delete \(template.name)")
                    }
                }

                Button {
                    showingNewWebSearch = true
                } label: {
                    Label("Add Web Search…", systemImage: "plus")
                }
            } header: {
                Text("Web & Fallback Searches (websearches.json)")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingNewAction) {
            ActionEditorSheet(
                existing: nil,
                onValidateHotkey: { state.app.hotkeyConflictMessage(for: $0) },
                onListening: { state.app.hotkeyRecording($0) },
                onSave: { saveAction($0) }
            )
        }
        .sheet(item: $editingAction) { item in
            ActionEditorSheet(
                existing: item,
                onValidateHotkey: { state.app.hotkeyConflictMessage(for: $0) },
                onListening: { state.app.hotkeyRecording($0) },
                onSave: { saveAction($0) }
            )
        }
        .sheet(isPresented: $showingNewWebSearch) {
            WebSearchEditorSheet(existing: nil) { saveWebSearch($0) }
        }
        .sheet(item: $editingWebSearch) { item in
            WebSearchEditorSheet(existing: item) { saveWebSearch($0) }
        }
    }

    @discardableResult
    private func saveWebSearch(_ item: WebSearchTemplate) -> String? {
        var list = state.app.launcher.dataStore.webSearches
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
        } else {
            list.append(item)
        }
        do {
            try state.app.launcher.dataStore.saveWebSearches(list)
            state.webSearches = state.app.launcher.dataStore.webSearches
            return nil
        } catch {
            return "Could not save web searches: \(error.localizedDescription)"
        }
    }

    private func toggleWebSearchFallback(_ item: WebSearchTemplate, isFallback: Bool) {
        guard let updated = WebSearchTemplate(
            id: item.id,
            name: item.name,
            keyword: item.keyword,
            aliases: item.aliases,
            urlTemplate: item.urlTemplate,
            isFallback: isFallback
        ) else { return }
        _ = saveWebSearch(updated)
    }

    private func deleteWebSearch(_ item: WebSearchTemplate) {
        let list = state.app.launcher.dataStore.webSearches.filter { $0.id != item.id }
        try? state.app.launcher.dataStore.saveWebSearches(list)
        state.webSearches = state.app.launcher.dataStore.webSearches
    }

    private func actionSubtitle(_ action: LauncherAction) -> String {
        var parts = [action.action.title]
        if let kw = action.keyword, !kw.isEmpty { parts.append(kw) }
        if !action.target.isEmpty { parts.append(action.target) }
        return parts.joined(separator: " · ")
    }

    @discardableResult
    private func saveAction(_ item: LauncherAction) -> String? {
        var list = state.app.launcher.dataStore.actions
        if let idx = list.firstIndex(where: { $0.id == item.id }) {
            list[idx] = item
        } else {
            list.append(item)
        }
        do {
            try state.app.launcher.dataStore.saveActions(list)
            state.actions = state.app.launcher.dataStore.actions
            state.app.reloadDynamicHotkeys()
            return nil
        } catch {
            let msg = "Could not save actions: \(error.localizedDescription)"
            state.importSummary = msg
            return msg
        }
    }

    private func toggleAction(_ item: LauncherAction, enabled: Bool) {
        let updated = LauncherAction(
            id: item.id,
            title: item.title,
            enabled: enabled,
            hotkey: item.hotkey,
            keyword: item.keyword,
            input: item.input,
            action: item.action,
            target: item.target,
            autoPaste: item.autoPaste
        )
        _ = saveAction(updated)
    }

    private func deleteAction(_ item: LauncherAction) {
        let list = state.app.launcher.dataStore.actions.filter { $0.id != item.id }
        do {
            try state.app.launcher.dataStore.saveActions(list)
            state.actions = state.app.launcher.dataStore.actions
            state.app.reloadDynamicHotkeys()
        } catch {
            state.importSummary = "Could not delete action: \(error.localizedDescription)"
        }
    }

    private func importAlfredWorkflows() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Select Alfred.alfredpreferences to import safe hotkey/keyword workflows."
        if panel.runModal() == .OK, let url = panel.url {
            let res = AlfredImporter.importWorkflows(from: url)
            let existing = state.app.launcher.dataStore.actions
            let merged = existing + res.actions.filter { imp in !existing.contains(where: { $0.id == imp.id }) }
            do {
                try state.app.launcher.dataStore.saveActions(merged)
                state.actions = state.app.launcher.dataStore.actions
                state.app.reloadDynamicHotkeys()
                state.importSummary = "Imported \(res.actions.count) workflow action(s); skipped \(res.skippedSecrets) secret-like and \(res.skippedUnsupported) unsupported."
            } catch {
                state.importSummary = "Could not save imported workflows: \(error.localizedDescription)"
            }
        }
    }
}

private struct ClipboardSnippetsSettings: View {
    @Bindable var state: SettingsState
    @AppStorage(AutoPasteService.restoreClipboardDefaultsKey, store: AppSettings.defaults)
    private var restoreClipboardAfterPaste = false
    @State private var showingNewSnippet = false
    @State private var editingSnippet: SnippetItem?

    var body: some View {
        Form {
            Section("Unified Clipboard & Snippets Viewer") {
                HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                        Text("Clipboard & Snippets shortcut")
                        Text("Opens unified clipboard history and snippets (supports ⌘\\ or any custom shortcut).")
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
                    title: "Restore clipboard after auto-paste",
                    subtitle: "When pasting a snippet or history item with Accessibility enabled, restores your previous clipboard text afterward.",
                    isOn: $restoreClipboardAfterPaste
                )
                LabeledContent("Auto-Paste Accessibility") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(state.app.launcher.autoPaste.isAccessibilityTrusted ? "Granted" : "Not Granted (copy-only)")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(state.app.launcher.autoPaste.isAccessibilityTrusted ? Color.green : Color.orange)
                        if !state.app.launcher.autoPaste.isAccessibilityTrusted {
                            Button("Open Accessibility Settings…") {
                                state.app.control.openAccessibilitySettings()
                            }
                        }
                    }
                }
                SettingsToggleRow(
                    title: "Pause clipboard capture",
                    subtitle: "Local human-only history (30-day TTL, 1,000 items, 150 MB image LRU). Never exposed to MCP.",
                    isOn: Binding(get: { state.clipboardPaused }, set: { paused in
                        state.clipboardPaused = paused
                        state.app.setClipboardPaused(paused)
                    })
                )
                LabeledContent("Privacy filter") {
                    Text("Claviger, Keychain, Passwords, ConcealedType excluded")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Stored items") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text("\(state.clipboardCount) items · \(ClipboardItem.formatBytes(state.clipboardBlobBytes)) blobs")
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("Clear History", role: .destructive) {
                            try? state.app.launcher.clipboard?.clearAll()
                            Task { await state.refresh() }
                        }
                    }
                }
            }

            Section {
                if state.snippets.isEmpty {
                    Text("No snippets yet. Add one or import from Alfred.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.snippets) { snippet in
                        HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                Text(snippet.name)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                Text(snippet.keyword.isEmpty ? snippet.category : "\(snippet.keyword) · \(snippet.category)")
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            if let hk = snippet.hotkey, let combo = KeyCombo(hk) {
                                Text(combo.display)
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                                    .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                                    )
                            }
                            Button("Edit") { editingSnippet = snippet }
                                .controlSize(.small)
                            Button {
                                deleteSnippet(snippet)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Delete snippet")
                            .accessibilityLabel("Delete \(snippet.name)")
                        }
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        showingNewSnippet = true
                    } label: {
                        Label("Add Snippet…", systemImage: "plus")
                    }
                    Spacer()
                    Button("Import Alfred Snippets…") {
                        importAlfredSnippets()
                    }
                }
                if let summary = state.importSummary {
                    Text(summary)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Snippets (snippets.json)")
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
            let msg = "Could not save snippet: \(error.localizedDescription)"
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
            state.importSummary = "Could not delete snippet: \(error.localizedDescription)"
        }
    }

    private func importAlfredSnippets() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Select Alfred.alfredpreferences (passwords & clipboard DB are never imported)."
        if panel.runModal() == .OK, let url = panel.url {
            let res = AlfredImporter.importSnippets(from: url)
            let existing = state.app.launcher.dataStore.snippets
            let merged = existing + res.imported.filter { imp in !existing.contains(where: { $0.id == imp.id }) }
            do {
                try state.app.launcher.dataStore.saveSnippets(merged)
                state.snippets = state.app.launcher.dataStore.snippets
                state.app.reloadDynamicHotkeys()
                state.importSummary = "Imported \(res.imported.count) snippet(s); skipped \(res.skippedSecrets) secret-like item(s)."
            } catch {
                state.importSummary = "Could not save imported snippets: \(error.localizedDescription)"
            }
        }
    }
}

private struct WindowManagementSettings: View {
    @Bindable var state: SettingsState
    @AppStorage(WindowManager.dragSnapDefaultsKey, store: AppSettings.defaults)
    private var dragSnapEnabled = false
    @State private var newIgnoredBundleID = ""

    var body: some View {
        Form {
            Section("Rectangle Migration & Behavior") {
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button("Import Rectangle Shortcuts") {
                        state.rectangleImportSummary = state.app.launcher.windowManager.importRectangleShortcuts()
                        state.app.reloadDynamicHotkeys()
                        state.windowConfig = state.app.launcher.windowManager.config
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Reset Defaults") {
                        state.app.launcher.windowManager.resetToDefaults()
                        state.app.reloadDynamicHotkeys()
                        state.windowConfig = state.app.launcher.windowManager.config
                        state.rectangleImportSummary = "Restored default window shortcuts."
                    }
                }
                if let msg = state.rectangleImportSummary {
                    Text(msg)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Window gap") {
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
                        Text("\(Int(state.windowConfig.windowGap)) pt")
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                    }
                }

                SettingsToggleRow(
                    title: "Cycle halves and thirds on repeated press",
                    subtitle: "Pressing Left Half or Right Half again cycles between 1/2, 2/3, and 1/3 width.",
                    isOn: Binding(
                        get: { state.windowConfig.cycleOnRepeat },
                        set: { on in
                            state.app.launcher.windowManager.setCycleOnRepeat(on)
                            state.windowConfig = state.app.launcher.windowManager.config
                        }
                    )
                )

                SettingsToggleRow(
                    title: "Drag windows to screen edges to snap",
                    subtitle: "Opt-in translucent preview overlay when dragging a window to the left, right, top, or corner edges.",
                    isOn: Binding(
                        get: { dragSnapEnabled },
                        set: { on in
                            dragSnapEnabled = on
                            state.app.launcher.windowManager.dragSnapEnabled = on
                        }
                    )
                )
            }

            Section("Window Shortcuts (window_shortcuts.json)") {
                ForEach(WindowAction.allCases) { action in
                    HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                        Image(systemName: action.symbol)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                        Text(action.title)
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

            Section("Ignored Apps (Bundle IDs)") {
                HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                    TextField("Bundle ID", text: $newIgnoredBundleID, prompt: Text("e.g. com.apple.Terminal"))
                        .labelsHidden()
                    Button("Ignore") {
                        state.app.launcher.windowManager.addIgnoredBundleID(newIgnoredBundleID)
                        state.windowConfig = state.app.launcher.windowManager.config
                        newIgnoredBundleID = ""
                    }
                    .disabled(newIgnoredBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(state.windowConfig.ignoredBundleIDs, id: \.self) { bid in
                    HStack {
                        Text(bid)
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            state.app.launcher.windowManager.removeIgnoredBundleID(bid)
                            state.windowConfig = state.app.launcher.windowManager.config
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(bid) from ignore list")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SynthesisRecipesSettings: View {
    @Bindable var state: SettingsState
    @State private var showingImportRecipe = false
    @State private var apiKeyInput = ""
    @State private var apiKeyStatus: String?

    var body: some View {
        Form {
            Section("AI Synthesis Backend (⌘↵ / ? )") {
                Picker("Synthesis Backend", selection: Binding(
                    get: { state.synthesisConfig.provider },
                    set: { provider in
                        let next = SynthesisConfig(provider: provider)
                        state.synthesisConfig = next
                        state.app.launcher.updateSynthesisConfig(next)
                        apiKeyStatus = SynthesisKeychain.loadAPIKey(for: provider) != nil
                            ? "API key stored in macOS Keychain" : nil
                    }
                )) {
                    ForEach(SynthesisProvider.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }

                if state.synthesisConfig.provider != .offline {
                    TextField("Base URL", text: Binding(
                        get: { state.synthesisConfig.baseURL },
                        set: { val in
                            var next = state.synthesisConfig
                            next.baseURL = val
                            state.synthesisConfig = next
                            state.app.launcher.updateSynthesisConfig(next)
                        }
                    ))
                    TextField("Model ID", text: Binding(
                        get: { state.synthesisConfig.model },
                        set: { val in
                            var next = state.synthesisConfig
                            next.model = val
                            state.synthesisConfig = next
                            state.app.launcher.updateSynthesisConfig(next)
                        }
                    ))
                }

                if state.synthesisConfig.provider.requiresAPIKey {
                    HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                        SecureField("API Key (stored in macOS Keychain)", text: $apiKeyInput)
                        Button("Save Key") {
                            let ok = SynthesisKeychain.saveAPIKey(apiKeyInput, for: state.synthesisConfig.provider)
                            apiKeyInput = ""
                            apiKeyStatus = ok ? "Saved in macOS Keychain" : "Could not save key to Keychain"
                        }
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Clear") {
                            SynthesisKeychain.deleteAPIKey(for: state.synthesisConfig.provider)
                            apiKeyInput = ""
                            apiKeyStatus = "Cleared Keychain entry"
                        }
                    }
                    if let apiKeyStatus {
                        Text(apiKeyStatus)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Promoted Reflex Recipes (recipes/*.json)") {
                if state.recipes.isEmpty {
                    Text("No promoted Reflex Recipes yet. Press ⌘↵ or type “? ” in Search, then press ⌘P to promote.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.recipes) { recipe in
                        HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                            Image(systemName: recipe.usesAI ? "sparkles" : "bolt.fill")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(recipe.usesAI ? Color.purple : Color.accentColor)
                                .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                                    Text(recipe.name)
                                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                    if recipe.usesAI {
                                        Text("AI")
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
                                Text("\(recipe.computedTier().badgeTitle) · \(recipe.isApproved ? "SHA-256 Pinned" : "Unapproved")")
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            if let hk = recipe.hotkey, let combo = KeyCombo(hk) {
                                Text(combo.display)
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                                    .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                                    )
                            }
                            Button("Copy .md") {
                                let md = RecipePortability.exportMarkdown(recipe)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(md, forType: .string)
                                state.app.launcher.clipboardMonitor?.ignoreCurrentChange()
                                state.importSummary = "Copied “\(recipe.name)” as .perglasses.md"
                            }
                            .controlSize(.small)
                            Button {
                                try? state.app.launcher.recipeStore.delete(id: recipe.id)
                                state.recipes = state.app.launcher.recipeStore.recipes
                                state.app.reloadDynamicHotkeys()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Delete recipe \(recipe.name)")
                        }
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        showingImportRecipe = true
                    } label: {
                        Label("Import Recipe (.perglasses.md / .json)…", systemImage: "square.and.arrow.down")
                    }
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
                    ? "API key stored in macOS Keychain" : nil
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
                        state.importSummary = "Imported & pinned “\(pinned.name)” (SHA-256 verified)."
                        return nil
                    } catch {
                        return "Could not save recipe: \(error.localizedDescription)"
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
            Section {
                HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                        Text("Search shortcut")
                        Text("Opens the search panel from any app.")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                    ShortcutRecorder(combo: state.model.hotkey, apply: { state.app.setHotkey($0) },
                                     listening: { state.app.hotkeyRecording($0) },
                                     alignment: .trailing)
                }
            }
            Section {
                SettingsToggleRow(
                    title: "Open Perglasses when you log in",
                    subtitle: state.loginProblem ?? "So the shortcut always works.",
                    subtitleIsError: state.loginProblem != nil,
                    isOn: Binding(get: { state.launchAtLogin }, set: { on in
                        state.loginProblem = state.app.setLaunchAtLogin(on)
                        state.launchAtLogin = state.app.launchesAtLogin
                    })
                )
            }
            if state.app.updates.enabled {
                Section {
                    SettingsToggleRow(
                        title: "Check for updates automatically",
                        subtitle: "Perglasses checks for a new version once a day. It sends no information about your files. "
                            + "Updates install with one click.",
                        isOn: Binding(get: { state.checksForUpdates }, set: { on in
                            state.app.updates.automaticallyChecks = on
                            state.checksForUpdates = on
                        })
                    )
                    LabeledContent {
                        Button("Check Now") { state.app.updates.checkNow() }
                    } label: {
                        Text(state.model.updateAvailable.map { "Perglasses \($0) is available" }
                             ?? "Perglasses \(AppVersionInfo().shortVersion)")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct FolderSettings: View {
    @Bindable var state: SettingsState
    @State private var removing: Engine.RootSummary?

    var body: some View {
        Form {
            Section {
                IndexProgress(model: state.model) { state.app.engine.setPaused(!state.model.status.paused) }
            }
            Section {
                if let summaries = state.summaries {
                    if summaries.isEmpty {
                        Text("No folders yet. Add the ones Perglasses should search.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(summaries) { summary in
                        FolderStatusRow(summary: summary) { removing = summary }
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            } header: {
                Text("Folders to search")
            } footer: {
                HStack {
                    Button(action: state.addFolders) {
                        Label("Add Folders…", systemImage: "plus")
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
                        Text(tildePath(folder.path)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            state.app.setExcluded(state.model.settings.excludedFolders.filter { $0 != folder })
                        } label: {
                            Image(systemName: "minus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Search this folder again")
                        .accessibilityLabel("Search \((folder.path as NSString).lastPathComponent) again")
                    }
                }
                if state.model.settings.excludedFolders.isEmpty {
                    Text("None. Code projects, app bundles and caches are skipped anyway (code has its own tab).")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Skip these folders")
            } footer: {
                HStack {
                    Button {
                        state.app.pickFolders(
                            for: NSApp.keyWindow,
                            prompt: "Skip",
                            message: "Choose folders for Perglasses to skip."
                        ) { folders in
                            guard !folders.isEmpty else { return }
                            state.app.setExcluded(state.model.settings.excludedFolders
                                + folders.filter { !state.model.settings.excludedFolders.contains($0) })
                        }
                    } label: {
                        Label("Skip a Folder…", systemImage: "plus")
                    }
                    Spacer()
                }
            }
            Section {
                TypeExclusions(types: state.model.settings.excludedTypes) { state.app.setExcludedTypes($0) }
            } header: {
                Text("Skip these file types")
            } footer: {
                Text("Perglasses only reads pictures, PDFs, documents (txt, md, typ, rtf, docx, odt, html), audio and video here; "
                     + "code is read only in the code folders (the Code tab). Perglasses skips hidden subfolders like ~/.ssh "
                     + "and uses filenames and extensions to skip recognized keys, certificates, and password files.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                SettingsToggleRow(
                    title: AppSettings.batteryTitle,
                    subtitle: AppSettings.batteryDetail,
                    isOn: Binding(get: { state.model.settings.indexOnBattery },
                                  set: { state.app.setIndexOnBattery($0) })
                )
                SettingsToggleRow(
                    title: "Index only at set hours",
                    subtitle: "Files are read only between these times, and what changed meanwhile is picked up when "
                        + "they begin. Search works all day.",
                    isOn: Binding(get: { state.model.settings.indexHoursOn }, set: { on in
                        state.app.setIndexHours(on: on, hours: state.model.settings.indexHours)
                    })
                )
                if state.model.settings.indexHoursOn {
                    LabeledContent("From") {
                        HStack(spacing: PerglassesTokens.settingsHoursSpacing) {
                            DatePicker("From", selection: time(\.start), displayedComponents: .hourAndMinute)
                                .labelsHidden()
                            Text("to")
                            DatePicker("To", selection: time(\.end), displayedComponents: .hourAndMinute)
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
            Button("Remove", role: .destructive) {
                guard let removing else { return }
                state.app.removeFolder(URL(fileURLWithPath: removing.path))
                Task { await state.refresh() }
            }
        } message: {
            Text("Its \(removing?.files.formatted() ?? "") files leave the index. Adding it back later indexes them "
                 + "again.")
        }
    }

    private var removalTitle: String {
        "Stop searching “\(removing.map { ($0.path as NSString).lastPathComponent } ?? "")”?"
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
        LabeledContent("Extensions") {
            TextField("Extensions", text: $text, prompt: Text("e.g. heic, txt"))
                .labelsHidden()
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
                Button(model.status.paused ? "Resume" : "Pause", action: togglePause)
            }
        }
    }

    /// "357 of 365 files searchable · 8 waiting · 2 long files to finish"
    private var detail: String {
        let status = model.status
        var text = "\(status.searchable.formatted()) of \(status.files.formatted()) files searchable"
        if status.pending > 0 { text += " · \(status.pending.formatted()) waiting" }
        if status.unfinished > 0 {
            text += " · \(status.unfinished.formatted()) long \(status.unfinished == 1 ? "file" : "files") to finish"
        }
        if model.download.isActive { text += " · model \(model.download.progressText)" }
        return text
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
                        Text(summary.missing ? "Not connected" : "No access")
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .padding(.horizontal, PerglassesTokens.settingsBadgeHorizontalPadding)
                            .padding(.vertical, PerglassesTokens.settingsBadgeVerticalPadding)
                            .background(Capsule().fill(Color.orange.opacity(PerglassesTokens.settingsBadgeOpacity)))
                    }
                    if summary.unreadable {
                        Button("Allow in Settings…", action: openFolderPrivacySettings)
                            .buttonStyle(.link)
                            .font(.system(size: PerglassesTokens.fontCaption))
                    }
                }
                Text(tildePath(summary.path))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !summary.kinds.isEmpty {
                    KindCounts(counts: summary.kinds).padding(.top, PerglassesTokens.settingsKindTopPadding)
                }
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            VStack(alignment: .trailing, spacing: PerglassesTokens.settingsRowTextSpacing) {
                Text(summary.missing || summary.unreadable ? "Kept for when it's back"
                     : "\(summary.indexed.formatted()) of \(summary.files.formatted()) indexed")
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
                        .help("Why some files aren't searchable")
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
            .help("Stop searching this folder")
            .accessibilityLabel("Remove \((summary.path as NSString).lastPathComponent)")
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    private var states: String {
        [summary.pending > 0 ? "\(summary.pending.formatted()) waiting" : nil,
         summary.unfinished > 0
            ? "\(summary.unfinished.formatted()) long \(summary.unfinished == 1 ? "file" : "files") to finish" : nil,
         summary.skipped > 0 ? "\(summary.skipped.formatted()) skipped" : nil,
         summary.failed > 0 ? "\(summary.failed.formatted()) couldn't be read" : nil,
         summary.leftOutCount > 0 ? "\(summary.leftOutCount.formatted()) not read" : nil].compactMap { $0 }
            .joined(separator: " · ")
    }

    /// One line per reason: what the crawl never queued from this folder, then what was skipped once read.
    private var reasons: [String] {
        let crawl: [String: String] = [
            "other type": "of types Perglasses doesn't read",
            "app or bundle": "inside apps or bundles",
            "Photos library": "in a Photos library (its photos aren't read yet)",
            "link or special file": "links or special files",
            "in the cloud, not downloaded": "only in the cloud, not downloaded",
            "inside a code project": "inside code projects, where only screenshots count",
            "dataset": "in folders that look like datasets",
            "code or data file": "code or data files",
            "excluded type": "of the file types you skip",
        ]
        let leftOut = summary.leftOut.sorted { $0.value > $1.value }.map { reason, count in
            reason.hasPrefix("folders ") ? "\(count.formatted()) folders weren't opened (\(reason.dropFirst(8)))"
                : "\(count.formatted()) \(crawl[reason] ?? reason)"
        }
        let skipped = summary.skippedReasons.sorted { $0.value > $1.value }.map { "\($1.formatted()) skipped: \($0)" }
        return leftOut + skipped
    }
}

private struct StorageSettings: View {
    let state: SettingsState

    var body: some View {
        Form {
            Section {
                LabeledContent("EmbeddingGemma 2") {
                    Text("Google · Apache 2.0 · 865 MB")
                }
                LabeledContent("Status") {
                    HStack(spacing: PerglassesTokens.settingsStorageSpacing) {
                        Text(state.model.download.isReady ? "Downloaded" : state.model.download.progressText)
                        switch state.model.download.phase {
                        case .needed, .failed:
                            Button("Download") { state.model.download.start() }.controlSize(.small)
                            Button("Use Files…") { state.model.download.chooseFiles(for: NSApp.keyWindow) }
                                .controlSize(.small)
                        default:
                            EmptyView()
                        }
                    }
                }
                LabeledContent("Location") {
                    PathButton(url: state.model.settings.modelsDirectory)
                }
            } header: {
                Text("Model")
            } footer: {
                if !state.model.download.isReady {
                    HStack(alignment: .firstTextBaseline) {
                        Text("If your network blocks Hugging Face, download the two files on another network and "
                             + "click Use Files… to choose them. Perglasses checks them before it uses them.")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Copy Links") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ModelDownload.links, forType: .string)
                        }
                        .controlSize(.small)
                        .help("Copies the addresses of the two files")
                    }
                }
            }
            Section("Index") {
                LabeledContent("Size on disk", value: bytes(state.indexSize))
                if state.model.hasCode {
                    LabeledContent("Code index", value: bytes(state.codeIndexSize))
                }
                LabeledContent("Location") {
                    PathButton(url: state.model.settings.indexDirectory)
                }
            }
            Section("Privacy") {
                Text("Perglasses reads the folders you choose and keeps what it learns in its index, on this Mac. "
                     + (state.app.updates.enabled
                        ? "It goes online to download its model and check for updates. Neither sends information about your files."
                        : "It goes online to download its model. The download sends no information about your files."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Text("Perglasses \(AppVersionInfo().shortVersion) · "
                     + "EmbeddingGemma 2 by Google (Apache 2.0), run by llama.cpp (MIT).")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Code search: its folders and how far along their index is, the editor results open in, and turning it off.
private struct CodeSettings: View {
    @Bindable var state: SettingsState
    @State private var turningOff = false
    @State private var removing: Engine.RootSummary?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsCodeSpacing) {
                    Text("Search your code").font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                    Text("Find code by what it does, or by a name in it: type code: in the search panel, as in "
                         + "“code: retry with backoff”. Code has an index of its own, and it never shows up in "
                         + "other searches.")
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
                    Text("No code folders yet. Add the folders that hold your projects.")
                        .foregroundStyle(.secondary)
                }
                ForEach(state.codeSummaries) { summary in
                    FolderStatusRow(summary: summary) { removing = summary }
                }
            } header: {
                Text("Code folders")
            } footer: {
                HStack {
                    Button(action: state.addCodeFolders) {
                        Label(state.model.hasCode ? "Add Folders…" : "Choose Code Folders…", systemImage: "plus")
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
                            Text(tildePath(folder.path)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button {
                                state.app.applyCodeFolders(state.model.settings.codeRoots,
                                                           excluded: state.model.settings.codeExcluded.filter { $0 != folder })
                            } label: {
                                Image(systemName: "minus")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Search this folder's code again")
                            .accessibilityLabel("Search \((folder.path as NSString).lastPathComponent) code again")
                        }
                    }
                    if state.model.settings.codeExcluded.isEmpty {
                        Text("None. What git ignores, vendored and generated code are skipped anyway.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Skip these folders")
                } footer: {
                    HStack {
                        Button {
                            state.app.pickFolders(
                                for: NSApp.keyWindow,
                                prompt: "Skip",
                                message: "Choose code folders for Perglasses to skip."
                            ) { folders in
                                guard !folders.isEmpty else { return }
                                let excluded = state.model.settings.codeExcluded
                                state.app.applyCodeFolders(state.model.settings.codeRoots,
                                                           excluded: excluded + folders.filter { !excluded.contains($0) })
                            }
                        } label: {
                            Label("Skip a Folder…", systemImage: "plus")
                        }
                        Spacer()
                    }
                }
            }
            Section {
                Picker("Open code in", selection: Binding(get: { CodeEditor.chosen(state.model.settings.codeEditor).id },
                                                          set: { state.app.setCodeEditor($0) })) {
                    ForEach(CodeEditor.installed) { editor in Text(editor.name).tag(editor.id) }
                    Text(CodeEditor.defaultApp.name).tag(CodeEditor.defaultApp.id)
                }
            } footer: {
                Text("A result opens there at the line that matched. Space shows the whole file in Quick Look.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }
            Section {
                Text("The code index keeps your code's text on this Mac, as the main index keeps your documents'. "
                     + "It skips what git ignores, vendored and generated code, data files, and anything that looks "
                     + "like a key or a password.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.model.hasCode {
                    HStack {
                        Spacer()
                        Button("Turn Off Code Search…", role: .destructive) { turningOff = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.model.status) { state.statusChanged() }
        .confirmationDialog("Turn off code search?", isPresented: $turningOff) {
            Button("Turn Off", role: .destructive) {
                state.app.applyCodeFolders([], excluded: [])
                Task { await state.refresh() }
            }
        } message: {
            Text("The code index (\(bytes(state.codeIndexSize))) is deleted. Turning it on again reads the code again.")
        }
        .confirmationDialog("Stop searching the code in “\(removing.map { ($0.path as NSString).lastPathComponent } ?? "")”?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                guard let removing else { return }
                state.app.removeCodeFolder(URL(fileURLWithPath: removing.path))
                Task { await state.refresh() }
            }
        } message: {
            Text("Its \(removing?.files.formatted() ?? "") code files leave the code index.")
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
                    Text(versionInfo.displayVersion)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("On-device semantic file search for Apple Silicon Macs.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, PerglassesTokens.aboutHeaderVerticalPadding)
            }
            Section("Credits") {
                LabeledContent("Website") {
                    if let url = URL(string: "https://perglasses.com") {
                        Link("perglasses.com", destination: url)
                    }
                }
                LabeledContent("License", value: "MIT License (© 2026)")
                LabeledContent("Embedding Model", value: "EmbeddingGemma 2 (Apache 2.0)")
                LabeledContent("Inference Engine", value: "llama.cpp & ggml (MIT)")
                LabeledContent("Updates", value: "Sparkle (MIT)")
            }
            if acknowledgementsURL != nil || licenseURL != nil {
                Section {
                    HStack(spacing: PerglassesTokens.aboutCreditSpacing) {
                        if let acknowledgementsURL {
                            Button("Acknowledgements…") {
                                NSWorkspace.shared.open(acknowledgementsURL)
                            }
                        }
                        if let licenseURL {
                            Button("License…") {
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
                Text(tildePath(url.path)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "arrow.right.circle.fill").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("Show in Finder")
    }
}
