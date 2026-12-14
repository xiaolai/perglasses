import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

// MARK: - Unified Right-Hand Preview Pane

struct EntryPreviewPane: View {
    let entry: PanelEntry
    let controller: SearchPanelController

    var body: some View {
        switch entry {
        case let .file(row):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                PreviewPane(row: row, imageSize: PerglassesTokens.panelPreviewImageSize,
                            open: { controller.openSelected() })
                previewActionBar {
                    PreviewIconButton(
                        symbol: "arrow.up.forward.app",
                        tooltip: row.openTitle,
                        prominent: true,
                        defaultAction: true
                    ) { controller.openSelected() }
                    PreviewIconButton(
                        symbol: "folder",
                        tooltip: L10n.tr("Show in Finder")
                    ) { controller.revealSelected() }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
        case let .app(item, isRunning):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if item.isSystemSetting {
                        if let settingsIcon = SystemAppIconCache.systemSettings {
                            Image(nsImage: settingsIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                        } else {
                            Image(systemName: item.symbolName ?? "gearshape.fill")
                                .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                                .background(
                                    RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                        .fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                                )
                        }
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(item.name)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                        if item.isSystemSetting {
                            Text(L10n.tr("System Settings"))
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                        } else if let bundleID = item.bundleID {
                            Text(verbatim: bundleID)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .ltrPinned()
                        }
                        if !item.isSystemSetting {
                            Text(verbatim: tildePath(item.url.path))
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .ltrPinned()
                        }
                        if isRunning, !item.isSystemSetting {
                            Text(L10n.tr("Running"))
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
                if item.isSystemSetting, !item.keywords.isEmpty {
                    let highlights = item.keywords.prefix(6).joined(separator: " · ")
                    Text(highlights)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(PerglassesTokens.launcherPreviewBlockPadding)
                        .background(
                            RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                                .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "arrow.up.forward.app",
                        tooltip: L10n.tr("Open"),
                        prominent: true
                    ) { controller.openSelected() }
                    if !item.isSystemSetting {
                        PreviewIconButton(
                            symbol: "folder",
                            tooltip: L10n.tr("Show in Finder")
                        ) { controller.revealSelected() }
                    }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .menuCommand(cmd):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let appIcon = BundleIconCache.icon(for: cmd.appBundleID) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                    } else {
                        Image(systemName: "menubar.rectangle")
                            .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                    .fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                            )
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(cmd.title)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(2)
                        Text(cmd.appName)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: PerglassesTokens.launcherMetaSpacing) {
                    HStack {
                        Text(L10n.tr("Menu Path"))
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    Text(cmd.fullBreadcrumbDisplay)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                        .lineLimit(3)
                    if let shortcut = cmd.shortcutDisplay {
                        HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                            Text(L10n.tr("Shortcut"))
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.secondary)
                            SettingsShortcutPill(text: shortcut)
                        }
                    }
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "play.fill",
                        tooltip: L10n.tr("Run Menu Command (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .shortcut(match):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let shortcutsIcon = SystemAppIconCache.shortcuts {
                        Image(nsImage: shortcutsIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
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
                                .font(.system(size: PerglassesTokens.fontAudioSymbol, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(match.item.name)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(2)
                        Text(match.item.folder ?? L10n.tr("Apple Shortcuts"))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                    }
                }
                if let qk = match.matchedQuickKey ?? match.item.quickKey {
                    HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                        Text(L10n.tr("Quick Key"))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        SettingsShortcutPill(text: qk)
                    }
                }
                if !match.argument.isEmpty {
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        HStack {
                            Text(L10n.tr("Inline Input"))
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        Text(match.argument)
                            .font(.system(size: PerglassesTokens.fontBody))
                            .lineLimit(3)
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(L10n.tr("Runs locally via /usr/bin/shortcuts in the background (human-only)."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "play.fill",
                        tooltip: L10n.tr("Run Shortcut (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .calculation(calc):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let calcIcon = SystemAppIconCache.calculator {
                        Image(nsImage: calcIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize, height: PerglassesTokens.personalPreviewAvatarSize)
                    }
                    Text(verbatim: calc.expression)
                        .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .ltrPinned()
                }
                Text(verbatim: calc.formattedValue)
                    .font(.system(size: PerglassesTokens.launcherCalcResultSize, weight: .bold).monospacedDigit())
                    .textSelection(.enabled)
                    .ltrPinned()
                if calc.hexValue != nil || calc.binValue != nil {
                    VStack(alignment: .leading, spacing: PerglassesTokens.launcherMetaSpacing) {
                        if let hex = calc.hexValue {
                            Text(verbatim: "Hex: \(hex)")
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .ltrPinned()
                        }
                        if let bin = calc.binValue {
                            Text(verbatim: "Bin: \(bin)")
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .ltrPinned()
                        }
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy Result (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .conversion(conv):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.launcherConverterCategorySpacing) {
                    Image(systemName: conv.category.symbolName)
                        .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(conv.category.localizedCategoryLabel)
                        .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Spacer(minLength: 0)
                }
                Text(verbatim: conv.inputExpression)
                    .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .ltrPinned()
                Text(verbatim: conv.formattedValue)
                    .font(.system(size: PerglassesTokens.launcherConverterResultSize, weight: .bold).monospacedDigit())
                    .minimumScaleFactor(PerglassesTokens.launcherConverterResultMinScale)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .ltrPinned()
                if !conv.details.isEmpty {
                    VStack(alignment: .leading, spacing: PerglassesTokens.launcherConverterDetailSpacing) {
                        ForEach(Array(conv.details.enumerated()), id: \.offset) { _, detail in
                            HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.launcherConverterDetailSpacing) {
                                Text(detail.label)
                                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: PerglassesTokens.launcherConverterDetailLabelWidth, alignment: .leading)
                                    .lineLimit(1)
                                Text(verbatim: detail.value)
                                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                    .ltrPinned()
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy Result (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    if conv.rawValue != conv.formattedValue {
                        PreviewIconButton(
                            symbol: "number",
                            tooltip: L10n.tr("Copy Raw (⇧↩)")
                        ) { controller.copyConversionRaw(conv) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .clipboard(item):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack {
                    Text(item.sourceApp ?? L10n.tr("Clipboard"))
                        .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                    Spacer()
                    Text(LocaleFormatters.abbreviatedDateTime(Date(timeIntervalSince1970: item.createdAt), locale: L10n.activeLocale))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                switch item.kind {
                case .text:
                    ScrollView {
                        Text(item.text ?? "")
                            .font(.system(size: PerglassesTokens.fontBody))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                case .fileURL:
                    VStack(alignment: .leading, spacing: PerglassesTokens.launcherMetaSpacing) {
                        ForEach(item.filePaths.prefix(8), id: \.self) { path in
                            Text(verbatim: tildePath(path))
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .ltrPinned()
                        }
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .image:
                    if let path = item.blobPath, let img = NSImage(contentsOfFile: path) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: PerglassesTokens.launcherClipImageMaxHeight)
                            .clipShape(RoundedRectangle(cornerRadius: PerglassesTokens.previewCornerRadius, style: .continuous))
                    } else {
                        Text(item.previewTitle).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                previewActionBar {
                    let willPaste = controller.launcher.autoPaste.isAccessibilityTrusted
                    PreviewIconButton(
                        symbol: willPaste ? "doc.on.clipboard" : "doc.on.doc",
                        tooltip: willPaste ? L10n.tr("Paste (↩)") : L10n.tr("Copy (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    Text(LocaleFormatters.byteCount(item.byteSize))
                        .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .allSnippets(count):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr("All Snippets"))
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(count == 1
                     ? L10n.tr("1 synced snippet ready to search or auto-paste. Press Return to browse, or type to filter clipboard items and snippets together.")
                     : L10n.fmt("%@ synced snippets ready to search or auto-paste. Press Return to browse, or type to filter clipboard items and snippets together.", count.formatted()))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "text.badge.plus",
                        tooltip: L10n.tr("Browse Snippets (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .snippet(item):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Text(item.name)
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text(item.keyword.isEmpty ? item.category : "\(item.keyword) · \(item.category)")
                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(item.content)
                        .font(.system(size: PerglassesTokens.fontBody))
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    let willPaste = item.autoPaste && controller.launcher.autoPaste.isAccessibilityTrusted
                    PreviewIconButton(
                        symbol: willPaste ? "doc.on.clipboard" : "doc.on.doc",
                        tooltip: willPaste ? L10n.tr("Paste Snippet (↩)") : L10n.tr("Copy Snippet (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .recipe(recipe, arg, quickKey):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.synthesisCompactSpacing) {
                    Image(systemName: recipe.usesAI ? "sparkles" : "bolt.fill")
                        .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                        .foregroundStyle(recipe.usesAI ? Color.purple : Color.accentColor)
                    Spacer()
                    Text(recipe.computedTier().localizedBadgeTitle)
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(recipe.name)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                let stepLabel = recipe.steps.count == 1
                    ? L10n.tr("1 step")
                    : L10n.fmt("%@ steps", recipe.steps.count.formatted())
                Text(recipe.isApproved
                     ? L10n.fmt("SHA-256 Pinned Reflex · %@ · 0-token System-1", stepLabel)
                     : L10n.tr("Unapproved or modified on disk — press Return to review dry-run"))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                if let qk = quickKey, !qk.isEmpty {
                    HStack(spacing: PerglassesTokens.launcherMetaSpacing) {
                        Text(L10n.tr("Quick Key"))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        SettingsShortcutPill(text: qk)
                    }
                }
                if !arg.isEmpty {
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        HStack {
                            Text(L10n.tr("Inline Input"))
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        Text(arg)
                            .font(.system(size: PerglassesTokens.fontBody))
                            .lineLimit(3)
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let hk = recipe.hotkey, let combo = KeyCombo(hk) {
                    Keycaps(caps: combo.caps)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "bolt.fill",
                        tooltip: L10n.tr("Run Reflex (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .action(act, arg):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: act.action.symbol)
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(act.title)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(act.action.localizedTitle)
                    .font(.system(size: PerglassesTokens.fontSubhead))
                    .foregroundStyle(.secondary)
                if !act.target.isEmpty {
                    Text(verbatim: act.target)
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .ltrPinned()
                }
                if !arg.isEmpty {
                    Text(L10n.fmt("Input: %@", arg))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "play.fill",
                        tooltip: L10n.tr("Run Action (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .windowAction(winAct):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: winAct.symbol)
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(winAct.localizedTitle)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(L10n.tr("Tiles or moves the previously active window using native macOS Accessibility."))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                if let spec = controller.launcher.windowManager.config.shortcutSpec(for: winAct),
                   let combo = KeyCombo(spec) {
                    Keycaps(caps: combo.caps)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "macwindow.on.rectangle",
                        tooltip: L10n.tr("Apply Layout (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .symbol(sym):
            VStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                Text(sym.glyph)
                    .font(.system(size: PerglassesTokens.launcherGlyphPreviewSize, weight: .regular))
                    .frame(maxWidth: .infinity)
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                Text(sym.name)
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text("\(sym.category) · \(sym.keywords.joined(separator: ", "))")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy Glyph (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case let .dictionary(dict):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(alignment: .center, spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let dictIcon = SystemAppIconCache.dictionary {
                        Image(nsImage: dictIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.panelRowTitleMetaSpacing) {
                            Text(dict.headword)
                                .font(.system(size: PerglassesTokens.fontTitle2, weight: .bold))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            if let pos = dict.partOfSpeech, !pos.isEmpty {
                                Text(pos)
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, PerglassesTokens.launcherBadgeHorizontalPadding)
                                    .padding(.vertical, PerglassesTokens.launcherBadgeVerticalPadding)
                                    .background(
                                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherBadgeCornerRadius, style: .continuous)
                                            .fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                                    )
                            }
                        }
                        if let pron = dict.pronunciation, !pron.isEmpty {
                            Text("/\(pron)/")
                                .font(.system(size: PerglassesTokens.fontSubhead))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                ScrollView {
                    Text(dict.formattedBody)
                        .font(.system(size: PerglassesTokens.fontBody))
                        .lineSpacing(PerglassesTokens.previewPassageLineSpacing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "book.closed",
                        tooltip: L10n.tr("Open in Dictionary (↩)"),
                        prominent: true
                    ) { controller.openDictionaryApp(dict) }
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy (⌘C)")
                    ) { controller.copySelected() }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .contact(person):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let data = person.thumbnailData, let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize,
                                   height: PerglassesTokens.personalPreviewAvatarSize)
                            .clipShape(Circle())
                    } else if let contactsIcon = SystemAppIconCache.contacts {
                        Image(nsImage: contactsIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize,
                                   height: PerglassesTokens.personalPreviewAvatarSize)
                    } else {
                        Text(person.initials)
                            .font(.system(size: PerglassesTokens.personalPreviewInitialsFontSize, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize,
                                   height: PerglassesTokens.personalPreviewAvatarSize)
                            .background(Circle().fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity)))
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(person.displayName)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(1)
                        let roleParts = [person.jobTitle, person.organization].compactMap { $0 }
                        if !roleParts.isEmpty {
                            Text(roleParts.joined(separator: " · "))
                                .font(.system(size: PerglassesTokens.fontSubhead))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let nick = person.nickname {
                            Text("“\(nick)”")
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                if !person.phones.isEmpty || !person.emails.isEmpty {
                    VStack(alignment: .leading, spacing: PerglassesTokens.personalDetailSpacing) {
                        ForEach(Array(person.phones.prefix(3).enumerated()), id: \.offset) { _, phone in
                            HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                                Text(phone.label)
                                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                                    .lineLimit(1)
                                Text(verbatim: phone.value)
                                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .ltrPinned()
                                Spacer(minLength: 0)
                            }
                        }
                        ForEach(Array(person.emails.prefix(3).enumerated()), id: \.offset) { _, email in
                            HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                                Text(email.label)
                                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                                    .lineLimit(1)
                                Text(verbatim: email.value)
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                    .ltrPinned()
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    if let email = person.primaryEmail {
                        PreviewIconButton(
                            symbol: "envelope",
                            tooltip: L10n.tr("Copy Email"),
                            prominent: true
                        ) { controller.copyText(email, label: L10n.fmt("Copied %@", email)) }
                    } else if let phone = person.primaryPhone {
                        PreviewIconButton(
                            symbol: "phone",
                            tooltip: L10n.tr("Copy Phone"),
                            prominent: true
                        ) { controller.copyText(phone, label: L10n.fmt("Copied %@", phone)) }
                    }
                    if let phone = person.primaryPhone, person.primaryEmail != nil {
                        PreviewIconButton(
                            symbol: "phone",
                            tooltip: L10n.tr("Copy Phone")
                        ) { controller.copyText(phone, label: L10n.fmt("Copied %@", phone)) }
                    }
                    if let mailto = person.mailtoURL {
                        PreviewIconButton(
                            symbol: "paperplane",
                            tooltip: L10n.tr("Mail")
                        ) { controller.openExternalURL(mailto) }
                    }
                    if let ft = person.faceTimeURL {
                        PreviewIconButton(
                            symbol: "video",
                            tooltip: L10n.tr("FaceTime")
                        ) { controller.openExternalURL(ft) }
                    }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .calendarEvent(ev):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let calIcon = SystemAppIconCache.calendar {
                        Image(nsImage: calIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        HStack(spacing: PerglassesTokens.launcherConverterCategorySpacing) {
                            Image(systemName: ev.meetingLink != nil ? "video.fill" : "calendar")
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                .foregroundStyle(ev.meetingLink != nil ? Color.green : Color.accentColor)
                            Text(ev.meetingLink != nil ? L10n.fmt("%@ Meeting", ev.meetingLink!.providerName) : ev.calendarTitle)
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                .foregroundStyle(ev.meetingLink != nil ? Color.green : Color.accentColor)
                            Spacer(minLength: 0)
                        }
                        Text(ev.title)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(2)
                    }
                }
                VStack(alignment: .leading, spacing: PerglassesTokens.personalDetailSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                        Text(L10n.tr("When"))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                        Text(ev.timeSummary())
                            .font(.system(size: PerglassesTokens.fontCaption))
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                        Text(L10n.tr("Calendar"))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                        Text(ev.calendarTitle)
                            .font(.system(size: PerglassesTokens.fontCaption))
                        Spacer(minLength: 0)
                    }
                    if let loc = ev.location {
                        HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                            Text(L10n.tr("Location"))
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                            Text(loc)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                    }
                    if let meeting = ev.meetingLink {
                        HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.personalDetailSpacing) {
                            Text(L10n.tr("Join Link"))
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: PerglassesTokens.personalDetailLabelWidth, alignment: .leading)
                            Text(verbatim: meeting.url.absoluteString)
                                .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .ltrPinned()
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                if let notes = ev.notes {
                    Text(notes)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    if let meeting = ev.meetingLink {
                        PreviewIconButton(
                            symbol: "video.fill",
                            tooltip: L10n.fmt("Join %@ (↩)", meeting.providerName),
                            prominent: true,
                            tint: .green
                        ) { controller.joinMeeting(meeting) }
                        PreviewIconButton(
                            symbol: "link",
                            tooltip: L10n.tr("Copy Link")
                        ) {
                            controller.copyText(meeting.url.absoluteString, label: L10n.fmt("Copied %@ link", meeting.providerName))
                        }
                    } else {
                        PreviewIconButton(
                            symbol: "calendar",
                            tooltip: L10n.tr("Open in Calendar (↩)"),
                            prominent: true
                        ) { controller.openCalendarApp(ev) }
                    }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .reminder(rem):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let remIcon = SystemAppIconCache.reminders {
                        Image(nsImage: remIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.panelRowIconSide, height: PerglassesTokens.panelRowIconSide)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        HStack(spacing: PerglassesTokens.launcherConverterCategorySpacing) {
                            Image(systemName: rem.isCompleted ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                .foregroundStyle(rem.isCompleted ? Color.green : Color.accentColor)
                            Text(rem.listTitle)
                                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        Text(rem.title)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                    }
                }
                Text(rem.rowSubtitle())
                    .font(.system(size: PerglassesTokens.fontSubhead))
                    .foregroundStyle(.secondary)
                if let notes = rem.notes {
                    HStack(alignment: .top, spacing: 0) {
                        Text(notes)
                            .font(.system(size: PerglassesTokens.fontBody))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: rem.isCompleted ? "arrow.uturn.backward" : "checkmark",
                        tooltip: rem.isCompleted ? L10n.tr("Mark Incomplete (↩)") : L10n.tr("Mark Complete (↩)"),
                        prominent: true
                    ) { controller.toggleReminder(rem) }
                    PreviewIconButton(
                        symbol: "checklist",
                        tooltip: L10n.tr("Open in Reminders")
                    ) { controller.openRemindersApp() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .createReminder(cmd):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                if let remIcon = SystemAppIconCache.reminders {
                    Image(nsImage: remIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Text(L10n.tr("New Reminder"))
                    .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(cmd.title)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                if let due = cmd.dueDate {
                    Text(L10n.fmt("Due %@", due.formatted(date: .abbreviated, time: .shortened)))
                        .font(.system(size: PerglassesTokens.fontSubhead))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L10n.tr("Saves directly to your default Apple Reminders list."))
                        .font(.system(size: PerglassesTokens.fontSubhead))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "plus",
                        tooltip: L10n.tr("Add Reminder (↩)"),
                        prominent: true
                    ) { controller.createQuickReminder(cmd) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .browserTab(tab):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let appIcon = BundleIconCache.icon(for: tab.browser.bundleID) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize,
                                   height: PerglassesTokens.personalPreviewAvatarSize)
                    } else {
                        Image(systemName: tab.browser.symbolName)
                            .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(L10n.fmt("Open Tab · %@", tab.browser.displayName))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(tab.title)
                            .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                            .lineLimit(2)
                        Text(verbatim: tab.domain)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                            .ltrPinned()
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    Text(verbatim: tab.url.absoluteString)
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .ltrPinned()
                    Spacer(minLength: 0)
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "safari",
                        tooltip: L10n.tr("Switch to Tab (↩)"),
                        prominent: true
                    ) { controller.activateBrowserTab(tab) }
                    PreviewIconButton(
                        symbol: "link",
                        tooltip: L10n.tr("Copy URL (⌘C)")
                    ) { controller.copyText(tab.url.absoluteString, label: L10n.tr("Copied URL")) }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .browserBookmark(bm):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let appIcon = BundleIconCache.icon(for: bm.browser.bundleID) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.personalPreviewAvatarSize,
                                   height: PerglassesTokens.personalPreviewAvatarSize)
                    } else {
                        Image(systemName: bm.browser.symbolName)
                            .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(L10n.fmt("Bookmark · %@", bm.browser.displayName))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(bm.title)
                            .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                            .lineLimit(2)
                        if let folder = bm.folderPath {
                            Text(folder)
                                .font(.system(size: PerglassesTokens.fontCaption))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    Text(verbatim: bm.url.absoluteString)
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .ltrPinned()
                    Spacer(minLength: 0)
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "safari",
                        tooltip: L10n.tr("Open Bookmark (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    PreviewIconButton(
                        symbol: "link",
                        tooltip: L10n.tr("Copy URL (⌘C)")
                    ) { controller.copyText(bm.url.absoluteString, label: L10n.tr("Copied URL")) }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .textTransform(xform):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Text(xform.title)
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                ScrollView {
                    Text(xform.output)
                        .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy Output (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .openWindow(win):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if let appIcon = BundleIconCache.icon(for: win.appBundleID) {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                    } else {
                        Image(systemName: "macwindow")
                            .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                    .fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                            )
                    }
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(win.title)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(2)
                        Text(win.appName)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: PerglassesTokens.launcherMetaSpacing) {
                    Text(win.displayLabel.map { L10n.fmt("Visible on %@", $0) } ?? L10n.tr("Live visible macOS window"))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                    if let bid = win.appBundleID {
                        Text(verbatim: bid)
                            .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .ltrPinned()
                    }
                }
                .padding(PerglassesTokens.launcherPreviewBlockPadding)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "macwindow",
                        tooltip: L10n.tr("Focus Window (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (Tab)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .audioOutput(dev):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    Image(systemName: dev.symbolName)
                        .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                        .foregroundStyle(dev.isDefault ? Color.green : Color.accentColor)
                        .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                        .background(
                            RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                .fill((dev.isDefault ? Color.green : Color.accentColor)
                                    .opacity(PerglassesTokens.launcherBadgeFillOpacity))
                        )
                    VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                        Text(dev.name)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                            .lineLimit(2)
                        Text(dev.subtitle)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                            .foregroundStyle(dev.isDefault ? Color.green : Color.secondary)
                    }
                }
                Text(dev.isDefault
                     ? L10n.tr("This CoreAudio output device is currently active for system audio.")
                     : L10n.tr("Press Return to switch macOS default system audio output immediately via CoreAudio."))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                    .padding(PerglassesTokens.launcherPreviewBlockPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherPreviewBlockCornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(PerglassesTokens.launcherPreviewBlockFillOpacity))
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "speaker.wave.2.fill",
                        tooltip: dev.isDefault ? L10n.tr("Active Output ✓") : L10n.tr("Switch Output (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    PreviewIconButton(
                        symbol: "doc.on.doc",
                        tooltip: L10n.tr("Copy Name (⌘C)")
                    ) { controller.copySelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .command(cmd):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    Image(systemName: cmd.kind.symbol)
                        .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                        .foregroundStyle(cmd.isActive ? Color.green : (cmd.kind.requiresDoubleConfirm ? Color.orange : Color.accentColor))
                    Spacer(minLength: 0)
                    if cmd.isActive {
                        Text(L10n.tr("✓ Active"))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, PerglassesTokens.launcherBadgeHorizontalPadding)
                            .padding(.vertical, PerglassesTokens.launcherBadgeVerticalPadding)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.launcherBadgeCornerRadius, style: .continuous)
                                    .fill(Color.green.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                            )
                    } else if cmd.kind.requiresDoubleConfirm {
                        Text(L10n.tr("Double-Confirm Guard"))
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .padding(.horizontal, PerglassesTokens.launcherBadgeHorizontalPadding)
                            .padding(.vertical, PerglassesTokens.launcherBadgeVerticalPadding)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.launcherBadgeCornerRadius, style: .continuous)
                                    .fill(Color.orange.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                            )
                    }
                }
                Text(cmd.title)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(cmd.subtitle)
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                if controller.pendingConfirmCommand == cmd.kind {
                    Text(L10n.fmt("Press Return again to confirm %@.", cmd.title))
                        .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                previewActionBar {
                    let confirming = controller.pendingConfirmCommand == cmd.kind
                    PreviewIconButton(
                        symbol: confirming ? "checkmark" : "play.fill",
                        tooltip: confirming ? L10n.fmt("Confirm %@", cmd.title) : L10n.fmt("Run %@", cmd.title),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .webSearch(match):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: "globe")
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(L10n.fmt("Search %@", match.template.name))
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(verbatim: match.url.absoluteString)
                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .ltrPinned()
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "globe",
                        tooltip: L10n.tr("Open in Browser (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .path(p):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: p.url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                Text(p.name)
                    .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                Text(verbatim: tildePath(p.url.path))
                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .ltrPinned()
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: p.isDirectory ? "folder" : "arrow.up.forward.app",
                        tooltip: p.isDirectory ? L10n.tr("Browse (→)") : L10n.tr("Open (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                    PreviewIconButton(
                        symbol: "ellipsis.circle",
                        tooltip: L10n.tr("Actions (⌘K)")
                    ) { controller.toggleActionPalette() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .scriptResult(script):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: "terminal")
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(script.manifest.title)
                    .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))
                Text(verbatim: script.manifest.argv.joined(separator: " "))
                    .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .ltrPinned()
                Text(L10n.tr("Human-only script manifest · never callable by MCP"))
                    .font(.system(size: PerglassesTokens.fontMicro))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                previewActionBar {
                    PreviewIconButton(
                        symbol: "play.fill",
                        tooltip: L10n.tr("Run Script (↩)"),
                        prominent: true
                    ) { controller.openSelected() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func previewActionBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        CenteredFlowRowLayout(
            spacing: PerglassesTokens.previewActionsSpacing,
            rowSpacing: PerglassesTokens.previewActionsRowSpacing
        ) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// Circular SF Symbol action button with localized tooltip and VoiceOver label for the preview pane.
private struct PreviewIconButton: View {
    let symbol: String
    let tooltip: String
    var prominent: Bool = false
    var tint: Color = .accentColor
    var defaultAction: Bool = false
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let secondaryForeground = isDark
            ? Color.white.opacity(PerglassesTokens.previewIconButtonSymbolOpacityDark)
            : Color.black.opacity(PerglassesTokens.previewIconButtonSymbolOpacityLight)
        let secondaryFill = isDark
            ? Color.white.opacity(
                isHovering
                    ? PerglassesTokens.previewIconButtonHoverFillOpacityDark
                    : PerglassesTokens.previewIconButtonFillOpacityDark
            )
            : Color.black.opacity(
                isHovering
                    ? PerglassesTokens.previewIconButtonHoverFillOpacityLight
                    : PerglassesTokens.previewIconButtonFillOpacityLight
            )
        let secondaryStroke = isDark
            ? Color.white.opacity(PerglassesTokens.previewIconButtonStrokeOpacityDark)
            : Color.black.opacity(PerglassesTokens.previewIconButtonStrokeOpacityLight)

        let base = Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(
                    size: PerglassesTokens.previewIconButtonSymbolSize,
                    weight: prominent ? .semibold : .medium
                ))
                .foregroundStyle(prominent ? Color.white : secondaryForeground)
                .frame(
                    width: PerglassesTokens.previewIconButtonSize,
                    height: PerglassesTokens.previewIconButtonSize
                )
                .background(
                    Circle().fill(
                        prominent
                            ? tint.opacity(isHovering ? PerglassesTokens.panelSelectionDetailOpacity : 1)
                            : secondaryFill
                    )
                )
                .overlay(
                    Circle().strokeBorder(
                        prominent ? Color.clear : secondaryStroke,
                        lineWidth: PerglassesTokens.hairlineWidth
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)

        if defaultAction {
            base.keyboardShortcut(.defaultAction)
        } else {
            base
        }
    }
}

/// Horizontally centered single-or-multi-row action layout for the right preview pane.
/// Keeps actions on one centered row whenever they fit, and gracefully wraps overflow buttons
/// onto a second centered row without clipping or truncation across narrow panes and longer locales.
private struct CenteredFlowRowLayout: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = buildRows(sizes: sizes, maxWidth: maxWidth)
        let width = proposal.width ?? rows.map(\.width).max() ?? 0
        let totalHeight = rows.enumerated().reduce(CGFloat.zero) { acc, item in
            acc + item.element.height + (item.offset > 0 ? rowSpacing : 0)
        }
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = buildRows(sizes: sizes, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX + max(0, (bounds.width - row.width) / 2)
            for idx in row.indices {
                let sz = sizes[idx]
                let itemY = y + (row.height - sz.height) / 2
                subviews[idx].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: min(sz.width, bounds.width), height: sz.height)
                )
                x += sz.width + spacing
            }
            y += row.height + rowSpacing
        }
    }

    private func buildRows(sizes: [CGSize], maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (idx, sz) in sizes.enumerated() {
            let itemWidth = min(sz.width, maxWidth)
            let candidateWidth = current.indices.isEmpty ? itemWidth : current.width + spacing + itemWidth
            if !current.indices.isEmpty && candidateWidth > maxWidth {
                rows.append(current)
                current = Row(indices: [idx], width: itemWidth, height: sz.height)
            } else {
                current.indices.append(idx)
                current.width = candidateWidth
                current.height = max(current.height, sz.height)
            }
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }
}
