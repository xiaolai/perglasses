import AppKit
import PerglassesCore
import SwiftUI

enum GuidedPermissionsPresentationMode: Equatable, Sendable {
    case embeddedOnboarding
    case settingsSheet
}

struct GuidedPermissionsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var coordinator: GuidedPermissionsCoordinator
    private let mode: GuidedPermissionsPresentationMode
    private let demoActiveSlot: PerglassesPermissionID?
    private let onComplete: () -> Void

    init(
        permissionCenter: PerglassesPermissionCenter,
        mode: GuidedPermissionsPresentationMode = .settingsSheet,
        demoActiveSlot: PerglassesPermissionID? = nil,
        onComplete: @escaping () -> Void = {}
    ) {
        self._coordinator = State(initialValue: GuidedPermissionsCoordinator(permissionCenter: permissionCenter))
        self.mode = mode
        self.demoActiveSlot = demoActiveSlot
        self.onComplete = onComplete
    }

    private var headerSubtitle: String {
        switch mode {
        case .embeddedOnboarding:
            return L10n.tr("Allow permissions so Perglasses can auto-paste, snap windows, and index protected folders. Everything stays on this Mac.")
        case .settingsSheet:
            return L10n.tr("Grant or review macOS permissions. Drag-and-drop assistance opens automatically alongside System Settings.")
        }
    }

    private var primaryActionTitle: String {
        if mode == .settingsSheet && coordinator.allRecommendedGranted {
            return L10n.tr("Done")
        }
        return L10n.tr("Continue")
    }

    private var footerStatusCaption: String {
        if coordinator.allRecommendedGranted {
            return L10n.tr("All recommended permissions granted")
        }
        return L10n.fmt(
            "%lld of %lld recommended granted",
            coordinator.recommendedGrantedCount,
            coordinator.recommendedPermissions.count
        )
    }

    var body: some View {
        Group {
            switch mode {
            case .embeddedOnboarding:
                embeddedBody
            case .settingsSheet:
                sheetBody
            }
        }
        .task {
            await coordinator.start(demoActiveSlot: demoActiveSlot, reduceMotion: reduceMotion)
        }
        .onChange(of: reduceMotion) { _, newValue in
            coordinator.updateReduceMotion(newValue)
        }
        .onDisappear {
            coordinator.stop()
        }
    }

    // MARK: - Embedded Onboarding Body

    private var embeddedBody: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.permissionsEmbeddedSpacing) {
            StepTitle(
                title: L10n.tr("Perglasses works with macOS"),
                subtitle: headerSubtitle
            )

            ScrollView {
                sectionsContent
                    .padding(.vertical, PerglassesTokens.dragRowTextSpacing)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Modal Sheet Body (Settings → Guided Setup)

    private var sheetBody: some View {
        VStack(spacing: 0) {
            headerBlock
                .padding(.top, PerglassesTokens.permissionsHeaderTopPadding)
                .padding(.horizontal, PerglassesTokens.permissionsHeaderHorizontalPadding)
                .padding(.bottom, PerglassesTokens.permissionsHeaderBottomPadding)

            ScrollView {
                sectionsContent
                    .padding(.horizontal, PerglassesTokens.permissionsContentInset)
                    .padding(.vertical, PerglassesTokens.permissionsBadgePaddingV)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()

            footerBar
                .padding(.horizontal, PerglassesTokens.permissionsContentInset)
                .padding(.vertical, PerglassesTokens.permissionsFooterPaddingV)
        }
        .frame(
            minWidth: PerglassesTokens.permissionsSheetWidth,
            idealWidth: PerglassesTokens.permissionsSheetWidth,
            maxWidth: PerglassesTokens.permissionsSheetWidth,
            minHeight: PerglassesTokens.permissionsSheetMinHeight,
            idealHeight: PerglassesTokens.permissionsSheetIdealHeight
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sectionsContent: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.permissionsSectionSpacing) {
            if let errorMessage = coordinator.statusErrorMessage, !errorMessage.isEmpty {
                errorBanner(errorMessage)
            }

            permissionSection(
                title: L10n.tr(PerglassesPermissionTier.recommended.sectionTitle),
                permissions: coordinator.recommendedPermissions
            )

            permissionSection(
                title: L10n.tr(PerglassesPermissionTier.optionalFeatures.sectionTitle),
                permissions: coordinator.optionalFeaturePermissions
            )
        }
    }

    // MARK: - Header

    private var headerBlock: some View {
        VStack(spacing: PerglassesTokens.permissionsHeaderSpacing) {
            Image(nsImage: Self.systemSettingsIcon())
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(
                    width: PerglassesTokens.permissionsHeaderIconSize,
                    height: PerglassesTokens.permissionsHeaderIconSize
                )
                .accessibilityHidden(true)

            Text(L10n.tr("Perglasses works with macOS"))
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)

            Text(headerSubtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private static func systemSettingsIcon() -> NSImage {
        let settingsPath = "/System/Applications/System Settings.app"
        if FileManager.default.fileExists(atPath: settingsPath) {
            return NSWorkspace.shared.icon(forFile: settingsPath)
        }
        return NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "System Settings")
            ?? NSImage()
    }

    // MARK: - Sections & Cards

    private func permissionSection(
        title: String,
        permissions: [PerglassesPermissionID]
    ) -> some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.permissionsCardListSpacing) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, PerglassesTokens.dragRowTextSpacing)

            VStack(spacing: PerglassesTokens.permissionsCardListSpacing) {
                ForEach(permissions) { permission in
                    permissionCard(for: permission)
                }
            }
        }
    }

    @ViewBuilder
    private func permissionCard(for permission: PerglassesPermissionID) -> some View {
        let state = coordinator.slotState(for: permission)
        let hasOtherActiveSlot = (coordinator.activeSlot != nil && coordinator.activeSlot != permission)

        Group {
            switch state {
            case .awaitingSystemSettings:
                awaitingSystemSettingsCard(for: permission)
            case .idle:
                standardPermissionCard(
                    for: permission,
                    dimmed: hasOtherActiveSlot,
                    trailing: {
                        allowButton(for: permission, disabled: hasOtherActiveSlot)
                    }
                )
            case .needsRestart(let reason):
                needsRestartCard(for: permission, reason: reason)
            case .granted:
                standardPermissionCard(
                    for: permission,
                    dimmed: false,
                    trailing: {
                        grantedBadge
                    }
                )
            }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: PerglassesTokens.permissionCardMorphDuration),
            value: state
        )
    }

    private func standardPermissionCard<Trailing: View>(
        for permission: PerglassesPermissionID,
        dimmed: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: PerglassesTokens.permissionsCardCornerRadius, style: .continuous)
        return HStack(alignment: .center, spacing: PerglassesTokens.permissionsCardSpacing) {
            iconWell(symbolName: permission.symbolName)

            VStack(alignment: .leading, spacing: PerglassesTokens.permissionsCardTextSpacing) {
                Text(L10n.tr(permission.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(L10n.tr(permission.benefitCopy))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: PerglassesTokens.permissionsCardListSpacing)

            trailing()
        }
        .padding(.horizontal, PerglassesTokens.permissionsCardPaddingH)
        .padding(.vertical, PerglassesTokens.permissionsCardPaddingV)
        .frame(minHeight: PerglassesTokens.permissionsCardMinHeight)
        .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(
            shape.strokeBorder(
                Color.primary.opacity(PerglassesTokens.permissionsCardBorderOpacity),
                lineWidth: PerglassesTokens.hairlineWidth
            )
        )
        .shadow(
            color: Color.primary.opacity(PerglassesTokens.permissionsCardShadowOpacity),
            radius: PerglassesTokens.permissionsCardShadowRadius,
            y: PerglassesTokens.permissionsCardShadowY
        )
        .opacity(dimmed ? PerglassesTokens.permissionsDimmedSiblingOpacity : 1)
    }

    private func awaitingSystemSettingsCard(for permission: PerglassesPermissionID) -> some View {
        let shape = RoundedRectangle(cornerRadius: PerglassesTokens.permissionsCardCornerRadius, style: .continuous)
        return VStack(spacing: PerglassesTokens.permissionsAwaitingSpacing) {
            Text(L10n.tr("COMPLETE IN SYSTEM SETTINGS"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(PerglassesTokens.permissionsAwaitingTracking)

            HStack(spacing: PerglassesTokens.permissionsAwaitingActionsSpacing) {
                Button(L10n.tr("Open Again")) {
                    coordinator.openSettingsAgain(permission)
                }
                .buttonStyle(.link)
                .font(.caption.weight(.medium))

                Button(L10n.tr("Cancel")) {
                    coordinator.cancelActive()
                }
                .buttonStyle(.link)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

                if coordinator.showsDelayedActionHint(for: permission) {
                    if permission == .accessibility && coordinator.permissionCenter.isBrokerAttributionMismatch {
                        Button {
                            Task { await coordinator.restartControlBroker() }
                        } label: {
                            if coordinator.isRestartingBroker {
                                HStack(spacing: PerglassesTokens.permissionsBadgePaddingV) {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text(L10n.tr("Restarting…"))
                                }
                            } else {
                                Text(L10n.tr("Restart Helper"))
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption.weight(.semibold))
                        .disabled(coordinator.isRestartingBroker)
                    } else if permission.requiresAppRelaunch {
                        Button(L10n.tr("Relaunch Perglasses")) {
                            coordinator.relaunchApp()
                        }
                        .buttonStyle(.link)
                        .font(.caption.weight(.semibold))
                    }
                }
            }
        }
        .padding(.horizontal, PerglassesTokens.permissionsCardPaddingH)
        .padding(.vertical, PerglassesTokens.permissionsCardPaddingH)
        .frame(maxWidth: .infinity, minHeight: PerglassesTokens.permissionsCardMinHeight)
        .overlay(
            shape.stroke(
                Color.secondary.opacity(PerglassesTokens.permissionsAwaitingBorderOpacity),
                style: StrokeStyle(
                    lineWidth: PerglassesTokens.hairlineWidth,
                    dash: [PerglassesTokens.permissionsDashLength, PerglassesTokens.permissionsDashGap]
                )
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.fmt("%@: Complete in System Settings", L10n.tr(permission.title)))
    }

    private func needsRestartCard(
        for permission: PerglassesPermissionID,
        reason: PermissionRestartReason
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: PerglassesTokens.permissionsCardCornerRadius, style: .continuous)
        return HStack(alignment: .center, spacing: PerglassesTokens.permissionsCardSpacing) {
            iconWell(symbolName: permission.symbolName)

            VStack(alignment: .leading, spacing: PerglassesTokens.permissionsCardTextSpacing) {
                Text(L10n.tr(permission.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(L10n.tr(reason.guidanceCopy))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: PerglassesTokens.permissionsCardListSpacing)

            restartActionButton(for: reason)
        }
        .padding(.horizontal, PerglassesTokens.permissionsCardPaddingH)
        .padding(.vertical, PerglassesTokens.permissionsCardPaddingV)
        .frame(minHeight: PerglassesTokens.permissionsCardMinHeight)
        .background(shape.fill(Color.orange.opacity(PerglassesTokens.permissionsWarningFillOpacity)))
        .overlay(
            shape.strokeBorder(
                Color.orange.opacity(PerglassesTokens.permissionsWarningBorderOpacity),
                lineWidth: PerglassesTokens.hairlineWidth
            )
        )
    }

    private func iconWell(symbolName: String) -> some View {
        Image(systemName: symbolName)
            .font(.system(size: PerglassesTokens.permissionsCardIconGlyphSize, weight: .medium))
            .foregroundStyle(.primary)
            .frame(
                width: PerglassesTokens.permissionsCardIconWellSize,
                height: PerglassesTokens.permissionsCardIconWellSize
            )
            .background(
                RoundedRectangle(cornerRadius: PerglassesTokens.permissionsCardIconCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(PerglassesTokens.permissionsCardIconFillOpacity))
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func allowButton(for permission: PerglassesPermissionID, disabled: Bool) -> some View {
        Button(L10n.tr("Allow")) {
            Task { await coordinator.allow(permission) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(disabled)
    }

    @ViewBuilder
    private func restartActionButton(for reason: PermissionRestartReason) -> some View {
        let isBroker = (reason == .restartControlBrokerForAccessibility)
        let action: () -> Void = {
            if isBroker {
                Task { await coordinator.restartControlBroker() }
            } else {
                coordinator.relaunchApp()
            }
        }
        let label = Group {
            if isBroker && coordinator.isRestartingBroker {
                HStack(spacing: PerglassesTokens.permissionsBadgePaddingV) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(L10n.tr("Restarting…"))
                }
            } else {
                Text(L10n.tr(reason.actionButtonTitle))
            }
        }

        Button(action: action) { label }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(isBroker && coordinator.isRestartingBroker)
    }

    private var grantedBadge: some View {
        Label(L10n.tr("Granted"), systemImage: "checkmark.circle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, PerglassesTokens.permissionsBadgePaddingH)
            .padding(.vertical, PerglassesTokens.permissionsBadgePaddingV)
            .background(Color.green.opacity(PerglassesTokens.permissionsGrantedFillOpacity), in: Capsule())
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: PerglassesTokens.permissionsCardListSpacing) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(PerglassesTokens.permissionsCardListSpacing)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.permissionsCardIconCornerRadius, style: .continuous)
                .fill(Color.orange.opacity(PerglassesTokens.permissionsWarningFillOpacity))
        )
    }

    // MARK: - Footer

    private var footerBar: some View {
        AdaptiveGlassContainer(spacing: PerglassesTokens.permissionsFooterSpacing) {
            HStack(spacing: PerglassesTokens.permissionsFooterSpacing) {
                footerBackButton

                Text(footerStatusCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: PerglassesTokens.permissionsCardListSpacing)

                if !coordinator.allRecommendedGranted {
                    Button(L10n.tr("Skip for Now")) {
                        finishAndDismiss()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .controlSize(.regular)
                }

                footerPrimaryButton
            }
        }
    }

    private var footerBackButton: some View {
        Button {
            finishAndDismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.subheadline.weight(.semibold))
                .frame(
                    width: PerglassesTokens.permissionsFooterBackButtonSize,
                    height: PerglassesTokens.permissionsFooterBackButtonSize
                )
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .help(L10n.tr("Close"))
        .accessibilityLabel(L10n.tr("Close permissions setup"))
    }

    private var footerPrimaryButton: some View {
        Button(primaryActionTitle) {
            finishAndDismiss()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .keyboardShortcut(.defaultAction)
    }

    private func finishAndDismiss() {
        coordinator.stop()
        onComplete()
        dismiss()
    }
}
