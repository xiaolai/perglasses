import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

// MARK: - ⌘K Action Palette View

struct ActionPaletteView: View {
    let controller: SearchPanelController
    let target: PanelEntry

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.panelListRowSpacing) {
            GroupHeader(title: L10n.fmt("Actions for %@", target.title))
                .padding(.horizontal, PerglassesTokens.panelListHorizontalPadding)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PerglassesTokens.panelListRowSpacing) {
                    ForEach(target.paletteActions) { action in
                        let selected = action.id == controller.selectedAction?.id
                        HStack(alignment: .center, spacing: PerglassesTokens.panelRowSpacing) {
                            Image(systemName: action.symbol)
                                .font(.system(size: PerglassesTokens.launcherActionIconSize, weight: .medium))
                                .foregroundStyle(selected
                                    ? Color(nsColor: .alternateSelectedControlTextColor)
                                    : Color.accentColor)
                                .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
                                .background(
                                    RoundedRectangle(cornerRadius: PerglassesTokens.panelRowIconCornerRadius, style: .continuous)
                                        .fill(selected
                                              ? Color.white.opacity(PerglassesTokens.launcherBadgeFillOpacity)
                                              : Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                                )
                            VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                                Text(controller.pendingConfirmAction == action.kind
                                     ? L10n.fmt("Press Return again to confirm %@", action.title)
                                     : action.title)
                                    .font(.system(size: PerglassesTokens.panelRowTitleFontSize, weight: .regular))
                                if !action.subtitle.isEmpty {
                                    Text(verbatim: action.subtitle)
                                        .font(.system(size: PerglassesTokens.panelRowSubtitleFontSize, weight: .regular))
                                        .foregroundStyle(selected
                                            ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                                                .opacity(PerglassesTokens.panelSelectionDetailOpacity))
                                            : AnyShapeStyle(.secondary))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if let hint = action.shortcutHint {
                                Text(verbatim: hint)
                                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                    .foregroundStyle(selected
                                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                                        : AnyShapeStyle(.secondary))
                                    .ltrPinned()
                            }
                        }
                        .padding(.horizontal, PerglassesTokens.panelRowHorizontalPadding)
                        .padding(.vertical, PerglassesTokens.panelRowVerticalPadding)
                        .frame(minHeight: PerglassesTokens.panelRowMinHeight)
                        .background(
                            RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                .fill(selected ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear)
                        )
                        .foregroundStyle(selected
                            ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                            : AnyShapeStyle(.primary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            controller.selectAction(action)
                            controller.performSelectedAction()
                        }
                        .onTapGesture(count: 1) {
                            controller.selectAction(action)
                        }
                    }
                }
                .padding(.horizontal, PerglassesTokens.panelListHorizontalPadding)
                .padding(.bottom, PerglassesTokens.panelListBottomPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LargeTypeCardView: View {
    let title: String
    let bodyText: String
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.largeTypeSpacing) {
            HStack {
                Text(title)
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(L10n.tr("Close (⎋)"), action: onClose)
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Text(bodyText)
                .font(.system(size: PerglassesTokens.largeTypeBodySize, weight: .bold))
                .minimumScaleFactor(PerglassesTokens.largeTypeMinScale)
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(PerglassesTokens.largeTypePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CodeHint: View {
    let controller: SearchPanelController

    static let examples = ["code: retry a request with backoff", "code: where the settings are saved",
                           "code: parse the command line options"]

    var body: some View {
        VStack(spacing: PerglassesTokens.panelCodeHintSpacing) {
            Image(systemName: FileKind.code.symbol)
                .font(.system(size: PerglassesTokens.panelCodeHintIconSize, weight: .medium))
                .foregroundStyle(Brand.gradient)
            if controller.phase == .codeOff {
                Text(L10n.tr("Code search is off"))
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text(L10n.tr("Perglasses can find code by what it does, in the folders you pick. Code gets an index of its own and never shows up in other searches."))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: PerglassesTokens.panelCodeHintMessageMaxWidth)
                Button(L10n.tr("Choose Code Folders…")) { controller.setUpCodeSearch() }
                    .padding(.top, PerglassesTokens.panelEmptyActionTopPadding)
            } else {
                Text(L10n.tr("Search your code"))
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text(L10n.tr("Say what the code does, or type a name that's in it.")).foregroundStyle(.secondary)
                VStack(spacing: PerglassesTokens.panelCodeExampleSpacing) {
                    ForEach(Self.examples, id: \.self) { example in
                        Button { controller.tryExample(example) } label: {
                            Text(verbatim: example)
                                .font(.system(size: PerglassesTokens.fontSubhead, design: .monospaced))
                                .padding(.horizontal, PerglassesTokens.panelCodeChipHorizontalPadding)
                                .padding(.vertical, PerglassesTokens.panelCodeChipVerticalPadding)
                                .background(Capsule().fill(Brand.blue.opacity(PerglassesTokens.panelCodeChipOpacity)))
                                .ltrPinned()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, PerglassesTokens.panelCodeExampleTopPadding)
            }
        }
        .font(.system(size: PerglassesTokens.fontBody))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
