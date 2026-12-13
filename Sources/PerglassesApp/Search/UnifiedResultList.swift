import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

// MARK: - Unified List & Rows

struct UnifiedResultList: View {
    let controller: SearchPanelController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PerglassesTokens.panelListRowSpacing) {
                    ForEach(controller.entryGroups) { group in
                        GroupHeader(title: group.title)
                        ForEach(group.entries) { entry in
                            entryRow(entry)
                        }
                        if let kind = group.showAllKind, group.showAllTotal > group.entries.count {
                            Button {
                                controller.openInWindow(kind)
                            } label: {
                                Text(L10n.fmt("Show all %@ %@…", group.showAllTotal.formatted(), kind.localizedTitle))
                                    .font(.system(size: PerglassesTokens.panelShowAllFontSize, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, PerglassesTokens.panelShowAllHorizontalPadding)
                                    .padding(.vertical, PerglassesTokens.panelShowAllVerticalPadding)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.tr("Open them in the Perglasses window (⌘O shows everything)"))
                        }
                    }
                    if controller.mode == .unified, !controller.results.weaker.isEmpty {
                        WeakerRow(count: controller.results.weaker.count, expanded: controller.showWeaker,
                                  selected: controller.selection == SearchPanelController.weakerToggle)
                            .id(SearchPanelController.weakerToggle)
                            .onTapGesture { controller.toggleWeaker() }
                            .padding(.top, PerglassesTokens.panelWeakerTopPadding)
                        if controller.showWeaker {
                            ForEach(controller.results.weaker) { row in
                                entryRow(.file(row))
                                    .opacity(PerglassesTokens.weakerOpacity)
                            }
                        }
                    }
                }
                .padding(.horizontal, PerglassesTokens.panelListHorizontalPadding)
                .padding(.bottom, PerglassesTokens.panelListBottomPadding)
            }
            .onChange(of: controller.selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: PanelEntry) -> some View {
        if case let .file(row) = entry {
            PanelRow(row: row, selected: row.id == controller.selection) {
                guard controller.hasCurrentResults else { return }
                controller.select(row)
                controller.openSelected()
            }
            .id(row.id)
            .overlay(FileDragArea(
                urls: [row.url],
                openTitle: row.openTitle,
                canAct: { controller.hasCurrentResults },
                onClipboardWrite: { controller.ignoreClipboardChange() },
                onClick: { controller.select(row) },
                onOpen: {
                    controller.select(row)
                    controller.openSelected()
                }
            ))
        } else {
            let dragURLs = entry.dragFileURLs
            let baseRow = InstantEntryRow(
                entry: entry,
                selected: entry.id == controller.selection,
                shortcutBadge: controller.shortcutBadge(for: entry)
            )
            .id(entry.id)
            if !dragURLs.isEmpty {
                baseRow
                    .overlay(FileDragArea(
                        urls: dragURLs,
                        openTitle: L10n.tr("Open"),
                        canAct: { controller.hasCurrentResults },
                        onClipboardWrite: { controller.ignoreClipboardChange() },
                        onClick: { controller.selectEntry(entry) },
                        onOpen: {
                            controller.selectEntry(entry)
                            controller.openSelected()
                        }
                    ))
            } else {
                baseRow
                    .onTapGesture(count: 2) {
                        controller.selectEntry(entry)
                        controller.openSelected()
                    }
                    .onTapGesture(count: 1) {
                        controller.selectEntry(entry)
                    }
            }
        }
    }
}

enum BundleIconCache {
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = icon
        return icon
    }
}

private struct InstantEntryRow: View {
    let entry: PanelEntry
    let selected: Bool
    let shortcutBadge: String?

    var body: some View {
        let subtitle = entry.subtitle
        HStack(alignment: .center, spacing: PerglassesTokens.panelRowSpacing) {
            rowIcon
            VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                Text(entry.title)
                    .font(.system(size: PerglassesTokens.panelRowTitleFontSize, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: PerglassesTokens.panelRowSubtitleFontSize, weight: .regular))
                        .foregroundStyle(selected
                            ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                                .opacity(PerglassesTokens.panelSelectionDetailOpacity))
                            : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            if let activeBadge = entry.activeStatusBadge {
                Text(activeBadge)
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                    .foregroundStyle(selected
                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        : AnyShapeStyle(Color.green))
                    .padding(.horizontal, PerglassesTokens.activeStatusBadgePaddingH)
                    .padding(.vertical, PerglassesTokens.activeStatusBadgePaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.activeStatusBadgeCornerRadius, style: .continuous)
                            .fill(selected
                                  ? Color.white.opacity(PerglassesTokens.clipboardShortcutBadgeSelectedOpacity)
                                  : Color.green.opacity(PerglassesTokens.activeStatusBadgeFillOpacity))
                    )
                    .fixedSize()
            }
            if let quickKeyPill = entry.quickKeyPillText {
                Text(quickKeyPill)
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                    .foregroundStyle(selected
                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        : AnyShapeStyle(Color.accentColor))
                    .padding(.horizontal, PerglassesTokens.quickKeyPillHorizontalPadding)
                    .padding(.vertical, PerglassesTokens.quickKeyPillVerticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.quickKeyPillCornerRadius, style: .continuous)
                            .fill(selected
                                  ? Color.white.opacity(PerglassesTokens.clipboardShortcutBadgeSelectedOpacity)
                                  : Color.accentColor.opacity(PerglassesTokens.quickKeyPillFillOpacity))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PerglassesTokens.quickKeyPillCornerRadius, style: .continuous)
                            .strokeBorder(
                                selected
                                    ? Color.white.opacity(PerglassesTokens.quickKeyPillStrokeOpacity)
                                    : Color.accentColor.opacity(PerglassesTokens.quickKeyPillStrokeOpacity),
                                lineWidth: PerglassesTokens.hairlineWidth
                            )
                    )
                    .fixedSize()
            }
            if case let .recipe(recipe, _, _) = entry, recipe.usesAI {
                Text(L10n.tr("AI"))
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .bold))
                    .foregroundStyle(selected
                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        : AnyShapeStyle(Color.purple))
                    .padding(.horizontal, PerglassesTokens.synthesisAIBadgePaddingH)
                    .padding(.vertical, PerglassesTokens.synthesisAIBadgePaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.synthesisAIBadgeCornerRadius, style: .continuous)
                            .fill(selected
                                  ? Color.white.opacity(PerglassesTokens.clipboardShortcutBadgeSelectedOpacity)
                                  : Color.purple.opacity(PerglassesTokens.synthesisAIBadgeOpacity))
                    )
            }
            if case let .calendarEvent(ev) = entry, ev.meetingLink != nil {
                HStack(spacing: PerglassesTokens.personalRowPillSpacing) {
                    Image(systemName: "video.fill")
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                    Text(L10n.tr("Join"))
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                }
                .foregroundStyle(selected
                    ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                    : AnyShapeStyle(Color.green))
                .padding(.horizontal, PerglassesTokens.personalRowPillPaddingH)
                .padding(.vertical, PerglassesTokens.personalRowPillPaddingV)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.personalRowPillCornerRadius, style: .continuous)
                        .fill(selected
                              ? Color.white.opacity(PerglassesTokens.personalRowPillSelectedOpacity)
                              : Color.green.opacity(PerglassesTokens.personalRowPillFillOpacity))
                )
            }
            if case .browserTab = entry {
                Text(L10n.tr("Tab"))
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                    .foregroundStyle(selected
                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        : AnyShapeStyle(Color.accentColor))
                    .padding(.horizontal, PerglassesTokens.personalRowPillPaddingH)
                    .padding(.vertical, PerglassesTokens.personalRowPillPaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.personalRowPillCornerRadius, style: .continuous)
                            .fill(selected
                                  ? Color.white.opacity(PerglassesTokens.personalRowPillSelectedOpacity)
                                  : Color.accentColor.opacity(PerglassesTokens.personalRowPillFillOpacity))
                    )
            }
            if let shortcutBadge {
                Text(verbatim: shortcutBadge)
                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected
                        ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                        : AnyShapeStyle(.secondary))
                    .padding(.horizontal, PerglassesTokens.clipboardShortcutBadgeHorizontalPadding)
                    .padding(.vertical, PerglassesTokens.clipboardShortcutBadgeVerticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.clipboardShortcutBadgeCornerRadius, style: .continuous)
                            .fill(selected
                                  ? Color.white.opacity(PerglassesTokens.clipboardShortcutBadgeSelectedOpacity)
                                  : Color.primary.opacity(PerglassesTokens.clipboardShortcutBadgeFillOpacity))
                    )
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
        .foregroundStyle(selected ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                                  : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var rowIcon: some View {
        switch entry {
        case let .app(item, _):
            if item.isSystemSetting {
                symbolBox(item.symbolName ?? "gearshape.fill")
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            }
        case let .menuCommand(cmd):
            if let appIcon = BundleIconCache.icon(for: cmd.appBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            } else {
                symbolBox(entry.symbolName)
            }
        case let .openWindow(win):
            if let appIcon = BundleIconCache.icon(for: win.appBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            } else {
                symbolBox(entry.symbolName)
            }
        case .shortcut:
            shortcutsIconBox(size: PerglassesTokens.panelRowIconSide, cornerRadius: PerglassesTokens.panelRowIconCornerRadius, symbolSize: PerglassesTokens.launcherRowIconFontSize)
        case let .clipboard(item):
            if let appIcon = BundleIconCache.icon(for: item.sourceBundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            } else {
                symbolBox(entry.symbolName)
            }
        case let .symbol(sym):
            Text(sym.glyph)
                .font(.system(size: PerglassesTokens.launcherRowGlyphFontSize, weight: .medium))
                .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.panelRowIconCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                )
        case let .contact(person):
            contactAvatar(person, side: PerglassesTokens.panelRowIconSide, fontSize: PerglassesTokens.personalContactInitialsFontSize)
        case let .browserTab(tab):
            if let appIcon = BundleIconCache.icon(for: tab.browser.bundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            } else {
                symbolBox(tab.browser.symbolName)
            }
        case let .browserBookmark(bm):
            if let appIcon = BundleIconCache.icon(for: bm.browser.bundleID) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            } else {
                symbolBox(bm.browser.symbolName)
            }
        case let .path(p):
            Image(nsImage: NSWorkspace.shared.icon(forFile: p.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
        default:
            symbolBox(entry.symbolName)
        }
    }

    private func shortcutsIconBox(size: CGFloat, cornerRadius: CGFloat, symbolSize: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.pink.opacity(PerglassesTokens.shortcutsBadgeGradientTopOpacity),
                            Color.indigo.opacity(PerglassesTokens.shortcutsBadgeGradientBottomOpacity),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "square.2.layers.3d.top.filled")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func contactAvatar(_ person: ContactRecord, side: CGFloat, fontSize: CGFloat) -> some View {
        if let data = person.thumbnailData, let img = NSImage(data: data) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                .clipShape(Circle())
        } else {
            Text(person.initials)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : Color.accentColor)
                .frame(width: side, height: side)
                .background(
                    Circle()
                        .fill(selected
                              ? Color.white.opacity(PerglassesTokens.personalRowPillSelectedOpacity)
                              : Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                )
        }
    }

    private func symbolBox(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: PerglassesTokens.launcherRowIconFontSize, weight: .medium))
            .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : Color.accentColor)
            .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
            .background(
                RoundedRectangle(cornerRadius: PerglassesTokens.panelRowIconCornerRadius, style: .continuous)
                    .fill(selected
                          ? Color.white.opacity(PerglassesTokens.launcherBadgeFillOpacity)
                          : Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
            )
    }
}

struct GroupHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: PerglassesTokens.panelGroupHeaderFontSize, weight: .semibold))
            .tracking(PerglassesTokens.panelGroupHeaderTracking)
            .foregroundStyle(.secondary)
            .padding(.horizontal, PerglassesTokens.panelGroupHeaderHorizontalPadding)
            .padding(.top, PerglassesTokens.panelGroupHeaderTopPadding)
            .padding(.bottom, PerglassesTokens.panelGroupHeaderBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct PanelRow: View {
    let row: ResultRow
    let selected: Bool
    var onOpen: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: PerglassesTokens.panelRowSpacing) {
            ThumbnailView(url: row.url, side: PerglassesTokens.panelRowIconSide, iconOnly: row.kind == .code)
            VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                HStack(spacing: PerglassesTokens.panelRowTitleMetaSpacing) {
                    Text(row.title)
                        .font(.system(size: PerglassesTokens.panelRowTitleFontSize, weight: .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let place = row.place { PlaceBadge(text: place) }
                    if row.isSpotlight { SpotlightProvenanceBadge(selected: selected) }
                }
                if let excerpt = row.excerpt, row.matchedWords, row.kind != .code {
                    Text(highlighted(excerpt, size: PerglassesTokens.panelRowSubtitleFontSize))
                        .font(.system(size: PerglassesTokens.panelRowSubtitleFontSize, weight: .regular))
                        .foregroundStyle(selected
                            ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                                .opacity(PerglassesTokens.panelSelectionDetailOpacity))
                            : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                } else {
                    Text(row.parentFolderName)
                        .font(.system(size: PerglassesTokens.panelRowSubtitleFontSize, weight: .regular))
                        .foregroundStyle(selected
                            ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                                .opacity(PerglassesTokens.panelSelectionDetailOpacity))
                            : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PerglassesTokens.panelRowHorizontalPadding)
        .padding(.vertical, PerglassesTokens.panelRowVerticalPadding)
        .frame(minHeight: PerglassesTokens.panelRowMinHeight)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                .fill(selected ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear)
        )
        .foregroundStyle(selected ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                                  : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.kind.localizedTitle), \(row.name), \(row.reason)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: row.openTitle, onOpen)
    }
}

private struct WeakerRow: View {
    let count: Int
    let expanded: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: PerglassesTokens.panelWeakerIconSpacing) {
            Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                .font(.system(size: PerglassesTokens.fontMicro, weight: .bold))
            Text(expanded
                 ? L10n.tr("Weaker matches")
                 : (count == 1 ? L10n.tr("1 weaker match") : L10n.fmt("%@ weaker matches", count.formatted())))
                .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
            Spacer()
        }
        .foregroundStyle(selected ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
                                  : AnyShapeStyle(.secondary))
        .padding(.horizontal, PerglassesTokens.codeRowHorizontalPadding)
        .frame(height: PerglassesTokens.panelWeakerHeight)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                .fill(selected ? Color(nsColor: .selectedContentBackgroundColor) : Color.clear)
        )
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isButton)
    }
}

struct WeakerExplainer: View {
    let count: Int
    let expanded: Bool

    var body: some View {
        VStack(spacing: PerglassesTokens.panelWeakerExplainerSpacing) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: PerglassesTokens.panelWeakerExplainerIconSize, weight: .light))
                .foregroundStyle(.tertiary)
            Text(expanded
                 ? L10n.tr("Weaker matches")
                 : (count == 1 ? L10n.tr("1 weaker match") : L10n.fmt("%@ weaker matches", count.formatted())))
                .font(.system(size: PerglassesTokens.fontBodyPlus, weight: .semibold))
            Text(expanded
                 ? L10n.tr("They match much less well than the results above. Press Return to fold them away.")
                 : L10n.tr("They match much less well than the results above. Press Return to show them."))
                .font(.system(size: PerglassesTokens.fontSubhead))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: PerglassesTokens.panelWeakerExplainerMaxWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ThumbnailView: View {
    static let side: CGFloat = PerglassesTokens.panelThumbnailSide
    let url: URL
    var side: CGFloat = ThumbnailView.side
    var iconOnly = false
    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(PerglassesTokens.panelThumbnailPlaceholderPadding)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(
            cornerRadius: side > PerglassesTokens.panelThumbnailLargeThreshold
                ? PerglassesTokens.panelThumbnailLargeCornerRadius
                : PerglassesTokens.panelThumbnailCornerRadius,
            style: .continuous
        ))
        .task(id: url) {
            guard !iconOnly else { return }
            image = Thumbnails.shared.cached(url, side: side)
            if image == nil {
                image = await Thumbnails.shared.load(url, side: side, scale: scale)
            }
        }
    }
}

