import PerglassesControl
import PerglassesCore
import PerglassesLauncher
import SwiftUI

/// Native macOS 26/27 Sovereign Visor & Pending Proposals sections embedded inside Permissions & Trust Settings.
///
/// Enforces the Sovereign ABI boundary:
/// - Sidecars (Gravitas/Legiod/Mochie) render read-only `perglasses visor --json` snapshots.
/// - ALL Approve / Pin / Promote (`⌘P`) / Revoke All (`⌃⌥⌘.`) authority remains strictly native here.
/// - Zero raw hex colors and zero magic numbers outside `PerglassesTokens`.
struct SovereignVisorSections: View {
    @Bindable var state: SettingsState
    @State private var expandedProposalID: String?
    @State private var previewPlans: [String: RecipeDryRunPlan] = [:]
    @State private var compiledRecipes: [String: RecipeIR] = [:]
    @State private var proposalFeedback: String?

    private var control: ControlClient { state.app.control }

    var body: some View {
        let machinePrefix = String(ConstitutionEpoch.localMachineID().prefix(12))
        let ledgerPrefix = String(control.grantLedgerHash.prefix(8))
        let reflexPrefix = String((state.app.launcher.recipeStore.trustStore?.reflexDigest() ?? ConstitutionEpoch.sha256Hex("")).prefix(8))

        Section {
            LabeledContent(L10n.tr("Host Epoch")) {
                Text(verbatim: "\(machinePrefix) · L:\(ledgerPrefix) · R:\(reflexPrefix)")
                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .ltrPinned()
            }

            if control.activeGrants.isEmpty {
                LabeledContent(L10n.tr("Active Agent Leases")) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        Text(L10n.tr("None"))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        SettingsShortcutPill(text: "⌃⌥⌘.")
                            .help(L10n.tr("Emergency revoke shortcut"))
                    }
                }
            } else {
                ForEach(control.activeGrants, id: \.grantID) { lease in
                    HStack(alignment: .center, spacing: PerglassesTokens.settingsRowSpacing) {
                        SettingsIconBadge(
                            symbol: lease.mode == .interactive ? "hand.tap.fill" : "shield.lefthalf.filled",
                            tint: lease.mode == .interactive ? .orange : .blue,
                            style: .row
                        )
                        VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                            Text(verbatim: "\(lease.principalID) · \(lease.appName)")
                                .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                                .lineLimit(1)
                            Text(verbatim: "\(lease.bundleID) · \(lease.tierCeiling.label) · \(lease.maxOpsPerMinute)/m")
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .ltrPinned()
                        }
                        Spacer(minLength: PerglassesTokens.settingsTrailingSpacerMin)
                        SettingsStatusIndicator(
                            label: lease.pausedReason != nil ? L10n.tr("Paused") : (lease.mode == .interactive ? L10n.tr("Interactive") : L10n.tr("Safe")),
                            tint: lease.pausedReason != nil ? .orange : .green
                        )
                    }
                    .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
                }

                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Text(L10n.tr("Revoke all active agent leases immediately"))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    SettingsShortcutPill(text: "⌃⌥⌘.")
                    Button(L10n.tr("Revoke All"), role: .destructive) {
                        control.revokeAll(reason: "visor_revoke_all")
                    }
                    .controlSize(.small)
                }
            }

            if !control.auditEntries.isEmpty {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                    Text(L10n.tr("Recent Flight Recorder Receipts"))
                        .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(control.auditEntries.prefix(3)) { entry in
                        HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                            SettingsStatusIndicator(
                                label: entry.outcome,
                                tint: entry.outcome == "ok" ? .green : (entry.outcome == "paused" ? .orange : .red)
                            )
                            Text(verbatim: entry.operation)
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .ltrPinned()
                            Spacer(minLength: 0)
                            if let principal = entry.principalID ?? entry.bundleID {
                                Text(verbatim: principal)
                                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .ltrPinned()
                            }
                        }
                    }
                }
                .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
            }
        } header: {
            Text(L10n.tr("Sovereign Visor"))
        } footer: {
            Text(L10n.tr("External sidecars inspect this state read-only via perglasses visor --json. All approvals and revocations stay bound to Perglasses."))
                .font(.system(size: PerglassesTokens.fontCaption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        Section {
            if let feedback = proposalFeedback {
                Label(feedback, systemImage: "checkmark.seal.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            }

            if control.pendingProposals.isEmpty {
                Text(L10n.tr("No staged proposals from external agents."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(control.pendingProposals) { proposal in
                    proposalRow(proposal)
                }
            }
        } header: {
            Text(L10n.tr("Pending Agent Proposals"))
        } footer: {
            Text(L10n.tr("Proposals are untrusted until you inspect their dry-run plan and approve with SHA-256 pinning."))
                .font(.system(size: PerglassesTokens.fontCaption))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func proposalRow(_ proposal: StagedProposal) -> some View {
        let isExpanded = expandedProposalID == proposal.id
        VStack(alignment: .leading, spacing: PerglassesTokens.settingsControlSpacing) {
            HStack(alignment: .top, spacing: PerglassesTokens.settingsRowSpacing) {
                SettingsIconBadge(symbol: "doc.badge.gearshape", tint: .indigo, style: .row)
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                    Text(verbatim: proposal.title)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                        .lineLimit(2)
                    Text(verbatim: "\(proposal.principalID) · \(proposal.steps.count) step(s) · \(String(proposal.proposalDigest.prefix(10)))")
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .ltrPinned()
                    if !proposal.rationale.isEmpty {
                        Text(verbatim: proposal.rationale)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                Spacer(minLength: 0)
                Button(isExpanded ? L10n.tr("Hide Preview") : L10n.tr("Preview")) {
                    togglePreview(for: proposal)
                }
                .controlSize(.small)
                .fixedSize()

                Button(L10n.tr("Reject"), role: .destructive) {
                    control.markProposalStatus(id: proposal.id, status: .rejected)
                    proposalFeedback = L10n.fmt("Rejected proposal \"%@\"", proposal.title)
                }
                .controlSize(.small)
                .fixedSize()

                Button(L10n.tr("Approve & Pin")) {
                    approveAndPromote(proposal)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(previewPlans[proposal.proposalDigest] == nil)
                .keyboardShortcut("p", modifiers: .command)
            }

            if isExpanded, let plan = previewPlans[proposal.proposalDigest] {
                VStack(alignment: .leading, spacing: PerglassesTokens.settingsLeadingTextSpacing) {
                    HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                        SettingsStatusIndicator(
                            label: plan.effectiveTier.badgeTitle,
                            tint: plan.effectiveTier <= .t1ReversibleLocal ? .green : .orange
                        )
                        if plan.undoableStepsCount > 0 {
                            Text(L10n.tr("T1 Undoable"))
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(plan.steps) { step in
                        Text(verbatim: "• \(step.title): \(step.detail)")
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .ltrPinned()
                    }
                }
                .padding(PerglassesTokens.settingsControlSpacing)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.settingsRowBadgeCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.settingsShortcutPillFillOpacity))
                )
            }
        }
        .padding(.vertical, PerglassesTokens.settingsRowVerticalPadding)
    }

    private func togglePreview(for proposal: StagedProposal) {
        if expandedProposalID == proposal.id {
            expandedProposalID = nil
            return
        }
        expandedProposalID = proposal.id
        guard let data = try? JSONEncoder().encode(proposal),
              let compiled = try? RecipeProposalCompiler.compile(fromJSON: data) else {
            proposalFeedback = L10n.tr("Proposal failed safety validation and cannot be previewed.")
            return
        }
        let digestKey = proposal.proposalDigest
        compiledRecipes[digestKey] = compiled
        Task {
            let plan = await state.app.launcher.recipeExecutor.dryRun(
                recipe: compiled,
                context: ContextPacket()
            )
            await MainActor.run {
                previewPlans[digestKey] = plan
            }
        }
    }

    private func approveAndPromote(_ proposal: StagedProposal) {
        let digestKey = proposal.proposalDigest
        guard previewPlans[digestKey] != nil, let compiled = compiledRecipes[digestKey] else {
            togglePreview(for: proposal)
            return
        }
        do {
            let pinned = compiled.pinningApproval()
            try state.app.launcher.recipeStore.save(pinned)
            control.markProposalStatus(id: proposal.id, status: .promoted)
            state.app.reloadDynamicHotkeys()
            proposalFeedback = L10n.fmt("Approved & pinned \"%@\" locally (SHA-256)", proposal.title)
        } catch {
            proposalFeedback = error.localizedDescription
        }
    }
}
