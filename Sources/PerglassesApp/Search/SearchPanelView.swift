import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

/// Empty footer space can move the panel without intercepting its buttons.
private struct PanelDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            (window as? SearchPanelWindow)?.beginDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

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
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controller.contentHeightChanged($0) }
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
                placeholder: "",
                accessibilityLabel: searchAccessibilityLabel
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

    private var searchAccessibilityLabel: String {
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
            return controller.isCode ? L10n.tr("Search your code…") : L10n.tr("Search")
        }
    }

    private var resultsCard: some View {
        VStack(spacing: 0) {
            content
                .frame(maxHeight: .infinity)
            footer
        }
        .frame(width: PerglassesTokens.panelWidth, height: controller.resultsHeight)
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
                .padding(.top, PerglassesTokens.panelPreviewPadding)
                .padding(.horizontal, PerglassesTokens.panelPreviewPadding)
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
                    .frame(height: PerglassesTokens.panelFooterHeight)
                    .overlay(PanelDragHandle())
            } else {
                HStack(spacing: PerglassesTokens.launcherStatusPillSpacing) {
                    Text(statusText)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if controller.mode == .unified,
                       !controller.isCode,
                       controller.quickBrowseMode == nil || controller.quickBrowseMode == .files,
                       let pct = controller.model.sustainedIndexingPercent {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(L10n.fmt("Indexing %lld%%", pct))
                            .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(controller.model.statusLine)
                    }
                }
                Spacer(minLength: PerglassesTokens.panelEmptySpacing)
                    .frame(height: PerglassesTokens.panelFooterHeight)
                    .overlay(PanelDragHandle())
                if controller.shouldSuggestDeepSearch {
                    Button {
                        controller.promoteToDeepSearch()
                    } label: {
                        Label(L10n.tr("Deep Search"), systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help(L10n.tr("Promote to multi-hop Deep Search (⌥⌘D)"))
                }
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
            if controller.isCode, let pct = controller.model.sustainedCodeIndexingPercent {
                return L10n.fmt("Still reading code (%lld%%)", pct)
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

