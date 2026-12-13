import AppKit
import PerglassesLauncher
import SwiftUI

/// Ephemeral System-2 Synthesis card (`⌘↵` or `? ` prefix in `SearchPanelView`).
/// Displays live Context-by-Reference pills, typed `RecipeIR` Dry-Run preview, Run Once (`↩`),
/// and inline `⌘P` Promote to Reflex — ZERO chat history persisted.
struct SynthesisCardView: View {
    @Bindable var controller: SearchPanelController

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.synthesisSpacing) {
            contextPillsBar

            if controller.isSynthesizing {
                HStack(spacing: PerglassesTokens.panelHeaderSpacing) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("Compiling intent into a typed Recipe…"))
                        .font(.system(size: PerglassesTokens.fontBody))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if let result = controller.synthesisResult {
                dryRunPreview(result)
            } else {
                VStack(alignment: .leading, spacing: PerglassesTokens.synthesisCompactSpacing) {
                    Text(L10n.tr("Ephemeral System-2 Synthesis"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Describe what you want in plain English (e.g. “uppercase selection”, “snap left half”, “move file to ~/Desktop”), then press ↩ to run once or ⌘P to promote into a 0-token Reflex."))
                        .font(.system(size: PerglassesTokens.fontBody))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(PerglassesTokens.synthesisPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var contextPillsBar: some View {
        HStack(spacing: PerglassesTokens.synthesisCompactSpacing) {
            Image(systemName: "sparkles")
                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(L10n.tr("Context:"))
                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                .foregroundStyle(.secondary)
            if controller.capturedContext.pillSummaries.isEmpty {
                Text(L10n.tr("None"))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(controller.capturedContext.pillSummaries, id: \.self) { pill in
                    let isConcealed = pill.contains("Concealed")
                    Text(pill)
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                        .foregroundStyle(isConcealed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .padding(.horizontal, PerglassesTokens.synthesisPillHorizontalPadding)
                        .padding(.vertical, PerglassesTokens.synthesisPillVerticalPadding)
                        .background(
                            Capsule().fill(Color.primary.opacity(
                                isConcealed
                                    ? PerglassesTokens.synthesisConcealedOpacity
                                    : PerglassesTokens.synthesisPillFillOpacity
                            ))
                        )
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func dryRunPreview(_ result: SynthesisResult) -> some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.synthesisSpacing) {
            HStack(spacing: PerglassesTokens.synthesisCompactSpacing) {
                Text(result.recipe.name)
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    .lineLimit(1)
                tierBadge(result.dryRunPlan.effectiveTier)
                if result.recipe.usesAI {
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
                Spacer(minLength: 0)
                if let note = result.note {
                    Text(note)
                        .font(.system(size: PerglassesTokens.fontMicro))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: PerglassesTokens.synthesisCompactSpacing) {
                    ForEach(result.dryRunPlan.steps) { step in
                        HStack(alignment: .top, spacing: PerglassesTokens.panelRowSpacing) {
                            Text("\(step.id + 1)")
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(
                                    width: PerglassesTokens.synthesisStepIndexSide,
                                    height: PerglassesTokens.synthesisStepIndexSide
                                )
                                .background(Circle().fill(Color.primary.opacity(PerglassesTokens.synthesisPillFillOpacity)))
                            VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                                Text(step.title)
                                    .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                                if !step.detail.isEmpty {
                                    Text(step.detail)
                                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                            if step.isUndoable {
                                Text(L10n.tr("Undoable"))
                                    .font(.system(size: PerglassesTokens.fontMicro))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(PerglassesTokens.synthesisStepCardPadding)
                        .background(
                            RoundedRectangle(cornerRadius: PerglassesTokens.synthesisStepCardCornerRadius, style: .continuous)
                                .fill(Color.primary.opacity(PerglassesTokens.synthesisStepCardFillOpacity))
                        )
                    }

                    if !result.dryRunPlan.warnings.isEmpty {
                        ForEach(result.dryRunPlan.warnings, id: \.self) { warn in
                            Label(warn, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            if controller.showingPromoteStrip {
                promoteStrip(result)
            }

            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                Button(L10n.tr("Run Once (↩)")) {
                    controller.runSynthesizedRecipeOnce()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button(controller.showingPromoteStrip ? L10n.tr("Save & Pin Reflex (⌘P)") : L10n.tr("Promote to Reflex (⌘P)")) {
                    if controller.showingPromoteStrip {
                        controller.commitPromoteSynthesizedRecipe()
                    } else {
                        controller.beginPromoteSynthesizedRecipe()
                    }
                }
                .controlSize(.small)

                if controller.showingPromoteStrip {
                    Button(L10n.tr("Cancel")) {
                        controller.showingPromoteStrip = false
                    }
                    .controlSize(.small)
                }

                Spacer(minLength: 0)
                Text(verbatim: "SHA-256: \(String(result.recipe.canonicalDigest().prefix(12)))…")
                    .font(.system(size: PerglassesTokens.fontMicro, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .ltrPinned()
            }
        }
    }

    private func promoteStrip(_ result: SynthesisResult) -> some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.synthesisCompactSpacing) {
            Text(L10n.fmt("Promote to 0-Token Reflex (pins SHA-256 to recipes/%@.json)", L10n.ltr(result.recipe.id)))
                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                TextField(L10n.tr("Reflex Name"), text: $controller.promoteName)
                    .textFieldStyle(.roundedBorder)
                TextField(L10n.tr("Keyword (optional)"), text: $controller.promoteKeyword)
                    .textFieldStyle(.roundedBorder)
                ShortcutRecorder(
                    combo: controller.promoteHotkeySpec.flatMap(KeyCombo.init),
                    apply: { combo in
                        if let err = controller.validatePromoteHotkey(combo) { return err }
                        controller.promoteHotkeySpec = combo.spec
                        return nil
                    },
                    listening: { controller.setHotkeyRecording($0) },
                    onClear: { controller.promoteHotkeySpec = nil },
                    alignment: .trailing
                )
            }
        }
        .padding(PerglassesTokens.synthesisPromoteBarPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.synthesisPromoteBarCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(PerglassesTokens.synthesisPromoteBarFillOpacity))
        )
    }

    private func tierBadge(_ tier: CapabilityTier) -> some View {
        let color: Color = switch tier {
        case .t0ReadOnly: .green
        case .t1ReversibleLocal: .blue
        case .t2DestructiveOrExternal: .orange
        case .t3InteractiveOSUI: .red
        }
        return Text(tier.localizedBadgeTitle)
            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, PerglassesTokens.synthesisPillHorizontalPadding)
            .padding(.vertical, PerglassesTokens.synthesisPillVerticalPadding)
            .background(
                Capsule().fill(color.opacity(PerglassesTokens.synthesisAIBadgeOpacity))
            )
    }
}

/// 3-Second Adaptive Recipe Import sheet (`.perglasses.md` / `.json`) with local path/app/hotkey rebinding diff.
struct AdaptiveRecipeImportSheet: View {
    let existingHotkeys: Set<String>
    let existingRecipeIDs: Set<String>
    let installedApps: [AppItem]
    let onApproveAndPin: (RecipeIR) -> String?
    @Environment(\.dismiss) private var dismiss

    @State private var rawInput: String
    @State private var diff: AdaptationDiff?
    @State private var parseError: String?

    init(
        initialText: String = "",
        existingHotkeys: Set<String>,
        existingRecipeIDs: Set<String> = [],
        installedApps: [AppItem],
        onApproveAndPin: @escaping (RecipeIR) -> String?
    ) {
        _rawInput = State(initialValue: initialText)
        self.existingHotkeys = existingHotkeys
        self.existingRecipeIDs = existingRecipeIDs
        self.installedApps = installedApps
        self.onApproveAndPin = onApproveAndPin
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.synthesisSpacing) {
            HStack {
                Text(L10n.tr("Adaptive Recipe Import (.perglasses.md / .json)"))
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Spacer()
                Button(L10n.tr("Paste Clipboard")) {
                    let pb = NSPasteboard.general
                    let types = (pb.types ?? []).map(\.rawValue)
                    let front = NSWorkspace.shared.frontmostApplication
                    if ClipboardPrivacyFilter.shouldBlock(
                        pasteboardTypes: types,
                        frontmostBundleID: front?.bundleIdentifier,
                        frontmostAppName: front?.localizedName
                    ) {
                        parseError = L10n.tr("Clipboard is concealed/protected and cannot be pasted.")
                        return
                    }
                    if let str = pb.string(forType: .string) {
                        rawInput = str
                        recomputeDiff()
                    }
                }
                .controlSize(.small)
                Button(L10n.tr("Choose File…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url,
                       let text = try? String(contentsOf: url, encoding: .utf8) {
                        rawInput = text
                        recomputeDiff()
                    }
                }
                .controlSize(.small)
            }

            TextEditor(text: $rawInput)
                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                .frame(minHeight: PerglassesTokens.synthesisImportEditorHeight)
                .ltrPinned()
                .onChange(of: rawInput) { _, _ in recomputeDiff() }

            if let parseError {
                Label(parseError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            } else if let diff {
                VStack(alignment: .leading, spacing: PerglassesTokens.synthesisCompactSpacing) {
                    HStack {
                        Text(diff.adaptedRecipe.name)
                            .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                        Spacer()
                        Text(diff.capabilityTier.localizedBadgeTitle)
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    if diff.changes.isEmpty {
                        Text(L10n.tr("Ready for this Mac — zero path, app, or hotkey conflicts."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: PerglassesTokens.synthesisCompactSpacing) {
                                ForEach(diff.changes) { change in
                                    VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                                        Text(change.field)
                                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                        Text(verbatim: "\(change.originalValue) → \(change.adaptedValue)")
                                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                            .ltrPinned()
                                    }
                                    .padding(PerglassesTokens.synthesisStepCardPadding)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.synthesisStepCardCornerRadius, style: .continuous)
                                            .fill(Color.primary.opacity(PerglassesTokens.synthesisStepCardFillOpacity))
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    ForEach(diff.warnings, id: \.self) { warn in
                        Label(warn, systemImage: "shield.lefthalf.filled")
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.orange)
                    }
                }
            }

            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Approve & Pin SHA-256")) {
                    guard let diff else { return }
                    if let err = onApproveAndPin(diff.adaptedRecipe.pinningApproval()) {
                        parseError = err
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(diff == nil)
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.synthesisImportMinWidth,
            idealWidth: PerglassesTokens.synthesisImportIdealWidth,
            minHeight: PerglassesTokens.synthesisImportMinHeight,
            idealHeight: PerglassesTokens.synthesisImportIdealHeight
        )
        .onAppear { recomputeDiff() }
    }

    private func recomputeDiff() {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            diff = nil
            parseError = nil
            return
        }
        do {
            diff = try RecipePortability.adaptForThisMac(
                trimmed,
                existingHotkeys: existingHotkeys,
                installedApps: installedApps,
                existingRecipeIDs: existingRecipeIDs
            )
            parseError = nil
        } catch {
            diff = nil
            parseError = error.localizedDescription
        }
    }
}
