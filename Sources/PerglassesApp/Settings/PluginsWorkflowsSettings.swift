import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import SwiftUI

// MARK: - Shared macOS 26/27 System Settings Components

enum SettingsBadgeStyle {
    case sidebar
    case row
}

/// Native macOS System Settings rounded-square tinted icon badge.
struct SettingsIconBadge: View {
    let symbol: String
    let tint: Color
    var style: SettingsBadgeStyle = .row
    var dimmed = false

    var body: some View {
        let side = style == .sidebar
            ? PerglassesTokens.settingsSidebarIconSize
            : PerglassesTokens.settingsRowBadgeSize
        let radius = style == .sidebar
            ? PerglassesTokens.settingsSidebarIconCornerRadius
            : PerglassesTokens.settingsRowBadgeCornerRadius
        let fontSize = style == .sidebar
            ? PerglassesTokens.settingsSidebarIconSymbolSize
            : PerglassesTokens.settingsRowBadgeSymbolSize

        ZStack {
            if style == .sidebar {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.opacity(PerglassesTokens.settingsSidebarIconTopOpacity),
                                tint.opacity(PerglassesTokens.settingsSidebarIconBottomOpacity),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Image(systemName: symbol)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tint.opacity(PerglassesTokens.settingsRowBadgeFillOpacity))
                Image(systemName: symbol)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: side, height: side)
        .opacity(dimmed ? PerglassesTokens.settingsRowBadgeDisabledOpacity : 1)
        .accessibilityHidden(true)
    }
}

/// Clean monospaced keycap shortcut pill matching native macOS System Settings.
struct SettingsShortcutPill: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium).monospacedDigit())
            .tracking(PerglassesTokens.settingsShortcutPillTracking)
            .foregroundStyle(.primary)
            .padding(.horizontal, PerglassesTokens.settingsShortcutPillPaddingH)
            .padding(.vertical, PerglassesTokens.settingsShortcutPillPaddingV)
            .background(
                RoundedRectangle(cornerRadius: PerglassesTokens.settingsShortcutPillCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(PerglassesTokens.settingsShortcutPillFillOpacity))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PerglassesTokens.settingsShortcutPillCornerRadius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(PerglassesTokens.settingsShortcutPillStrokeOpacity),
                        lineWidth: PerglassesTokens.hairlineWidth
                    )
            )
            .fixedSize()
    }
}

/// Compact semantic status indicator dot + label.
struct SettingsStatusIndicator: View {
    let label: String
    let tint: Color

    var body: some View {
        HStack(spacing: PerglassesTokens.settingsStatusDotSpacing) {
            Circle()
                .fill(tint)
                .frame(
                    width: PerglassesTokens.settingsStatusDotSize,
                    height: PerglassesTokens.settingsStatusDotSize
                )
            Text(label)
                .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }
}

private extension PluginPackID {
    var tint: Color {
        switch self {
        case .windowTiling: .blue
        case .webSearch: .teal
        case .clipboard: .orange
        }
    }
}

// MARK: - Plugins & Workflows Pane

/// Centerpiece pane for creating workflows by voice or text, managing bundled plugins, and organizing personal workflows.
struct PluginsWorkflowsSettings: View {
    @Bindable var state: SettingsState
    @State private var promptText = ""
    @State private var draftFlow: PGFlowDocument?
    @State private var draftPlan: RecipeDryRunPlan?
    @State private var draftHotkey: String?
    @State private var draftStatus: String?
    @State private var showingImportRecipe = false
    @State private var quickKeyTarget: QuickKeyEditTarget?

    private var voice: VoiceInputService { state.app.launcher.voiceInput }

    var body: some View {
        Form {
            Section("Create Workflow") {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsControlSpacing) {
                    HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                        TextField(
                            "",
                            text: $promptText,
                            prompt: Text(verbatim: "Describe a shortcut, e.g. \"⌥⌘7 pastes my email\"")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Describe a new workflow")
                        .onSubmit { synthesizeDraft() }

                        if voice.isListening {
                            Button {
                                voice.toggle { text, isFinal in
                                    promptText = text
                                    if isFinal { synthesizeDraft() }
                                }
                            } label: {
                                HStack(spacing: PerglassesTokens.settingsStatusDotSpacing) {
                                    Image(systemName: "waveform")
                                    Text("Stop")
                                }
                                .padding(.horizontal, PerglassesTokens.settingsMicActivePaddingH)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.regular)
                            .help("Stop voice dictation")
                            .accessibilityLabel("Stop dictation")
                        } else {
                            Button {
                                voice.toggle { text, isFinal in
                                    promptText = text
                                    if isFinal { synthesizeDraft() }
                                }
                            } label: {
                                Image(systemName: "mic.fill")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .help("Dictate a workflow on-device")
                            .accessibilityLabel("Dictate workflow")
                        }

                        Button("Create") {
                            synthesizeDraft()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let note = voice.statusNote ?? draftStatus {
                        Label {
                            Text(note)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: voice.isListening ? "waveform" : "info.circle")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(voice.isListening ? Color.red : Color.secondary)
                        }
                    }

                    if let draft = draftFlow, let plan = draftPlan {
                        draftPreviewCard(draft, plan: plan)
                    }
                }

                Picker("Voice Language", selection: Binding(
                    get: { voice.localeChoice },
                    set: { voice.localeChoice = $0 }
                )) {
                    ForEach(VoiceDictationLocale.allCases) { loc in
                        Text(loc.title).tag(loc)
                    }
                }
                .pickerStyle(.menu)
            }

            Section("Bundled Plugins") {
                ForEach(PluginPackID.allCases) { pack in
                    HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                        SettingsIconBadge(
                            symbol: pack.symbol,
                            tint: pack.tint,
                            style: .row,
                            dimmed: !state.packState.isEnabled(pack)
                        )
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            Text(pack.title)
                                .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                .lineLimit(1)
                            Text(pack.subtitle)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        HStack(spacing: PerglassesTokens.settingsControlSpacing) {
                            Button("Configure…") {
                                state.configuringPack = pack
                            }
                            .controlSize(.small)
                            Toggle("", isOn: Binding(
                                get: { state.packState.isEnabled(pack) },
                                set: { on in
                                    state.app.launcher.setPackEnabled(pack, on)
                                    state.packState = state.app.launcher.pluginStore.packState
                                    state.app.reloadDynamicHotkeys()
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .accessibilityLabel("Enable \(pack.title)")
                        }
                    }
                    .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                }
            }

            Section("My Workflows") {
                if state.workflows.isEmpty {
                    Text("No personal workflows yet. Describe one above or import a saved workflow.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.workflows) { flow in
                        workflowRow(flow)
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        importPGFlowFile()
                    } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)

                    Button {
                        showingImportRecipe = true
                    } label: {
                        Label("Paste Shared…", systemImage: "doc.on.clipboard")
                    }
                    .controlSize(.small)

                    Spacer(minLength: 0)

                    Button {
                        openWorkflowsFolder()
                    } label: {
                        Label("Open Folder", systemImage: "folder")
                    }
                    .controlSize(.small)
                }
            }

            Section {
                if state.shortcuts.isEmpty {
                    Text("No macOS Shortcuts found yet. Click Refresh to scan installed Apple Shortcuts.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.shortcuts.prefix(24)) { shortcut in
                        shortcutRow(shortcut)
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        state.app.launcher.shortcutsCatalog.refreshInBackground(force: true)
                        state.shortcuts = state.app.launcher.shortcutsCatalog.allShortcuts
                    } label: {
                        Label("Refresh Shortcuts", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)

                    Spacer(minLength: 0)
                }
            } header: {
                Text("Apple Shortcuts")
            } footer: {
                Text("Assign a 2–4 letter Quick Key (e.g. nr, sm) to rank any Shortcut #1 in Quick Search.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }

            Section("Sync Folder") {
                LabeledContent("Workflows folder") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(verbatim: tildePath(state.model.settings.launcherSyncDirectory.path))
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
                                    draftStatus = err
                                } else {
                                    Task { await state.refresh() }
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $state.configuringPack) { pack in
            PackConfigModal(pack: pack, state: state)
        }
        .sheet(item: $state.pendingImportFlow) { flow in
            PGFlowReviewImportSheet(flow: flow) { approved in
                do {
                    try state.app.launcher.pluginStore.save(approved, pinTrust: true)
                    state.workflows = state.app.launcher.pluginStore.workflows
                    state.app.reloadDynamicHotkeys()
                    draftStatus = "Imported “\(approved.name)” and verified locally."
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showingImportRecipe) {
            AdaptiveRecipeImportSheet(
                existingHotkeys: state.app.allAssignedHotkeys(),
                existingRecipeIDs: Set(state.workflows.map(\.id)),
                installedApps: state.app.launcher.appCatalog.allApps,
                onApproveAndPin: { pinned in
                    do {
                        let flow = PGFlowDocument.fromRecipeIR(pinned)
                        try state.app.launcher.pluginStore.save(flow, pinTrust: true)
                        state.workflows = state.app.launcher.pluginStore.workflows
                        state.app.reloadDynamicHotkeys()
                        draftStatus = "Imported “\(flow.name)” into My Workflows."
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            )
        }
        .sheet(item: $quickKeyTarget) { target in
            QuickKeyEditorSheet(target: target) { newAlias in
                saveQuickKey(newAlias, for: target)
            }
        }
    }

    @ViewBuilder
    private func workflowRow(_ flow: PGFlowDocument) -> some View {
        let trusted = state.app.launcher.pluginStore.isTrusted(flow)
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            SettingsIconBadge(
                symbol: flow.usesAI ? "sparkles" : "bolt.fill",
                tint: flow.usesAI ? .purple : .accentColor,
                style: .row,
                dimmed: !flow.enabled
            )

            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text(flow.name)
                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                    .foregroundStyle(flow.enabled ? .primary : .secondary)
                    .lineLimit(1)
                Text(workflowSubtitle(flow, trusted: trusted))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(trusted ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }

            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)

            HStack(spacing: PerglassesTokens.settingsWorkflowActionSpacing) {
                if let qk = flow.trigger.normalizedQuickKey {
                    SettingsShortcutPill(text: qk)
                }
                if let hk = flow.trigger.hotkey, let combo = KeyCombo(hk) {
                    SettingsShortcutPill(text: combo.display)
                }

                Toggle("", isOn: Binding(
                    get: { flow.enabled },
                    set: { enabled in
                        try? state.app.launcher.pluginStore.setWorkflowEnabled(id: flow.id, enabled: enabled)
                        state.workflows = state.app.launcher.pluginStore.workflows
                        state.app.reloadDynamicHotkeys()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("Enable \(flow.name)")

                Menu {
                    Button {
                        quickKeyTarget = .workflow(
                            id: flow.id,
                            name: flow.name,
                            currentAlias: flow.trigger.normalizedQuickKey ?? ""
                        )
                    } label: {
                        Label("Set Quick Key…", systemImage: "key")
                    }
                    Button {
                        if let url = state.app.launcher.pluginStore.fileURL(forID: flow.id) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                    Divider()
                    Button(role: .destructive) {
                        try? state.app.launcher.pluginStore.delete(id: flow.id)
                        state.workflows = state.app.launcher.pluginStore.workflows
                        state.app.reloadDynamicHotkeys()
                    } label: {
                        Label("Delete Workflow", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: PerglassesTokens.fontBodyPlus))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Workflow actions")
                .accessibilityLabel("Actions for \(flow.name)")
            }
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
        .help(workflowTooltip(flow, trusted: trusted))
    }

    @ViewBuilder
    private func draftPreviewCard(_ draft: PGFlowDocument, plan: RecipeDryRunPlan) -> some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.settingsControlSpacing) {
            HStack(spacing: PerglassesTokens.settingsRowSpacing) {
                SettingsIconBadge(
                    symbol: draft.usesAI ? "sparkles" : "bolt.fill",
                    tint: draft.usesAI ? .purple : .accentColor,
                    style: .row
                )
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                    Text(draft.name)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                    Text("\(plan.steps.count) \(plan.steps.count == 1 ? "action" : "actions") ready to save")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                ForEach(plan.steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.launcherMetaSpacing) {
                        Text("\(step.id + 1).")
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("\(step.title) — \(step.detail)")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .lineLimit(2)
                    }
                }
            }

            HStack(alignment: .center, spacing: PerglassesTokens.previewActionsSpacing) {
                ShortcutRecorder(
                    combo: draftHotkey.flatMap { KeyCombo($0) },
                    apply: { (combo: KeyCombo) -> String? in
                        if let conflict = state.app.hotkeyConflictMessage(for: combo) { return conflict }
                        draftHotkey = combo.spec
                        return nil
                    },
                    listening: { (active: Bool) in state.app.hotkeyRecording(active) },
                    onClear: { draftHotkey = nil },
                    alignment: .leading
                )
                Spacer(minLength: 0)
                Button("Discard") {
                    draftFlow = nil
                    draftPlan = nil
                    draftHotkey = nil
                }
                Button("Save & Activate") {
                    saveDraftFlow()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(PerglassesTokens.launcherHandoffBannerPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.launcherHandoffBannerCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(PerglassesTokens.launcherHandoffBannerOpacity))
        )
    }

    @ViewBuilder
    private func shortcutRow(_ shortcut: ShortcutItem) -> some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            SettingsIconBadge(
                symbol: "square.2.layers.3d.top.filled",
                tint: .pink,
                style: .row
            )

            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text(shortcut.name)
                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                    .lineLimit(1)
                Text(shortcut.quickKey.map { "Quick Key: \($0)" } ?? (shortcut.folder ?? "Apple Shortcut"))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)

            HStack(spacing: PerglassesTokens.settingsWorkflowActionSpacing) {
                if let qk = shortcut.quickKey {
                    SettingsShortcutPill(text: qk)
                }
                Button(shortcut.quickKey == nil ? "Set Quick Key…" : "Edit…") {
                    quickKeyTarget = .shortcut(
                        name: shortcut.name,
                        currentAlias: shortcut.quickKey ?? ""
                    )
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    private func saveQuickKey(_ rawAlias: String, for target: QuickKeyEditTarget) -> String? {
        let trimmed = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let normalized = QuickKeyNormalizer.normalize(trimmed) else {
                return "Quick Key must be 2–4 letters or digits (e.g. em, nr, sm)."
            }
            switch target {
            case let .workflow(id, _, _):
                if let conflict = state.app.quickKeyConflictMessage(for: normalized, excludingWorkflowID: id) {
                    return conflict
                }
            case let .shortcut(name, _):
                if let conflict = state.app.quickKeyConflictMessage(for: normalized, excludingShortcutName: name) {
                    return conflict
                }
            }
        }

        do {
            switch target {
            case let .workflow(id, _, _):
                try state.app.launcher.pluginStore.setWorkflowAlias(id: id, alias: trimmed.isEmpty ? nil : trimmed)
                state.workflows = state.app.launcher.pluginStore.workflows
            case let .shortcut(name, _):
                try state.app.launcher.shortcutsCatalog.setQuickKey(trimmed.isEmpty ? nil : trimmed, forShortcut: name)
                state.shortcuts = state.app.launcher.shortcutsCatalog.allShortcuts
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func workflowSubtitle(_ flow: PGFlowDocument, trusted: Bool) -> String {
        var parts: [String] = []
        let count = flow.steps.count
        parts.append("\(count) \(count == 1 ? "action" : "actions")")
        if let qk = flow.trigger.normalizedQuickKey {
            parts.append("Quick Key: \(qk)")
        }
        if let kw = flow.trigger.keyword, !kw.isEmpty {
            parts.append("keyword: \(kw)")
        }
        if flow.usesAI {
            parts.append("AI-assisted")
        }
        if !trusted {
            parts.append("Needs approval")
        }
        return parts.joined(separator: " · ")
    }

    private func workflowTooltip(_ flow: PGFlowDocument, trusted: Bool) -> String {
        let digestPrefix = String(flow.canonicalDigest().prefix(12))
        let status = trusted ? "Verified locally (SHA-256 \(digestPrefix)…)" : "Not yet verified locally"
        return "\(flow.name) · \(flow.computedTier.badgeTitle) · \(status)"
    }

    private func openWorkflowsFolder() {
        let dir = state.app.launcher.pluginStore.workflowsDirectory
        NSWorkspace.shared.open(dir)
    }

    private func synthesizeDraft() {
        let cleaned = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        draftStatus = "Creating workflow…"
        let ctx = ContextPacket.captureLive(provenance: state.app.launcher.provenance)
        let cfg = state.app.launcher.synthesisConfig
        let engine = state.app.launcher.synthesisEngine
        let exec = state.app.launcher.recipeExecutor!
        Task {
            let result = await engine.synthesize(intent: cleaned, context: ctx, config: cfg, executor: exec)
            let doc = PGFlowDocument.fromRecipeIR(result.recipe, prompt: cleaned)
            draftFlow = doc
            draftPlan = result.dryRunPlan
            draftHotkey = doc.trigger.hotkey
            draftStatus = result.note ?? "Review the steps below, then click Save & Activate."
        }
    }

    private func saveDraftFlow() {
        guard var flow = draftFlow else { return }
        flow.trigger.hotkey = draftHotkey
        do {
            try state.app.launcher.pluginStore.save(flow, pinTrust: true)
            state.workflows = state.app.launcher.pluginStore.workflows
            state.app.reloadDynamicHotkeys()
            draftStatus = "Saved “\(flow.name)” to My Workflows."
            draftFlow = nil
            draftPlan = nil
            draftHotkey = nil
            promptText = ""
        } catch {
            draftStatus = "Could not save workflow: \(error.localizedDescription)"
        }
    }

    private func importPGFlowFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a workflow file to review and import."
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url),
           let doc = try? PGFlowDocument.decode(from: data) {
            state.pendingImportFlow = doc
        }
    }
}

// MARK: - Bundled Plugin Configuration Modal

/// Modal configuration wrapper for each of the 3 bundled plugins.
private struct PackConfigModal: View {
    let pack: PluginPackID
    @Bindable var state: SettingsState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                SettingsIconBadge(symbol: pack.symbol, tint: pack.tint, style: .row)
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                    Text(pack.title)
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(pack.subtitle)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(PerglassesTokens.launcherEditorPadding)

            Divider()

            Group {
                switch pack {
                case .windowTiling:
                    WindowManagementSettings(state: state)
                case .webSearch:
                    WebSearchesConfigView(state: state)
                case .clipboard:
                    ClipboardSnippetsSettings(state: state)
                }
            }
        }
        .frame(
            minWidth: PerglassesTokens.settingsPackSheetMinWidth,
            idealWidth: PerglassesTokens.settingsPackSheetIdealWidth,
            minHeight: PerglassesTokens.settingsPackSheetMinHeight,
            idealHeight: PerglassesTokens.settingsPackSheetIdealHeight
        )
    }
}

// MARK: - Web Searches Configuration View

/// Dedicated Web & AI Search configuration view.
struct WebSearchesConfigView: View {
    @Bindable var state: SettingsState
    @State private var showingNewWebSearch = false
    @State private var editingWebSearch: WebSearchTemplate?

    var body: some View {
        Form {
            Section("Quick Search Shortcuts") {
                LabeledContent("Search Google") {
                    SettingsShortcutPill(text: "⌃↩")
                }
                LabeledContent("Ask Google AI Mode") {
                    SettingsShortcutPill(text: "⌥↩")
                }
                LabeledContent("Generate AI Workflow") {
                    SettingsShortcutPill(text: "⌘↩")
                }
            }

            Section("Custom Web Searches") {
                ForEach(state.webSearches) { template in
                    HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                        SettingsIconBadge(
                            symbol: template.isGoogleAIMode ? "sparkles" : "globe",
                            tint: template.isGoogleAIMode ? .purple : .teal,
                            style: .row
                        )
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                                Text(template.name)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                    .lineLimit(1)
                                if template.isFallback {
                                    Text("Fallback")
                                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(verbatim: template.urlTemplate)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        HStack(spacing: PerglassesTokens.settingsWorkflowActionSpacing) {
                            SettingsShortcutPill(text: template.keyword)
                            Toggle("", isOn: Binding(
                                get: { template.isFallback },
                                set: { enabled in toggleFallback(template, isFallback: enabled) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("Show as fallback in Quick Search")
                            .accessibilityLabel("Show \(template.name) as fallback")

                            Menu {
                                Button {
                                    editingWebSearch = template
                                } label: {
                                    Label("Edit…", systemImage: "pencil")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    deleteTemplate(template)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: PerglassesTokens.fontBodyPlus))
                                    .foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Search actions")
                            .accessibilityLabel("Actions for \(template.name)")
                        }
                    }
                    .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                }

                Button {
                    showingNewWebSearch = true
                } label: {
                    Label("Add Web Search…", systemImage: "plus")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingNewWebSearch) {
            WebSearchEditorSheet(existing: nil) { saveTemplate($0) }
        }
        .sheet(item: $editingWebSearch) { item in
            WebSearchEditorSheet(existing: item) { saveTemplate($0) }
        }
    }

    @discardableResult
    private func saveTemplate(_ item: WebSearchTemplate) -> String? {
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

    private func toggleFallback(_ item: WebSearchTemplate, isFallback: Bool) {
        guard let updated = WebSearchTemplate(
            id: item.id,
            name: item.name,
            keyword: item.keyword,
            aliases: item.aliases,
            urlTemplate: item.urlTemplate,
            isFallback: isFallback
        ) else { return }
        _ = saveTemplate(updated)
    }

    private func deleteTemplate(_ item: WebSearchTemplate) {
        let list = state.app.launcher.dataStore.webSearches.filter { $0.id != item.id }
        try? state.app.launcher.dataStore.saveWebSearches(list)
        state.webSearches = state.app.launcher.dataStore.webSearches
    }
}

// MARK: - Workflow Import Review Sheet

/// Review and local approval sheet for imported workflow files.
private struct PGFlowReviewImportSheet: View {
    let flow: PGFlowDocument
    let onApprove: (PGFlowDocument) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text("Review Workflow")
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                LabeledContent("Name") { Text(flow.name) }
                LabeledContent("Safety Level") { Text(flow.computedTier.badgeTitle) }
                if let hk = flow.trigger.hotkey {
                    LabeledContent("Shortcut") {
                        SettingsShortcutPill(text: KeyCombo(hk)?.display ?? hk)
                    }
                }
                if let kw = flow.trigger.keyword {
                    LabeledContent("Keyword") {
                        SettingsShortcutPill(text: kw)
                    }
                }
                LabeledContent("Trust Fingerprint") {
                    Text(verbatim: String(flow.canonicalDigest().prefix(16)) + "…")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            if let errorMsg {
                Label(errorMsg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Approve & Save") {
                    if let err = onApprove(flow) {
                        errorMsg = err
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.launcherEditorMinWidth,
            idealWidth: PerglassesTokens.launcherEditorIdealWidth,
            minHeight: PerglassesTokens.launcherEditorMinHeight,
            idealHeight: PerglassesTokens.launcherEditorIdealHeight
        )
    }
}

// MARK: - Permissions & Trust Pane

/// Consolidated Permissions & Trust pane: macOS privacy permissions, local workflow trust, and OS control safeguards.
struct PermissionsTrustSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        Form {
            Section {
                personalDataToggleRow(
                    symbol: "person.crop.circle.fill",
                    tint: .blue,
                    title: "Contacts",
                    subtitle: "Match names, nicknames, emails, phone numbers, and companies with multilingual search.",
                    status: state.contactsAuthStatus,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts",
                    isOn: Binding(
                        get: { state.contactsSearchEnabled },
                        set: { state.toggleContactsSearch($0) }
                    )
                )

                personalDataToggleRow(
                    symbol: "calendar",
                    tint: .red,
                    title: "Calendar & 1-Click Join",
                    subtitle: "Search upcoming 14-day events and join Zoom, Meet, Teams, Feishu, or Tencent meetings in 1 click.",
                    status: state.calendarAuthStatus,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars",
                    isOn: Binding(
                        get: { state.calendarSearchEnabled },
                        set: { state.toggleCalendarSearch($0) }
                    )
                )

                personalDataToggleRow(
                    symbol: "checklist",
                    tint: .orange,
                    title: "Reminders",
                    subtitle: "Search open reminders, mark them complete, or type “remind <task>” in Quick Search.",
                    status: state.remindersAuthStatus,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders",
                    isOn: Binding(
                        get: { state.remindersSearchEnabled },
                        set: { state.toggleRemindersSearch($0) }
                    )
                )
            } header: {
                Text("Personal Data (Opt-In)")
            } footer: {
                Text("Off by default. Perglasses never prompts macOS for Contacts, Calendar, or Reminders access until you turn a provider on.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                browserToggleRow(
                    symbol: "bookmark.fill",
                    tint: .teal,
                    title: "Browser Bookmarks",
                    subtitle: "Read-only snapshot of Chrome, Arc, Brave, Edge, Vivaldi, Dia, and Safari bookmarks (zero database locks).",
                    isOn: Binding(
                        get: { state.browserBookmarksEnabled },
                        set: { state.toggleBrowserBookmarks($0) }
                    )
                )

                browserToggleRow(
                    symbol: "macwindow.on.rectangle",
                    tint: .indigo,
                    title: "Open Browser Tabs",
                    subtitle: "Switch directly to open tabs in currently running browsers (<150 ms non-blocking snapshot; never launches closed browsers).",
                    isOn: Binding(
                        get: { state.browserOpenTabsEnabled },
                        set: { state.toggleBrowserOpenTabs($0) }
                    )
                )

                if state.browserBookmarksEnabled || state.browserOpenTabsEnabled {
                    VStack(alignment: .leading, spacing: PerglassesTokens.settingsBrowserGridSpacing) {
                        Text("Enabled Browsers")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: PerglassesTokens.settingsBrowserGridSpacing) {
                            ForEach(BrowserKind.primarySettingsBrowsers) { browser in
                                let active = state.enabledBrowsers.contains(browser)
                                Button {
                                    state.toggleBrowser(browser, enabled: !active)
                                } label: {
                                    HStack(spacing: PerglassesTokens.personalRowPillSpacing) {
                                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                        Text(browser.shortDisplayName)
                                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                                    .padding(.horizontal, PerglassesTokens.settingsBrowserChipPaddingH)
                                    .padding(.vertical, PerglassesTokens.settingsBrowserChipPaddingV)
                                    .background(
                                        RoundedRectangle(
                                            cornerRadius: PerglassesTokens.settingsBrowserChipCornerRadius,
                                            style: .continuous
                                        )
                                        .fill(active
                                              ? Color.accentColor.opacity(PerglassesTokens.settingsBrowserChipFillOpacity)
                                              : Color.primary.opacity(PerglassesTokens.settingsBrowserChipInactiveOpacity))
                                    )
                                    .overlay(
                                        RoundedRectangle(
                                            cornerRadius: PerglassesTokens.settingsBrowserChipCornerRadius,
                                            style: .continuous
                                        )
                                        .strokeBorder(
                                            active
                                                ? Color.accentColor.opacity(PerglassesTokens.settingsBrowserChipStrokeOpacity)
                                                : Color.clear,
                                            lineWidth: PerglassesTokens.hairlineWidth
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(browser.displayName) browser search")
                                .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                }
            } header: {
                Text("Browser Bookmarks & Tabs (Opt-In)")
            } footer: {
                Text("Chromium bookmarks are plain local JSON files. Safari bookmarks require Full Disk Access and are skipped silently if unavailable. Never shared with AI agents.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("System Permissions") {
                permissionRow(
                    symbol: "figure.stand",
                    tint: .blue,
                    title: "Accessibility",
                    subtitle: "Required for auto-pasting snippets and snapping windows.",
                    statusLabel: state.app.launcher.autoPaste.isAccessibilityTrusted ? "Granted" : "Not Granted",
                    granted: state.app.launcher.autoPaste.isAccessibilityTrusted,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                )

                permissionRow(
                    symbol: "mic.fill",
                    tint: .orange,
                    title: "Microphone",
                    subtitle: "Used for on-device voice workflow dictation.",
                    statusLabel: VoiceInputService.microphoneStatusLabel,
                    granted: VoiceInputService.microphoneGranted,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                )

                permissionRow(
                    symbol: "waveform",
                    tint: .purple,
                    title: "Speech Recognition",
                    subtitle: "Transcribes spoken workflows locally on your Mac.",
                    statusLabel: VoiceInputService.speechStatusLabel,
                    granted: VoiceInputService.speechGranted,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
                )
            }

            Section("Local Trust") {
                let trustedCount = state.workflows.filter { state.app.launcher.pluginStore.isTrusted($0) }.count
                let allTrusted = trustedCount == state.workflows.count
                LabeledContent("Verified Workflows") {
                    SettingsStatusIndicator(
                        label: "\(trustedCount) of \(state.workflows.count) verified",
                        tint: allTrusted ? .green : .orange
                    )
                    .help("Each workflow is verified locally with a SHA-256 fingerprint before running.")
                }
                LabeledContent("Privacy Boundary") {
                    Text("Workflows and clipboard history are human-triggered only")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }

            Section("OS Control") {
                let control = state.app.control
                LabeledContent("Active Session") {
                    if let grant = control.activeGrant {
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            SettingsStatusIndicator(
                                label: "\(grant.appName) (\(grant.mode == .interactive ? "Interactive" : "Safe"))",
                                tint: .orange
                            )
                            Button("Revoke") { control.revokeAll(reason: "settings_revoke") }
                                .controlSize(.small)
                        }
                    } else {
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            Text("None")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                            SettingsShortcutPill(text: "⌃⌥⌘.")
                                .help("Emergency revoke shortcut")
                        }
                    }
                }
                LabeledContent("Helper Verification") {
                    Text(verbatim: "Apple Team \(ControlXPCConstants.teamID)")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Protected Apps") {
                    Text("Claviger, Keychain, Passwords, SecurityAgent, Terminal shells")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func personalDataToggleRow(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        status: PersonalDataAuthorizationStatus,
        settingsURL: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            SettingsIconBadge(symbol: symbol, tint: tint, style: .row, dimmed: !isOn.wrappedValue)
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                HStack(spacing: PerglassesTokens.settingsRowTitleSpacing) {
                    Text(title)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                    SettingsStatusIndicator(
                        label: status.label,
                        tint: status.isGranted ? .green : (status.isBlocked ? .red : .secondary)
                    )
                }
                Text(subtitle)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            HStack(spacing: PerglassesTokens.settingsControlSpacing) {
                if status.isBlocked {
                    Button("Open Settings…") {
                        if let url = URL(string: settingsURL) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Enable \(title) search")
            }
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    @ViewBuilder
    private func browserToggleRow(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            SettingsIconBadge(symbol: symbol, tint: tint, style: .row, dimmed: !isOn.wrappedValue)
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text(title)
                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                Text(subtitle)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("Enable \(title)")
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    @ViewBuilder
    private func permissionRow(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        statusLabel: String,
        granted: Bool,
        settingsURL: String
    ) -> some View {
        HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
            SettingsIconBadge(symbol: symbol, tint: tint, style: .row)
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text(title)
                    .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                Text(subtitle)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                SettingsStatusIndicator(
                    label: statusLabel,
                    tint: granted ? .green : .orange
                )
                if !granted {
                    Button("Open Settings…") {
                        if let url = URL(string: settingsURL) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }
}

// MARK: - Folders & Code Pane

/// Consolidated Folders & Code pane combining document folders and code search repositories.
struct IndexingSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        VStack(spacing: 0) {
            Picker("Index Scope", selection: $state.indexingSegment) {
                Text("Document Folders").tag(0)
                Text("Code Search").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: PerglassesTokens.settingsSegmentMaxWidth)
            .padding(.horizontal, PerglassesTokens.settingsSegmentPaddingH)
            .padding(.top, PerglassesTokens.settingsSegmentPaddingTop)
            .padding(.bottom, PerglassesTokens.settingsSegmentPaddingBottom)

            if state.indexingSegment == 0 {
                FolderSettings(state: state)
            } else {
                CodeSettings(state: state)
            }
        }
    }
}

// MARK: - AI & Storage Pane

/// Consolidated AI & Storage pane combining AI Synthesis configuration and Local Index Storage.
struct AIStorageSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        VStack(spacing: 0) {
            Picker("AI & Storage", selection: $state.aiStorageSegment) {
                Text("AI Synthesis").tag(0)
                Text("Storage").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: PerglassesTokens.settingsSegmentMaxWidth)
            .padding(.horizontal, PerglassesTokens.settingsSegmentPaddingH)
            .padding(.top, PerglassesTokens.settingsSegmentPaddingTop)
            .padding(.bottom, PerglassesTokens.settingsSegmentPaddingBottom)

            if state.aiStorageSegment == 0 {
                SynthesisRecipesSettings(state: state)
            } else {
                StorageSettings(state: state)
            }
        }
    }
}

// MARK: - Quick Key Assignment Sheet

private enum QuickKeyEditTarget: Identifiable {
    case workflow(id: String, name: String, currentAlias: String)
    case shortcut(name: String, currentAlias: String)

    var id: String {
        switch self {
        case let .workflow(id, _, _): return "wf:\(id)"
        case let .shortcut(name, _): return "sc:\(name)"
        }
    }

    var title: String {
        switch self {
        case let .workflow(_, name, _): return name
        case let .shortcut(name, _): return name
        }
    }

    var kindLabel: String {
        switch self {
        case .workflow: return "Workflow"
        case .shortcut: return "Apple Shortcut"
        }
    }

    var currentAlias: String {
        switch self {
        case let .workflow(_, _, alias): return alias
        case let .shortcut(_, alias): return alias
        }
    }
}

private struct QuickKeyEditorSheet: View {
    let target: QuickKeyEditTarget
    let onSave: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var aliasInput: String
    @State private var errorMessage: String?

    init(target: QuickKeyEditTarget, onSave: @escaping (String) -> String?) {
        self.target = target
        self.onSave = onSave
        _aliasInput = State(initialValue: target.currentAlias)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                Text("Quick Key for \(target.title)")
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text("Type this 2–4 letter code in Quick Search (with optional trailing input) to rank this \(target.kindLabel.lowercased()) #1.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField(
                    "Quick Key",
                    text: $aliasInput,
                    prompt: Text(verbatim: "e.g. em, nr, sm")
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            }
            .formStyle(.grouped)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                if !target.currentAlias.isEmpty {
                    Button("Clear Quick Key", role: .destructive) {
                        if let err = onSave("") {
                            errorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.quickKeyEditorMinWidth,
            idealWidth: PerglassesTokens.quickKeyEditorIdealWidth,
            minHeight: PerglassesTokens.quickKeyEditorMinHeight,
            idealHeight: PerglassesTokens.quickKeyEditorIdealHeight
        )
    }

    private func submit() {
        if let err = onSave(aliasInput) {
            errorMessage = err
        } else {
            dismiss()
        }
    }
}
