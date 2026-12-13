import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import SwiftUI

/// Centerpiece pane for Perglasses' Microkernel: Voice/Text → `.pgflow` builder, 3 toggleable Plugin Packs,
/// personal `workflows/*.pgflow` library, and Sync Folder.
struct PluginsWorkflowsSettings: View {
    @Bindable var state: SettingsState
    @State private var promptText = ""
    @State private var draftFlow: PGFlowDocument?
    @State private var draftPlan: RecipeDryRunPlan?
    @State private var draftHotkey: String?
    @State private var draftStatus: String?
    @State private var configuringPack: PluginPackID?
    @State private var showingImportRecipe = false

    private var voice: VoiceInputService { state.app.launcher.voiceInput }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsRowSpacing) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        TextField(
                            "Speak or type a new workflow…",
                            text: $promptText,
                            prompt: Text("e.g. Option Command 7 pastes alice@example.com")
                        )
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { synthesizeDraft() }

                        Button {
                            voice.toggle { text, isFinal in
                                promptText = text
                                if isFinal { synthesizeDraft() }
                            }
                        } label: {
                            Image(systemName: voice.isListening ? "waveform.circle.fill" : "mic.fill")
                                .foregroundStyle(voice.isListening ? Color.red : Color.accentColor)
                        }
                        .buttonStyle(.bordered)
                        .help(voice.isListening ? "Stop dictation" : "Dictate workflow on-device")
                        .accessibilityLabel(voice.isListening ? "Stop dictation" : "Dictate workflow")

                        Button("Create .pgflow") {
                            synthesizeDraft()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Picker("Dictation Language", selection: Binding(
                            get: { voice.localeChoice },
                            set: { voice.localeChoice = $0 }
                        )) {
                            ForEach(VoiceDictationLocale.allCases) { loc in
                                Text(loc.title).tag(loc)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .controlSize(.small)

                        if let note = voice.statusNote ?? draftStatus {
                            Text(note)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }

                    if let draft = draftFlow, let plan = draftPlan {
                        draftPreviewCard(draft, plan: plan)
                    }
                }
            } header: {
                Text("Talk Once → Live Forever (Voice or Text to .pgflow)")
            }

            Section("Bundled Plugin Packs") {
                ForEach(PluginPackID.allCases) { pack in
                    HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                        Image(systemName: pack.symbol)
                            .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            Text(pack.title)
                                .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                            Text(pack.subtitle)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        Button("Configure…") {
                            configuringPack = pack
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
            }

            Section {
                if state.workflows.isEmpty {
                    Text("No personal .pgflow workflows yet. Speak or type one above, or import a shared .pgflow file.")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.workflows) { flow in
                        HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                            Toggle("", isOn: Binding(
                                get: { flow.enabled },
                                set: { enabled in
                                    try? state.app.launcher.pluginStore.setWorkflowEnabled(id: flow.id, enabled: enabled)
                                    state.workflows = state.app.launcher.pluginStore.workflows
                                    state.app.reloadDynamicHotkeys()
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            Image(systemName: flow.usesAI ? "sparkles" : "bolt.fill")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(flow.usesAI ? Color.purple : Color.accentColor)
                                .frame(width: PerglassesTokens.launcherSettingsRowIconWidth)
                            VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                                HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                                    Text(flow.name)
                                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                    Text(flow.computedTier.badgeTitle)
                                        .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(workflowSubtitle(flow))
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                            if let hk = flow.trigger.hotkey, let combo = KeyCombo(hk) {
                                Text(combo.display)
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                                    .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                                    .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                                    )
                            }
                            Button("Reveal") {
                                if let url = state.app.launcher.pluginStore.fileURL(forID: flow.id) {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                            .controlSize(.small)
                            Button {
                                try? state.app.launcher.pluginStore.delete(id: flow.id)
                                state.workflows = state.app.launcher.pluginStore.workflows
                                state.app.reloadDynamicHotkeys()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Delete .pgflow workflow")
                            .accessibilityLabel("Delete \(flow.name)")
                        }
                    }
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button {
                        importPGFlowFile()
                    } label: {
                        Label("Import .pgflow…", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        showingImportRecipe = true
                    } label: {
                        Label("Paste .perglasses.md…", systemImage: "doc.on.clipboard")
                    }
                    Spacer()
                }
            } header: {
                Text("Personal Workflows (workflows/*.pgflow)")
            }

            Section("Workflow Sync Folder") {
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
                                    draftStatus = err
                                } else {
                                    Task { await state.refresh() }
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $configuringPack) { pack in
            PackConfigModal(pack: pack, state: state)
        }
        .sheet(item: $state.pendingImportFlow) { flow in
            PGFlowReviewImportSheet(flow: flow) { approved in
                do {
                    try state.app.launcher.pluginStore.save(approved, pinTrust: true)
                    state.workflows = state.app.launcher.pluginStore.workflows
                    state.app.reloadDynamicHotkeys()
                    draftStatus = "Imported & pinned “\(approved.name)” (SHA-256 verified)."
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
                        draftStatus = "Imported & pinned “\(flow.name)” as .pgflow."
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func draftPreviewCard(_ draft: PGFlowDocument, plan: RecipeDryRunPlan) -> some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
            HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                Image(systemName: draft.usesAI ? "sparkles" : "bolt.fill")
                    .foregroundStyle(draft.usesAI ? Color.purple : Color.accentColor)
                Text(draft.name)
                    .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                Spacer(minLength: 0)
                Text(draft.computedTier.badgeTitle)
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                    .padding(.horizontal, PerglassesTokens.launcherSettingsBadgePaddingH)
                    .padding(.vertical, PerglassesTokens.launcherSettingsBadgePaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherSettingsBadgeCornerRadius, style: .continuous)
                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherSettingsBadgeOpacity))
                    )
            }

            ForEach(plan.steps) { step in
                HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                    Text("\(step.id + 1).")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text("\(step.title) — \(step.detail)")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .lineLimit(2)
                }
            }

            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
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

    private func workflowSubtitle(_ flow: PGFlowDocument) -> String {
        var parts: [String] = []
        if let kw = flow.trigger.keyword, !kw.isEmpty { parts.append("keyword: \(kw)") }
        parts.append("\(flow.steps.count) step\(flow.steps.count == 1 ? "" : "s")")
        if state.app.launcher.pluginStore.isTrusted(flow) {
            parts.append("SHA-256 Pinned")
        } else {
            parts.append("Unapproved")
        }
        return parts.joined(separator: " · ")
    }

    private func synthesizeDraft() {
        let cleaned = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        draftStatus = "Synthesizing .pgflow…"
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
            draftStatus = result.note ?? "Ready — review steps & click Save & Activate."
        }
    }

    private func saveDraftFlow() {
        guard var flow = draftFlow else { return }
        flow.trigger.hotkey = draftHotkey
        do {
            try state.app.launcher.pluginStore.save(flow, pinTrust: true)
            state.workflows = state.app.launcher.pluginStore.workflows
            state.app.reloadDynamicHotkeys()
            draftStatus = "Saved “\(flow.name)” to workflows/\(flow.slugFilename()) (SHA-256 pinned)."
            draftFlow = nil
            draftPlan = nil
            draftHotkey = nil
            promptText = ""
        } catch {
            draftStatus = "Could not save .pgflow: \(error.localizedDescription)"
        }
    }

    private func importPGFlowFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Select a .pgflow workflow file to review and pin locally."
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url),
           let doc = try? PGFlowDocument.decode(from: data) {
            state.pendingImportFlow = doc
        }
    }
}

/// Modal configuration wrapper for each of the 3 bundled Plugin Packs.
private struct PackConfigModal: View {
    let pack: PluginPackID
    @Bindable var state: SettingsState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(pack.title, systemImage: pack.symbol)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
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
            minWidth: PerglassesTokens.settingsWindowMinWidth,
            minHeight: PerglassesTokens.settingsWindowMinHeight
        )
    }
}

/// Dedicated Web & Fallback Searches configuration view for the `web-search` Plugin Pack.
struct WebSearchesConfigView: View {
    @Bindable var state: SettingsState
    @State private var showingNewWebSearch = false
    @State private var editingWebSearch: WebSearchTemplate?

    var body: some View {
        Form {
            Section {
                Text("Quick Search shortcuts: ⌃↩ Search Google · ⌥↩ Ask Google AI Mode · ⌘↩ AI Reflex Synthesis.")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)

                ForEach(state.webSearches) { template in
                    HStack(spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                        Toggle("", isOn: Binding(
                            get: { template.isFallback },
                            set: { enabled in toggleFallback(template, isFallback: enabled) }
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
                            deleteTemplate(template)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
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

/// Review & local-trust approval sheet for imported `.pgflow` files (double-clicked or chosen from Finder).
private struct PGFlowReviewImportSheet: View {
    let flow: PGFlowDocument
    let onApprove: (PGFlowDocument) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text("Review & Pin .pgflow Workflow")
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                LabeledContent("Name") { Text(flow.name) }
                LabeledContent("Risk Tier") { Text(flow.computedTier.badgeTitle) }
                if let hk = flow.trigger.hotkey {
                    LabeledContent("Hotkey") { Text(KeyCombo(hk)?.display ?? hk) }
                }
                if let kw = flow.trigger.keyword {
                    LabeledContent("Keyword") { Text(kw) }
                }
                LabeledContent("SHA-256 Digest") {
                    Text(String(flow.canonicalDigest().prefix(16)) + "…")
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
                Button("Approve & Pin Locally") {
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

/// Consolidated **Permissions & Trust** pane: Accessibility, Microphone, Speech Recognition, Local Trust, and OS Control Broker.
struct PermissionsTrustSettings: View {
    @Bindable var state: SettingsState

    var body: some View {
        Form {
            Section("System Permissions") {
                LabeledContent("Accessibility (Auto-Paste & Window Tiling)") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        let trusted = state.app.launcher.autoPaste.isAccessibilityTrusted
                        Text(trusted ? "Granted" : "Not Granted")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(trusted ? Color.green : Color.orange)
                        if !trusted {
                            Button("Open Settings…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                LabeledContent("Microphone (Voice-to-Workflow)") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(VoiceInputService.microphoneStatusLabel)
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(VoiceInputService.microphoneGranted ? Color.green : Color.secondary)
                        if !VoiceInputService.microphoneGranted {
                            Button("Open Settings…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                LabeledContent("Speech Recognition (On-Device Dictation)") {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(VoiceInputService.speechStatusLabel)
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(VoiceInputService.speechGranted ? Color.green : Color.secondary)
                        if !VoiceInputService.speechGranted {
                            Button("Open Settings…") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("Local Cryptographic Trust (.local-trust · 0600)") {
                let trustedCount = state.workflows.filter { state.app.launcher.pluginStore.isTrusted($0) }.count
                LabeledContent("Pinned .pgflow Workflows") {
                    Text("\(trustedCount) / \(state.workflows.count) SHA-256 verified")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("MCP Isolation Boundary") {
                    Text("Human-only gestures · zero MCP access to workflows or clipboard")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            }

            Section("OS Control Broker") {
                let control = state.app.control
                LabeledContent("Active Grant") {
                    if let grant = control.activeGrant {
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            Text("\(grant.appName) (\(grant.mode == .interactive ? "Interactive" : "Safe"))")
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                .foregroundStyle(.orange)
                            Button("Revoke") { control.revokeAll(reason: "settings_revoke") }
                                .controlSize(.small)
                        }
                    } else {
                        Text("None (Kill-Switch: ⌃⌥⌘.)")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("XPC Code-Signing Pin") {
                    Text("Team \(ControlXPCConstants.teamID) (bidirectional)")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Hard Denylist") {
                    Text("Claviger, Keychain, Passwords, SecurityAgent, Shells, Perglasses PID")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Consolidated **Folders & Code** pane combining document folders and code search repositories.
struct IndexingSettings: View {
    @Bindable var state: SettingsState
    @State private var segment = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Index Scope", selection: $segment) {
                Text("Document Folders").tag(0)
                Text("Code Search").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(PerglassesTokens.launcherEditorPadding)

            if segment == 0 {
                FolderSettings(state: state)
            } else {
                CodeSettings(state: state)
            }
        }
    }
}

/// Consolidated **AI & Storage** pane combining AI Synthesis backend config and Local Index Storage.
struct AIStorageSettings: View {
    @Bindable var state: SettingsState
    @State private var segment = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("AI & Storage", selection: $segment) {
                Text("AI Synthesis").tag(0)
                Text("Index Storage").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(PerglassesTokens.launcherEditorPadding)

            if segment == 0 {
                SynthesisRecipesSettings(state: state)
            } else {
                StorageSettings(state: state)
            }
        }
    }
}
