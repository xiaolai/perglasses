import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

struct SearchPanelView: View {
    @Bindable var controller: SearchPanelController

    var body: some View {
        VStack(spacing: PerglassesTokens.panelResultsGap) {
            AdaptiveGlassContainer(spacing: PerglassesTokens.panelGlassSpacing) {
                headerRow
            }
            if controller.showsResultsCard {
                AdaptiveGlassContainer(spacing: PerglassesTokens.panelGlassSpacing) {
                    resultsCard
                }
            }
        }
        .frame(width: PerglassesTokens.panelWidth, height: PerglassesTokens.panelExpandedHeight, alignment: .top)
        .padding(PerglassesTokens.panelShadowPadding)
        .frame(width: SearchPanelController.width, height: SearchPanelController.expandedHeight, alignment: .top)
        .appLayoutDirection()
        .transaction { $0.animation = nil }
    }

    private var headerRow: some View {
        HStack(spacing: PerglassesTokens.panelOrbGap) {
            searchCapsule
            ForEach(controller.visibleScopes) { scope in
                ScopeOrbButton(
                    scope: scope,
                    selected: controller.activeScope == scope,
                    action: { controller.toggleScope(scope) }
                )
            }
        }
        .frame(width: PerglassesTokens.panelWidth, height: PerglassesTokens.panelCapsuleHeight)
    }

    private var headerIcon: String {
        switch controller.mode {
        case .clipboard: return "doc.on.clipboard"
        case .synthesis: return "sparkles"
        case .actions: return "command"
        case .largeType: return "textformat.size.larger"
        case .unified:
            if let browse = controller.quickBrowseMode { return browse.symbol }
            return controller.isCode ? FileKind.code.symbol : "magnifyingglass"
        }
    }

    private var searchCapsule: some View {
        HStack(spacing: PerglassesTokens.panelHeaderSpacing) {
            Image(systemName: headerIcon)
                .font(.system(size: PerglassesTokens.panelHeaderIconSize, weight: .medium))
                .foregroundStyle(controller.isCode || controller.mode != .unified || controller.quickBrowseMode != nil
                                 ? AnyShapeStyle(Color.accentColor)
                                 : AnyShapeStyle(.primary))
                .frame(width: PerglassesTokens.panelHeaderIconBoxWidth)
                .accessibilityHidden(true)
            if controller.mode == .unified, let browse = controller.quickBrowseMode {
                Button {
                    controller.setQuickBrowseMode(nil)
                } label: {
                    HStack(spacing: PerglassesTokens.quickBrowseChipSpacing) {
                        Text(browse.localizedTitle)
                            .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                        Image(systemName: "xmark")
                            .font(.system(size: PerglassesTokens.fontMicro, weight: .bold))
                            .foregroundStyle(Color.accentColor.opacity(PerglassesTokens.panelSelectionDetailOpacity))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, PerglassesTokens.quickBrowseChipPaddingH)
                    .padding(.vertical, PerglassesTokens.quickBrowseChipPaddingV)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.quickBrowseChipCornerRadius, style: .continuous)
                            .fill(Color.accentColor.opacity(PerglassesTokens.quickBrowseChipFillOpacity))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PerglassesTokens.quickBrowseChipCornerRadius, style: .continuous)
                            .strokeBorder(
                                Color.accentColor.opacity(PerglassesTokens.quickBrowseChipStrokeOpacity),
                                lineWidth: PerglassesTokens.hairlineWidth
                            )
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(L10n.fmt("Exit %@ browse mode (Esc or Backspace)", browse.localizedTitle))
                .accessibilityLabel(L10n.fmt("Exit %@ mode", browse.localizedTitle))
            }
            SearchField(
                text: $controller.query,
                fontSize: PerglassesTokens.panelSearchFontSize,
                placeholder: searchPlaceholder
            ) {
                controller.field = $0
            }
            .frame(maxWidth: .infinity,
                   minHeight: PerglassesTokens.panelSearchFieldHeight,
                   maxHeight: PerglassesTokens.panelSearchFieldHeight)
            if controller.mode != .clipboard && controller.quickBrowseMode != .clipboard {
                Button {
                    controller.toggleVoiceWorkflow()
                } label: {
                    Image(systemName: controller.isVoiceListening ? "waveform.circle.fill" : "mic.fill")
                        .font(.system(size: PerglassesTokens.panelHeaderIconSize, weight: .medium))
                        .foregroundStyle(controller.isVoiceListening ? Color.red : Color.secondary)
                        .frame(width: PerglassesTokens.panelHeaderIconBoxWidth,
                               height: PerglassesTokens.panelHeaderIconBoxWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(controller.isVoiceListening
                      ? L10n.tr("Stop dictation and synthesize .pgflow workflow")
                      : L10n.tr("Speak to create a .pgflow workflow (on-device Speech)"))
                .accessibilityLabel(controller.isVoiceListening ? L10n.tr("Stop voice dictation") : L10n.tr("Voice to Workflow"))
            }
            if controller.mode == .clipboard || controller.quickBrowseMode == .clipboard {
                Button {
                    controller.toggleClipboardPause()
                } label: {
                    HStack(spacing: PerglassesTokens.launcherStatusPillSpacing) {
                        Image(systemName: controller.isClipboardPaused ? "pause.circle.fill" : "lock.shield.fill")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                        Text(controller.isClipboardPaused ? L10n.tr("Paused") : L10n.tr("Conceal-Safe"))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                    }
                    .foregroundStyle(controller.isClipboardPaused ? Color.orange : Color.green)
                    .padding(.horizontal, PerglassesTokens.launcherBadgeHorizontalPadding)
                    .padding(.vertical, PerglassesTokens.launcherBadgeVerticalPadding)
                    .background(
                        RoundedRectangle(cornerRadius: PerglassesTokens.launcherBadgeCornerRadius, style: .continuous)
                            .fill((controller.isClipboardPaused ? Color.orange : Color.green)
                                .opacity(PerglassesTokens.launcherBadgeFillOpacity))
                    )
                }
                .buttonStyle(.plain)
                .help(controller.isClipboardPaused
                      ? L10n.tr("Clipboard capture is paused — click to resume")
                      : L10n.tr("Concealed & vault copies (Claviger, Keychain, Passwords) are never stored — click to pause"))
            } else if controller.phase == .words, controller.encoder == .starting {
                ProgressView().controlSize(.small)
            } else if let activity = controller.model.activityBadge {
                Text(activity)
                    .font(.system(size: PerglassesTokens.fontCaption, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(controller.model.statusLine)
            }
        }
        .padding(.horizontal, PerglassesTokens.panelHeaderHorizontalPadding)
        .frame(height: PerglassesTokens.panelCapsuleHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Capsule())
        .modifier(AdaptiveGlassModifier(shape: Capsule(), interactive: true))
        .modifier(PanelSpotlightElevation(shape: Capsule()))
    }

    private var searchPlaceholder: String {
        switch controller.mode {
        case .clipboard:
            return controller.snippetsDrillDown ? L10n.tr("Filter snippets…") : L10n.tr("Filter clipboard & snippets…")
        case .synthesis:
            return L10n.tr("Describe an intent to synthesize into a Recipe…")
        case let .actions(target):
            return L10n.fmt("Actions for %@…", target.title)
        case .largeType:
            return L10n.tr("Large Type — press Esc to return")
        case .unified:
            if let browse = controller.quickBrowseMode {
                return browse.localizedSearchPlaceholder
            }
            if let scope = controller.activeScope {
                return scope == .code ? L10n.tr("Search your code…") : L10n.fmt("Search %@…", scope.title)
            }
            return controller.isCode
                ? L10n.tr("Search your code…")
                : L10n.tr("Perglasses — ⌘1 Apps · ⌘2 Files · ⌘3 Actions · ⌘4 Clipboard")
        }
    }

    private var resultsCard: some View {
        VStack(spacing: 0) {
            content
                .frame(maxHeight: .infinity)
            footer
        }
        .frame(width: PerglassesTokens.panelWidth, height: PerglassesTokens.panelResultsCardHeight)
        .contentShape(RoundedRectangle(cornerRadius: PerglassesTokens.panelCornerRadius, style: .continuous))
        .modifier(AdaptiveGlassModifier(
            shape: RoundedRectangle(cornerRadius: PerglassesTokens.panelCornerRadius, style: .continuous)
        ))
        .modifier(PanelSpotlightElevation(
            shape: RoundedRectangle(cornerRadius: PerglassesTokens.panelCornerRadius, style: .continuous)
        ))
    }

    @ViewBuilder private var content: some View {
        if case let .actions(target) = controller.mode {
            ActionPaletteView(controller: controller, target: target)
        } else if case let .largeType(title, bodyText) = controller.mode {
            LargeTypeCardView(title: title, bodyText: bodyText) {
                controller.triggerLargeTypeOrCopyLink()
            }
        } else if controller.mode == .synthesis {
            SynthesisCardView(controller: controller)
        } else if controller.phase == .codeHint || controller.phase == .codeOff {
            CodeHint(controller: controller)
        } else if !controller.hasAnyEntries {
            VStack(spacing: PerglassesTokens.panelEmptySpacing) {
                if controller.mode == .clipboard || controller.quickBrowseMode == .clipboard {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: PerglassesTokens.panelCodeHintIconSize, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(L10n.tr("No clipboard history yet"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Text, file paths, and images you copy appear here. Passwords from Claviger and Keychain are always ignored."))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: PerglassesTokens.panelCodeHintMessageMaxWidth)
                } else if controller.phase == .words {
                    Text(L10n.tr("Searching…")).foregroundStyle(.secondary)
                } else if !controller.model.hasFolders, !controller.model.settings.spotlightFallbackEnabled {
                    Text(L10n.tr("No matching apps or commands"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Choose folders to also search your files by keywords or meaning.")).foregroundStyle(.secondary)
                    Button(L10n.tr("Choose Folders…")) { controller.chooseFolders() }
                        .padding(.top, PerglassesTokens.panelEmptyActionTopPadding)
                } else if controller.quickBrowseMode == .files && controller.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: PerglassesTokens.panelCodeHintIconSize, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(L10n.tr("No recent files yet"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Choose folders in Settings or start typing to search files across your Mac."))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: PerglassesTokens.panelCodeHintMessageMaxWidth)
                } else if controller.isCode {
                    Text(L10n.tr("No good matches in your code"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Try saying what the code does, or a name that's in it.")).foregroundStyle(.secondary)
                } else {
                    Text(L10n.tr("No matches"))
                        .font(.system(size: PerglassesTokens.fontTitle3Strong, weight: .semibold))
                    Text(L10n.tr("Press ⇧↩ to run semantic meaning search across your indexed files."))
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("Search by Meaning (⇧↩)")) { controller.triggerSemanticSearch() }
                        .padding(.top, PerglassesTokens.panelEmptyActionTopPadding)
                }
            }
            .font(.system(size: PerglassesTokens.fontBody))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                UnifiedResultList(controller: controller)
                    .frame(width: PerglassesTokens.panelListWidth)
                Group {
                    if let entry = controller.selectedEntry {
                        EntryPreviewPane(entry: entry, controller: controller)
                    } else if controller.selection == SearchPanelController.weakerToggle {
                        WeakerExplainer(count: controller.results.weaker.count, expanded: controller.showWeaker)
                    }
                }
                .padding(PerglassesTokens.panelPreviewPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: PerglassesTokens.panelFooterSpacing) {
            if controller.isCommandHeld, let pathText = controller.selectedEntry?.commandPathFooterText {
                HStack(spacing: PerglassesTokens.commandPathIconSpacing) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: pathText)
                        .font(.system(size: PerglassesTokens.fontCaption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .ltrPinned()
                }
                Spacer(minLength: 0)
            } else {
                Text(statusText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: PerglassesTokens.panelEmptySpacing)
                Text(keysText)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .font(.system(size: PerglassesTokens.fontCaption))
        .padding(.horizontal, PerglassesTokens.panelFooterHorizontalPadding)
        .frame(height: PerglassesTokens.panelFooterHeight)
    }

    private var keysText: String {
        if case .actions = controller.mode {
            return L10n.tr("↩ Run Action   ⎋ Back")
        }
        if case .largeType = controller.mode {
            return L10n.tr("⎋ Back   ⌘L Close")
        }
        if controller.mode == .synthesis {
            return L10n.tr("↩ Run Once   ⌘P Promote to Reflex   ⎋ Close")
        }
        guard let entry = controller.selectedEntry else {
            return L10n.tr("↩ Open   ⌘1–⌘4 Modes   ⇧↩ Semantic")
        }
        switch entry {
        case let .app(item, isRunning):
            if item.isSystemSetting {
                return L10n.tr("↩ Open Settings   Tab Actions")
            }
            return isRunning
                ? L10n.tr("↩ Launch   ⌘R Reveal   ⌘Q Quit   Tab Actions")
                : L10n.tr("↩ Launch   ⌘R Reveal   Tab Actions")
        case .menuCommand:
            return L10n.tr("↩ Run Menu Command   ⎋ Close")
        case .shortcut:
            return L10n.tr("↩ Run Shortcut   ⎋ Close")
        case .calculation:
            return L10n.tr("↩ Copy Result   ⌘L Large Type   ⌘C Copy")
        case .conversion:
            return L10n.tr("↩ Copy Result   ⇧↩ Raw   ⌘L Large Type")
        case .allSnippets:
            return L10n.tr("↩ Browse Snippets   ⎋ Close")
        case .clipboard:
            return controller.mode == .clipboard
                ? L10n.tr("↩ Paste   ⌘2–⌘9 Quick Paste   ⌘M Merge   Tab Actions")
                : L10n.tr("↩ Paste   ⌘C Copy   Tab Actions   ⎋ All")
        case .snippet:
            return controller.snippetsDrillDown ? L10n.tr("↩ Paste Snippet   ⎋ Back") : L10n.tr("↩ Paste Snippet   Tab Actions")
        case .recipe:
            return L10n.tr("↩ Run Reflex   ⇧⌘Z Undo Last   ⎋ Close")
        case .symbol, .textTransform:
            return L10n.tr("↩ Paste   ⌘L Large Type   ⎋ Close")
        case .action:
            return L10n.tr("↩ Run Action   ⎋ Close")
        case .windowAction:
            return L10n.tr("↩ Resize Window   ⎋ Close")
        case .openWindow:
            return L10n.tr("↩ Focus Window   Tab Actions   ⎋ Close")
        case .audioOutput:
            return L10n.tr("↩ Switch Audio Output   Tab Actions   ⎋ Close")
        case .command:
            return L10n.tr("↩ Run Command   Tab Actions   ⎋ Close")
        case let .webSearch(match):
            if match.isDirectURL { return L10n.tr("↩ Open URL   ⌘L Copy Link   ⎋ Close") }
            return L10n.tr("↩ Open   ⌘L Copy Link   ⌃↩ Google   ⌥↩ AI Mode")
        case .dictionary:
            return L10n.tr("↩ Open in Dictionary   ⌘C Copy   Tab Actions")
        case .contact:
            return L10n.tr("↩ Open Contact   ⌘C Copy   Tab Mail / FaceTime / Copy")
        case let .calendarEvent(ev):
            return ev.meetingLink != nil
                ? L10n.fmt("↩ Join %@   ⌘C Copy Link   Tab Actions", ev.meetingLink!.providerName)
                : L10n.tr("↩ Open Calendar   ⌘C Copy   Tab Actions")
        case .reminder:
            return L10n.tr("↩ Complete Reminder   ⌘C Copy   Tab Actions")
        case .createReminder:
            return L10n.tr("↩ Add Reminder   ⎋ Close")
        case .browserTab:
            return L10n.tr("↩ Switch to Tab   ⌘C Copy URL   Tab Actions")
        case .browserBookmark:
            return L10n.tr("↩ Open Bookmark   ⌘C Copy URL   Tab Actions")
        case let .path(p):
            return p.isDirectory
                ? L10n.tr("→ Browse   Tab Complete   ⌘R Reveal   ⌘K Actions")
                : L10n.tr("↩ Open   ⌘R Reveal   ␣ Quick Look   Tab Actions")
        case .scriptResult:
            return L10n.tr("↩ Run Human Script   ⎋ Close")
        case let .file(row):
            if row.kind == .code {
                let openLabel = row.segment == .lines
                    ? L10n.fmt("%@ at line %lld", row.openTitle, row.codeLine)
                    : row.openTitle
                return L10n.fmt("↩ %@   ⌘R Reveal   Tab Actions", openLabel)
            }
            return L10n.fmt("↩ %@   ⌘R Reveal   ␣ Quick Look   Tab Actions", row.openTitle)
        }
    }

    private var statusText: String {
        if let note = controller.note { return note }
        if controller.isCommandHeld, let pathText = controller.selectedEntry?.commandPathFooterText {
            return L10n.ltr(pathText)
        }
        if case .actions = controller.mode { return L10n.tr("Action Palette") }
        if case .largeType = controller.mode { return L10n.tr("Large Type") }
        if controller.mode == .synthesis { return L10n.tr("Ephemeral System-2 · Zero chat history") }
        if controller.mode == .clipboard || controller.quickBrowseMode == .clipboard {
            if controller.snippetsDrillDown {
                let count = controller.instantEntries.count
                return count == 1
                    ? L10n.tr("All Snippets · 1 snippet")
                    : L10n.fmt("All Snippets · %@ snippets", count.formatted())
            }
            let clipCount = controller.instantEntries.filter {
                if case .clipboard = $0 { return true }
                return false
            }.count
            return clipCount == 1
                ? L10n.tr("1 clipboard item · Snippets pinned")
                : L10n.fmt("%@ clipboard items · Snippets pinned", clipCount.formatted())
        }
        if let browse = controller.quickBrowseMode {
            let total = controller.allEntries.count
            return total == 1
                ? L10n.fmt("%@ · 1 item", browse.localizedTitle)
                : L10n.fmt("%@ · %@ items", browse.localizedTitle, total.formatted())
        }
        switch controller.phase {
        case .instant:
            let total = controller.allEntries.count
            return total == 1
                ? L10n.tr("1 match · ⇧↩ Meaning")
                : L10n.fmt("%@ matches · ⇧↩ Meaning", total.formatted())
        case .words:
            return controller.encoder == .starting
                ? L10n.tr("Matching words; meaning search is warming up…")
                : L10n.tr("Matching words…")
        case .wordsOnly:
            return controller.model.meaningUnavailable ?? L10n.tr("Words only: meaning search isn't available")
        case .codeHint, .codeOff:
            return controller.phase == .codeOff ? L10n.tr("Code search is off") : L10n.tr("Searching your code")
        case .meaning, .empty:
            if controller.isCode, let indexing = controller.model.status.code.indexing, indexing.total > 0 {
                return L10n.fmt("Still reading code (%lld%%)", Int(Double(indexing.done) / Double(indexing.total) * 100))
            }
            let count = controller.allEntries.count
            let weaker = controller.results.weaker.count
            let base: String = if controller.isCode {
                count == 1 ? L10n.tr("1 result in your code") : L10n.fmt("%@ results in your code", count.formatted())
            } else {
                count == 1 ? L10n.tr("1 result") : L10n.fmt("%@ results", count.formatted())
            }
            return weaker > 0 ? L10n.fmt("%@ · %@ weaker", base, weaker.formatted()) : base
        }
    }
}

// MARK: - Unified List & Rows

private struct UnifiedResultList: View {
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
                        openTitle: "Open",
                        canAct: { controller.hasCurrentResults },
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

private enum BundleIconCache {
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

// MARK: - Unified Right-Hand Preview Pane

private struct EntryPreviewPane: View {
    let entry: PanelEntry
    let controller: SearchPanelController

    var body: some View {
        switch entry {
        case let .file(row):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                PreviewPane(row: row, imageSize: PerglassesTokens.panelPreviewImageSize,
                            open: { controller.openSelected() })
                PreviewActions(row: row, open: { controller.openSelected() },
                               reveal: { controller.revealSelected() }, controlSize: .small)
            }
        case let .app(item, isRunning):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
                    if item.isSystemSetting {
                        Image(systemName: item.symbolName ?? "gearshape.fill")
                            .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: PerglassesTokens.launcherPreviewIconSize, height: PerglassesTokens.launcherPreviewIconSize)
                            .background(
                                RoundedRectangle(cornerRadius: PerglassesTokens.panelRowCornerRadius, style: .continuous)
                                    .fill(Color.accentColor.opacity(PerglassesTokens.launcherBadgeFillOpacity))
                            )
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Open")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    if !item.isSystemSetting {
                        Button(L10n.tr("Show in Finder")) { controller.revealSelected() }
                            .controlSize(.small)
                    }
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Run Menu Command (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .shortcut(match):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                HStack(spacing: PerglassesTokens.panelPreviewSpacing) {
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Run Shortcut (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .calculation(calc):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Text(verbatim: calc.expression)
                    .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .ltrPinned()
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
                Button(L10n.tr("Copy Result (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Copy Result (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    if conv.rawValue != conv.formattedValue {
                        Button(L10n.tr("Copy Raw (⇧↩)")) { controller.copyConversionRaw(conv) }
                            .controlSize(.small)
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
                    Text(Date(timeIntervalSince1970: item.createdAt).formatted(date: .abbreviated, time: .shortened))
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(controller.launcher.autoPaste.isAccessibilityTrusted ? L10n.tr("Paste (↩)") : L10n.tr("Copy (↩)")) {
                        controller.openSelected()
                    }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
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
                Button(L10n.tr("Browse Snippets (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                Button(item.autoPaste && controller.launcher.autoPaste.isAccessibilityTrusted
                       ? L10n.tr("Paste Snippet (↩)")
                       : L10n.tr("Copy Snippet (↩)")) {
                    controller.openSelected()
                }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Run Reflex (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Spacer(minLength: 0)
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
                Button(L10n.tr("Run Action (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                Button(L10n.tr("Apply Layout (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                Button(L10n.tr("Copy Glyph (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case let .dictionary(dict):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                VStack(alignment: .leading, spacing: PerglassesTokens.previewTitleSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: PerglassesTokens.panelRowTitleMetaSpacing) {
                        Text(dict.headword)
                            .font(.system(size: PerglassesTokens.fontTitle2, weight: .bold))
                            .textSelection(.enabled)
                        if let pron = dict.pronunciation, !pron.isEmpty {
                            Text("/\(pron)/")
                                .font(.system(size: PerglassesTokens.fontSubhead))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Open in Dictionary (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Copy (⌘C)")) { controller.copySelected() }
                        .controlSize(.small)
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    if let email = person.primaryEmail {
                        Button(L10n.tr("Copy Email")) { controller.copyText(email, label: L10n.fmt("Copied %@", email)) }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    } else if let phone = person.primaryPhone {
                        Button(L10n.tr("Copy Phone")) { controller.copyText(phone, label: L10n.fmt("Copied %@", phone)) }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    if let phone = person.primaryPhone, person.primaryEmail != nil {
                        Button(L10n.tr("Copy Phone")) { controller.copyText(phone, label: L10n.fmt("Copied %@", phone)) }
                            .controlSize(.small)
                    }
                    if let mailto = person.mailtoURL {
                        Button(L10n.tr("Mail")) { controller.openExternalURL(mailto) }
                            .controlSize(.small)
                    }
                    if let ft = person.faceTimeURL {
                        Button(L10n.tr("FaceTime")) { controller.openExternalURL(ft) }
                            .controlSize(.small)
                    }
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .calendarEvent(ev):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    if let meeting = ev.meetingLink {
                        Button(L10n.fmt("Join %@ (↩)", meeting.providerName)) { controller.joinMeeting(meeting) }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        Button(L10n.tr("Copy Link")) {
                            controller.copyText(meeting.url.absoluteString, label: L10n.fmt("Copied %@ link", meeting.providerName))
                        }
                        .controlSize(.small)
                    } else {
                        Button(L10n.tr("Open in Calendar (↩)")) { controller.openCalendarApp(ev) }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .reminder(rem):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(rem.isCompleted ? L10n.tr("Mark Incomplete (↩)") : L10n.tr("Mark Complete (↩)")) {
                        controller.toggleReminder(rem)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Open in Reminders")) { controller.openRemindersApp() }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case let .createReminder(cmd):
            VStack(alignment: .leading, spacing: PerglassesTokens.panelPreviewSpacing) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: PerglassesTokens.fontHeroSymbol, weight: .medium))
                    .foregroundStyle(Color.accentColor)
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
                Button(L10n.tr("Add Reminder (↩)")) { controller.createQuickReminder(cmd) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Switch to Tab (↩)")) { controller.activateBrowserTab(tab) }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Copy URL (⌘C)")) { controller.copyText(tab.url.absoluteString, label: L10n.tr("Copied URL")) }
                        .controlSize(.small)
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Open Bookmark (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Copy URL (⌘C)")) { controller.copyText(bm.url.absoluteString, label: L10n.tr("Copied URL")) }
                        .controlSize(.small)
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                Button(L10n.tr("Copy Output (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(L10n.tr("Focus Window (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Actions (Tab)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(dev.isDefault ? L10n.tr("Active Output ✓") : L10n.tr("Switch Output (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Copy Name (⌘C)")) { controller.copySelected() }
                        .controlSize(.small)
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
                Button(controller.pendingConfirmCommand == cmd.kind
                       ? L10n.fmt("Confirm %@", cmd.title)
                       : L10n.fmt("Run %@", cmd.title)) {
                    controller.openSelected()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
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
                Button(L10n.tr("Open in Browser (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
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
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    Button(p.isDirectory ? L10n.tr("Browse (→)") : L10n.tr("Open (↩)")) { controller.openSelected() }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Actions (⌘K)")) { controller.toggleActionPalette() }
                        .controlSize(.small)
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
                Button(L10n.tr("Run Script (↩)")) { controller.openSelected() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - ⌘K Action Palette View

private struct ActionPaletteView: View {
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

// MARK: - Supporting Views (Preserved from Seamless Liquid Glass Panel)

/// macOS 27 Spotlight-grade dual-layer floating elevation + subtle adaptive glass rim.
/// Casts a full-strength shadow from an opaque shape whose interior is cleanly knocked out so `.glassEffect()`
/// stays 100% crystal-clear and translucent while popping unmistakably over pure white windows and dark desktops.
private struct PanelSpotlightElevation<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        content
            .background {
                ZStack {
                    shape
                        .fill(Color.black)
                        .shadow(
                            color: .black.opacity(isDark
                                ? PerglassesTokens.panelContactShadowOpacityDark
                                : PerglassesTokens.panelContactShadowOpacityLight),
                            radius: isDark
                                ? PerglassesTokens.panelContactShadowRadiusDark
                                : PerglassesTokens.panelContactShadowRadiusLight,
                            y: PerglassesTokens.panelContactShadowY
                        )
                        .shadow(
                            color: .black.opacity(isDark
                                ? PerglassesTokens.panelAmbientShadowOpacityDark
                                : PerglassesTokens.panelAmbientShadowOpacityLight),
                            radius: isDark
                                ? PerglassesTokens.panelAmbientShadowRadiusDark
                                : PerglassesTokens.panelAmbientShadowRadiusLight,
                            y: isDark
                                ? PerglassesTokens.panelAmbientShadowYDark
                                : PerglassesTokens.panelAmbientShadowYLight
                        )
                    shape
                        .fill(Color.black)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .allowsHitTesting(false)
            }
            .overlay(
                shape.strokeBorder(
                    isDark
                        ? Color.white.opacity(PerglassesTokens.panelRimOpacityDark)
                        : Color.black.opacity(PerglassesTokens.panelRimOpacityLight),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            )
    }
}

private struct ScopeOrbButton: View {
    let scope: PanelScope
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: scope.symbol)
                .font(.system(size: PerglassesTokens.panelOrbIconSize, weight: .medium))
                .foregroundStyle(selected ? .white : .primary)
                .frame(width: PerglassesTokens.panelCapsuleHeight, height: PerglassesTokens.panelCapsuleHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(
            AdaptiveGlassModifier(
                shape: Circle(),
                interactive: true,
                tint: selected ? Color.accentColor : nil
            )
        )
        .modifier(PanelSpotlightElevation(shape: Circle()))
        .help("\(scope.title) (\(scope.shortcutLabel))")
        .accessibilityLabel(scope.accessibilityTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

private struct WeakerExplainer: View {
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

struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = PerglassesTokens.panelSearchFontSize
    let placeholder: String
    var onMake: (NSTextField) -> Void = { _ in }
    var onFocus: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingField()
        field.onFocus = onFocus
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.alignment = .natural
        field.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(L10n.tr("Search"))
        onMake(field)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let height = PerglassesTokens.panelSearchFieldHeight
        if let width = proposal.width, width.isFinite {
            return CGSize(width: max(0, width), height: height)
        }
        return CGSize(width: PerglassesTokens.panelListWidth, height: height)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        (field as? FocusReportingField)?.onFocus = onFocus
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

final class FocusReportingField: NSTextField {
    var onFocus: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(true) }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus(false)
    }
}

struct FileDragArea: NSViewRepresentable {
    let urls: [URL]
    var openTitle = "Open"
    var canAct: () -> Bool = { true }
    let onClick: () -> Void
    let onOpen: () -> Void

    init(url: URL, openTitle: String = "Open", canAct: @escaping () -> Bool = { true }, onClick: @escaping () -> Void, onOpen: @escaping () -> Void) {
        self.urls = [url]
        self.openTitle = openTitle
        self.canAct = canAct
        self.onClick = onClick
        self.onOpen = onOpen
    }

    init(urls: [URL], openTitle: String = "Open", canAct: @escaping () -> Bool = { true }, onClick: @escaping () -> Void, onOpen: @escaping () -> Void) {
        self.urls = urls
        self.openTitle = openTitle
        self.canAct = canAct
        self.onClick = onClick
        self.onOpen = onOpen
    }

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.urls = urls
        view.openTitle = openTitle
        view.canAct = canAct
        view.onClick = onClick
        view.onOpen = onOpen
    }
}

final class FileDragView: NSView, NSDraggingSource {
    var urls: [URL] = []
    var openTitle = "Open"
    var canAct: () -> Bool = { true }
    var onClick: () -> Void = {}
    var onOpen: () -> Void = {}
    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    nonisolated override func isAccessibilityElement() -> Bool { false }
    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }

    override func mouseDown(with event: NSEvent) {
        guard canAct() else {
            mouseDownEvent = nil
            return
        }
        if event.clickCount == 2 {
            mouseDownEvent = nil
            onOpen()
        } else {
            mouseDownEvent = event
            onClick()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard canAct(), let down = mouseDownEvent, !urls.isEmpty else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy > PerglassesTokens.dragThresholdSquared else { return }
        mouseDownEvent = nil
        let point = convert(down.locationInWindow, from: nil)
        let side = PerglassesTokens.dragImageSide
        let dragItems: [NSDraggingItem] = urls.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let image = Thumbnails.shared.cached(url, side: ThumbnailView.side) ?? NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
                                  contents: image)
            return item
        }
        beginDraggingSession(with: dragItems, event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canAct(), let url = urls.first else { return nil }
        onClick()
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(openTitle) { [canAct, onOpen] in
            guard canAct() else { return }
            onOpen()
        })
        menu.addItem(ActionMenuItem(L10n.tr("Show in Finder")) { [canAct, urls] in
            guard canAct() else { return }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L10n.tr("Copy")) { [canAct, urls] in
            guard canAct() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
        })
        menu.addItem(ActionMenuItem(L10n.tr("Copy Path")) { [canAct] in
            guard canAct() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        })
        return menu
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }
}

private struct LargeTypeCardView: View {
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

private struct CodeHint: View {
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
