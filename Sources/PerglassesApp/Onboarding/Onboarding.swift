import AppKit
import PerglassesCore
import Observation
import SwiftUI

/// First launch, in four steps: what Perglasses does, which folders to search (with how long the first pass takes), the
/// hotkey (try it), and done; a fifth, code search, when there are folders with code on the Mac (it stays off unless
/// you turn it on there). The model downloads from Get Started on, shown at the bottom of every later step, and
/// the chosen folders start indexing as soon as you continue past them.
final class OnboardingController: NSObject, NSWindowDelegate {
    let state: OnboardingState
    private unowned let app: AppController
    private var window: NSWindow?

    init(app: AppController) {
        self.app = app
        state = OnboardingState(app: app)
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        let window = self.window ?? makeWindow()
        app.present(window)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: OnboardingView.size.width,
                                                  height: OnboardingView.size.height),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = L10n.tr("Welcome to Perglasses")
        window.isReleasedWhenClosed = false
        window.delegate = self
        state.close = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: OnboardingView(state: state).appLayoutDirection())
        host.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        window.contentView = host
        window.center()
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        state.leaving()
        window?.contentView = nil
        window = nil
        app.onboardingClosed()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }
}

@Observable
final class OnboardingState {
    enum Step: Int, CaseIterable {
        case welcome, folders, code, shortcut, permissions, ready
    }

    var demoPermissionsActiveSlot: PerglassesPermissionID?

    private(set) var step = Step.welcome
    /// The folders to search, with their estimates and subfolders; applied on Continue.
    let folders: FolderChoices
    /// Code search's folders, offered when the Mac has folders with code (`CodeFolders`); applied on Continue when
    /// `searchCode` is on.
    let codeFolders: FolderChoices
    var searchCode = false {
        didSet { if searchCode { codeFolders.startEstimates() } }
    }
    /// You pressed the hotkey on the shortcut step.
    private(set) var hotkeyWorked = false
    var launchAtLogin: Bool
    var indexOnBattery: Bool
    /// File types to skip as typed ("heic, txt"): applied on Return, and on Continue (a click there doesn't end the
    /// field's editing).
    var skippedTypesText: String
    @ObservationIgnored let app: AppController
    @ObservationIgnored var close: () -> Void = {}

    init(app: AppController) {
        self.app = app
        let settings = app.model.settings
        let candidates = Self.candidates()
        let chosen = settings.roots
        let selection = FolderSelection(chosen: (chosen.isEmpty ? candidates : chosen).map(\.path),
                                        skipped: settings.excludedFolders.map(\.path))
        // A chosen subfolder of a folder listed shows in that folder's list, not as a folder of its own.
        let others = chosen.filter { root in
            !candidates.contains { $0.path == root.path || $0.path == FolderSelection.parent(root.path) }
        }
        folders = FolderChoices(rows: candidates + others, selection: selection, types: settings.excludedTypes)
        let codeCandidates = CodeFolders.candidates(searched: [])
        codeFolders = FolderChoices(rows: codeCandidates,
                                    selection: FolderSelection(chosen: settings.codeRoots.isEmpty
                                                                   ? codeCandidates.map(\.path)
                                                                   : settings.codeRoots.map(\.path)),
                                    types: [], code: true)
        searchCode = !settings.codeRoots.isEmpty
        launchAtLogin = app.launchesAtLogin || app.suggestsLaunchAtLogin
        indexOnBattery = settings.indexOnBattery
        skippedTypesText = settings.excludedTypes.joined(separator: ", ")
    }

    var model: AppModel { app.model }
    var download: ModelDownload { app.download }

    /// The steps this Mac gets: code search's only when there's code to offer.
    var steps: [Step] {
        Step.allCases.filter { $0 != .code || !codeFolders.rows.isEmpty }
    }

    /// The folders it offers: the usual home folders that exist, or `-onboardingLocations a:b:c` (tests point it at
    /// the testbed, never at real folders).
    static func candidates() -> [URL] {
        if let list = UserDefaults.standard.string(forKey: "onboardingLocations") {
            return list.split(separator: ":").map { AppSettings.folderURL(String($0)) }
        }
        // A dev or test run (its own defaults suite) never offers, and so never estimates, the real home folders.
        if UserDefaults.standard.string(forKey: "defaultsSuite") != nil {
            log("onboarding: no -onboardingLocations in a dev run, so no folders are offered")
            return []
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]
            .map { AppSettings.folderURL(home.appendingPathComponent($0).path) }
            .filter(AppSettings.isFolder)
    }

    // MARK: Steps

    func next() {
        switch step {
        case .welcome:
            download.start()   // the go-ahead for the one download
            go(to: .folders)
        case .folders:
            // Indexing starts now (file names first; meaning once the model is in), while you set up the rest.
            folders.setTypes(skippedTypesText)
            app.applyFolders(folders.roots, excluded: folders.skipped, types: folders.types)
            go(to: steps.contains(.code) ? .code : .shortcut)
        case .code:
            if searchCode, !codeFolders.roots.isEmpty {
                app.applyCodeFolders(codeFolders.roots, excluded: codeFolders.skipped)
            } else if !searchCode, model.hasCode {
                app.applyCodeFolders([], excluded: [])
            }
            go(to: .shortcut)
        case .shortcut:
            go(to: .permissions)
        case .permissions:
            go(to: .ready)
        case .ready:
            finish()
        }
    }

    func back() {
        guard let index = steps.firstIndex(of: step), index > 0 else { return }
        go(to: steps[index - 1])
    }

    func go(to step: Step) {
        self.step = step
        app.hotkeyTester = step == .shortcut ? { [weak self] in self?.hotkeyWorked = true } : nil
        if step == .folders { folders.startEstimates() }
    }

    func finish() {
        if indexOnBattery != model.settings.indexOnBattery { app.setIndexOnBattery(indexOnBattery) }
        if launchAtLogin != app.launchesAtLogin { _ = app.setLaunchAtLogin(launchAtLogin) }
        log("onboarding: done (\(model.settings.roots.count) folders, login item \(launchAtLogin ? "on" : "off"))")
        close()
    }

    /// The window is closing (Done or its close button).
    func leaving() {
        app.hotkeyTester = nil
    }

    // MARK: Folders (applied on Continue, from the first pass on; Settings has the same for later)

    func addFolders(from window: NSWindow?) {
        app.pickFolders(for: window) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.folders.add(picked)
        }
    }

    func skipFolders(from window: NSWindow?) {
        app.pickFolders(for: window, prompt: L10n.tr("Skip")) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.folders.skip(picked)
        }
    }

    /// The step has what it needs to be drawn (debug snapshots wait for this).
    var isLoaded: Bool {
        switch step {
        case .folders: folders.estimatesDone
        case .code: !searchCode || codeFolders.estimatesDone
        default: true
        }
    }

    func addCodeFolders(from window: NSWindow?) {
        app.pickFolders(for: window) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.codeFolders.add(picked)
        }
    }
}

// MARK: Views

struct OnboardingView: View {
    static let size = CGSize(width: PerglassesTokens.onboardingWidth, height: PerglassesTokens.onboardingHeight)
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch state.step {
                case .welcome: WelcomeStep()
                case .folders: FoldersStep(state: state)
                case .code: CodeStep(state: state)
                case .shortcut: ShortcutStep(state: state)
                case .permissions:
                    GuidedPermissionsView(
                        permissionCenter: state.app.permissions,
                        mode: .embeddedOnboarding,
                        demoActiveSlot: state.demoPermissionsActiveSlot
                    )
                case .ready: ReadyStep(state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.step == .welcome ? .center : .top)
            .padding(.horizontal, PerglassesTokens.onboardingHorizontalPadding)
            .padding(.top, PerglassesTokens.onboardingTopPadding)
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(alignment: .top) {
            // A soft blue glow behind the top of each step, from the icon's colors.
            Brand.wash
                .frame(height: PerglassesTokens.onboardingGlowHeight)
                .mask(LinearGradient(colors: [.black.opacity(PerglassesTokens.onboardingGlowOpacity), .clear],
                                     startPoint: .top, endPoint: .bottom))
                .ignoresSafeArea()
        }
    }

    private var footer: some View {
        HStack(spacing: PerglassesTokens.onboardingFooterSpacing) {
            StepDots(current: state.steps.firstIndex(of: state.step) ?? 0, count: state.steps.count)
            if state.step != .welcome {
                DownloadStatus(download: state.download)
            }
            Spacer(minLength: PerglassesTokens.onboardingFooterSpacerMin)
            if state.step == .folders || state.step == .code && state.searchCode {
                Text(state.step == .code ? codeSummary : foldersSummary)
                    .font(.system(size: PerglassesTokens.fontSubhead))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if state.step != .welcome, state.step != .ready {
                Button(L10n.tr("Back")) { state.back() }
            }
            Button(continueTitle) { state.next() }
                .keyboardShortcut(.defaultAction)
                .disabled(state.step == .folders && state.folders.roots.isEmpty)
        }
        .controlSize(.large)
        .padding(.horizontal, PerglassesTokens.onboardingFooterHorizontalPadding)
        .frame(height: PerglassesTokens.onboardingFooterHeight)
    }

    private var continueTitle: String {
        switch state.step {
        case .welcome: L10n.tr("Get Started")
        case .folders: state.folders.roots.isEmpty ? L10n.tr("Continue") : L10n.tr("Start Indexing")
        case .code: L10n.tr("Continue")
        case .shortcut: L10n.tr("Continue")
        case .permissions: L10n.tr("Continue")
        case .ready: L10n.tr("Done")
        }
    }

    private var codeSummary: String {
        guard !state.codeFolders.roots.isEmpty else { return L10n.tr("Check the folders with your code") }
        guard state.codeFolders.estimatesDone else { return L10n.tr("Looking at your code…") }
        let seconds = state.codeFolders.totalSeconds
        let time = seconds < 1 ? L10n.tr("Under a second") : L10n.fmt("About %@", roughDuration(seconds))
        return L10n.fmt("%@, %@", time, roughBytes(state.codeFolders.totalBytes))
    }

    private var foldersSummary: String {
        guard !state.folders.roots.isEmpty else { return L10n.tr("Choose at least one folder") }
        guard state.folders.estimatesDone else { return L10n.tr("Looking at your folders…") }
        return L10n.fmt("First pass: about %@", roughDuration(state.folders.totalSeconds))
    }
}

private struct StepDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: PerglassesTokens.onboardingStepDotSpacing) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current
                        ? Color.primary.opacity(PerglassesTokens.onboardingStepDotActiveOpacity)
                        : Color.primary.opacity(PerglassesTokens.onboardingStepDotInactiveOpacity))
                    .frame(width: PerglassesTokens.onboardingStepDotSize, height: PerglassesTokens.onboardingStepDotSize)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.fmt("Step %lld of %lld", current + 1, count))
    }
}

/// The model download, inline: indeterminate before first bytes, then linear bar with "% · MB · speed · ETA", then "Model ready".
struct DownloadStatus: View {
    let download: ModelDownload

    var body: some View {
        HStack(spacing: PerglassesTokens.onboardingDownloadSpacing) {
            switch download.phase {
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(L10n.tr("Model ready"))
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).lineLimit(1)
                Button(L10n.tr("Try Again")) { download.start() }.controlSize(.small)
                Button(L10n.tr("Use Files…")) { download.chooseFiles(for: NSApp.keyWindow) }
                    .controlSize(.small)
                    .help(L10n.tr("Downloaded the model's two files somewhere else? Choose them here."))
            case .needed:
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text(L10n.tr("Model not downloaded"))
                Button(L10n.tr("Download Model")) { download.start() }
                    .controlSize(.small)
                    .disabled(download.isActive)
            case .downloading:
                if download.isIndeterminate {
                    ProgressView()
                        .controlSize(.small)
                    Text(download.progressText)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    VStack(alignment: .leading, spacing: PerglassesTokens.onboardingFeatureTextSpacing) {
                        ProgressView(value: download.fraction)
                            .controlSize(.small)
                            .frame(width: PerglassesTokens.onboardingDownloadBarWidth)
                        Text(download.progressText)
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            case .verifying, .retrying:
                ProgressView()
                    .controlSize(.small)
                Text(download.progressText)
                    .lineLimit(1)
            }
        }
        .font(.system(size: PerglassesTokens.fontSubhead))
        .foregroundStyle(.secondary)
    }
}

private struct WelcomeStep: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: PerglassesTokens.onboardingWelcomeIconSize, height: PerglassesTokens.onboardingWelcomeIconSize)
                .shadow(color: Brand.indigo.opacity(PerglassesTokens.onboardingWelcomeShadowOpacity),
                        radius: PerglassesTokens.onboardingWelcomeShadowRadius,
                        y: PerglassesTokens.onboardingWelcomeShadowY)
            Text("Perglasses")
                .font(.system(size: PerglassesTokens.fontOnboardingHero, weight: .bold))
                .padding(.top, PerglassesTokens.onboardingWelcomeTitleTop)
            Text(L10n.tr("Find files by what’s inside."))
                .font(.system(size: PerglassesTokens.fontTitle3Medium))
                .foregroundStyle(.secondary)
                .padding(.top, PerglassesTokens.onboardingWelcomeSubtitleTop)
            VStack(alignment: .leading, spacing: PerglassesTokens.onboardingWelcomeFeaturesSpacing) {
                Feature(symbol: "camera.viewfinder", title: L10n.tr("Screenshots and photos"),
                        example: L10n.tr("“that payment error”, “the zebra”, “whiteboard from Tuesday”"))
                Feature(symbol: "doc.text", title: L10n.tr("PDFs and documents"),
                        example: L10n.tr("“the clause about pets in the lease”, “flight receipt”"))
                Feature(symbol: "waveform", title: L10n.tr("Moments inside audio and video"),
                        example: L10n.tr("“where they talk about sleep”, “the part with the drums”"))
            }
            .padding(.top, PerglassesTokens.onboardingWelcomeFeaturesTop)
            HStack(alignment: .top, spacing: PerglassesTokens.onboardingWelcomeLockSpacing) {
                Image(systemName: "lock.shield")
                    .font(.system(size: PerglassesTokens.fontTitle3))
                    .foregroundStyle(.secondary)
                    .frame(width: PerglassesTokens.onboardingWelcomeLockIconWidth)
                Text(L10n.tr("Everything is indexed and searched on this Mac. Perglasses downloads its AI model (865 MB) once; after that it works offline, and nothing you index ever leaves your Mac. Next, Perglasses looks through your usual folders to say how long each would take; nothing is indexed until you choose."))
                    .font(.system(size: PerglassesTokens.fontSubhead))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, PerglassesTokens.onboardingWelcomeLockTop)
            .frame(maxWidth: PerglassesTokens.onboardingFeatureMaxWidth, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, PerglassesTokens.onboardingWelcomeBottomPadding)
    }
}

private struct Feature: View {
    let symbol: String
    let title: String
    let example: String

    var body: some View {
        HStack(spacing: PerglassesTokens.onboardingFeatureSpacing) {
            Image(systemName: symbol)
                .font(.system(size: PerglassesTokens.fontTitle3Medium, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: PerglassesTokens.onboardingFeatureBadgeSize, height: PerglassesTokens.onboardingFeatureBadgeSize)
                .background(RoundedRectangle(cornerRadius: PerglassesTokens.onboardingFeatureCornerRadius, style: .continuous)
                    .fill(Brand.tile))
            VStack(alignment: .leading, spacing: PerglassesTokens.onboardingFeatureTextSpacing) {
                Text(title).font(.system(size: PerglassesTokens.fontBodyPlus, weight: .semibold))
                Text(example).font(.system(size: PerglassesTokens.fontSubhead)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: PerglassesTokens.onboardingFeatureMaxWidth, alignment: .leading)
    }
}

struct StepTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.onboardingStepTitleSpacing) {
            Text(title).font(.system(size: PerglassesTokens.fontLargeTitle, weight: .bold))
            Text(subtitle)
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FoldersStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.onboardingFoldersSpacing) {
            StepTitle(title: L10n.tr("What should Perglasses search?"),
                      subtitle: L10n.tr("Pick folders, or open one to pick some of its subfolders. You can change this anytime in Settings."))
            ScrollView {
                VStack(spacing: PerglassesTokens.folderListSpacing) {
                    FolderList(choices: state.folders, addTitle: L10n.tr("Add Folder…")) {
                        state.addFolders(from: NSApp.keyWindow)
                    }
                    SkipChoices(state: state)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack(alignment: .top, spacing: PerglassesTokens.onboardingSkipRowSpacing) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(L10n.tr("macOS will ask before Perglasses can read folders like Desktop, Documents and Downloads. Perglasses only reads files: it never changes, moves or uploads them."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: PerglassesTokens.fontCaption))
            .foregroundStyle(.secondary)
            .padding(.bottom, PerglassesTokens.onboardingFoldersBottomPadding)
        }
    }
}

/// Folders and file types to leave out, before the first pass reads anything. Folded away unless something is set.
private struct SkipChoices: View {
    @Bindable var state: OnboardingState
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: PerglassesTokens.onboardingSkipSpacing) {
                ForEach(state.folders.selection.effectiveSkips, id: \.self) { folder in
                    HStack(spacing: PerglassesTokens.onboardingSkipRowSpacing) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: folder))
                            .resizable()
                            .frame(width: PerglassesTokens.onboardingSkipRowIconSize,
                                   height: PerglassesTokens.onboardingSkipRowIconSize)
                        Text(verbatim: tildePath(folder)).lineLimit(1).truncationMode(.middle).ltrPinned()
                        Spacer()
                        Button {
                            state.folders.unskip(folder)
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("Search this folder again"))
                    }
                    .font(.system(size: PerglassesTokens.fontSubhead))
                }
                Button {
                    state.skipFolders(from: NSApp.keyWindow)
                } label: {
                    Label(L10n.tr("Skip a Folder…"), systemImage: "plus")
                }
                .controlSize(.small)
                HStack(spacing: PerglassesTokens.onboardingSkipRowSpacing) {
                    Text(L10n.tr("File types"))
                    TextField(L10n.tr("Extensions"), text: $state.skippedTypesText, prompt: Text(verbatim: L10n.tr("e.g. heic, txt")))
                        .labelsHidden()
                        .controlSize(.small)
                        .onSubmit { state.folders.setTypes(state.skippedTypesText) }
                }
                .font(.system(size: PerglassesTokens.fontSubhead))
                Text(L10n.tr("Code, keys, certificates, hidden folders, app bundles and caches are always skipped."))
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, PerglassesTokens.onboardingSkipTopPadding)
            .padding(.leading, PerglassesTokens.onboardingSkipLeadingPadding)
        } label: {
            Text(L10n.tr("Skip some folders or file types"))
                .font(.system(size: PerglassesTokens.fontSubhead, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, PerglassesTokens.onboardingSkipHorizontalPadding)
        .padding(.top, PerglassesTokens.onboardingSkipOuterTopPadding)
        .onAppear {
            expanded = !state.folders.selection.effectiveSkips.isEmpty || !state.folders.types.isEmpty
        }
    }
}

/// Code search, if you want it: a switch (off until you turn it on), then the folders with code, each opening to its
/// repos with how long reading them takes and the room their index needs, and the editor results open in.
private struct CodeStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.onboardingCodeSpacing) {
            StepTitle(title: L10n.tr("Search your code too?"),
                      subtitle: L10n.tr("Perglasses can find code by what it does: type code: in the search panel, as in “code: retry with backoff”. It gets an index of its own and never shows up in other searches. You can turn it on later in Settings → Code."))
            SwitchRow(title: L10n.tr("Search my code"), detail: L10n.tr("Off unless you turn it on."), isOn: $state.searchCode)
                .padding(PerglassesTokens.onboardingCodePadding)
                .background(RoundedRectangle(cornerRadius: PerglassesTokens.onboardingCodeCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(PerglassesTokens.onboardingCardFillOpacity)))
            if state.searchCode {
                ScrollView {
                    VStack(spacing: PerglassesTokens.folderListSpacing) {
                        FolderList(choices: state.codeFolders, addTitle: L10n.tr("Add Folder…")) {
                            state.addCodeFolders(from: NSApp.keyWindow)
                        }
                        CodeFolderNote().padding(.top, PerglassesTokens.onboardingCodeNoteTopPadding)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack {
                    Text(L10n.tr("Open code in"))
                    Picker(L10n.tr("Open code in"), selection: Binding(get: { CodeEditor.chosen(state.model.settings.codeEditor).id },
                                                              set: { state.app.setCodeEditor($0) })) {
                        ForEach(CodeEditor.installed) { editor in Text(editor.name).tag(editor.id) }
                        Text(CodeEditor.defaultApp.name).tag(CodeEditor.defaultApp.id)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                }
                .font(.system(size: PerglassesTokens.fontSubhead))
                .padding(.bottom, PerglassesTokens.onboardingCodePickerBottomPadding)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ShortcutStep: View {
    let state: OnboardingState
    @State private var handoffStatus: SpotlightHandoff.Status = .available
    @State private var waitingForHandoff = false

    var body: some View {
        VStack(spacing: 0) {
            StepTitle(title: L10n.tr("Open Perglasses from anywhere"),
                      subtitle: L10n.tr("Press the shortcut in any app, describe what you're looking for, and press Return."))
            ShortcutRecorder(combo: state.model.hotkey, apply: { combo in
                let problem = state.app.setHotkey(combo)
                if problem == nil {
                    handoffStatus = SpotlightHandoff.status(currentHotkey: state.model.hotkey)
                    waitingForHandoff = false
                }
                return problem
            }, listening: { state.app.hotkeyRecording($0) })
                .padding(.top, PerglassesTokens.onboardingShortcutTopPadding)
            Group {
                if state.hotkeyWorked {
                    Label(L10n.tr("That's it. It works from any app."), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if let hotkey = state.model.hotkey {
                    Text(L10n.fmt("Try it now: press %@.", L10n.ltr(hotkey.display)))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: PerglassesTokens.fontBody, weight: .medium))
            .padding(.top, PerglassesTokens.onboardingShortcutFeedbackTop)
            .animation(.default, value: state.hotkeyWorked)
            if handoffStatus != .claimedByPerglasses {
                HStack(spacing: PerglassesTokens.previewActionsSpacing) {
                    if handoffStatus == .available {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(L10n.tr("⌘Space is free"))
                            .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                            .foregroundStyle(.green)
                        Button(L10n.tr("Claim ⌘Space")) {
                            if let combo = KeyCombo("cmd+space"), state.app.setHotkey(combo) == nil {
                                waitingForHandoff = false
                                handoffStatus = SpotlightHandoff.status(currentHotkey: state.model.hotkey)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                    } else {
                        if waitingForHandoff {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                        }
                        Text(waitingForHandoff
                             ? L10n.tr("Untick Spotlight’s ⌘Space to claim automatically…")
                             : L10n.tr("Want ⌘Space? Disable Spotlight’s shortcut first."))
                            .font(.system(size: PerglassesTokens.fontCaption))
                            .foregroundStyle(.secondary)
                        Button(L10n.tr("Keyboard Shortcuts…")) {
                            waitingForHandoff = true
                            SpotlightHandoff.openKeyboardShortcutsSettings()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.top, PerglassesTokens.onboardingShortcutFeedbackTop)
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: PerglassesTokens.onboardingShortcutTipsSpacing) {
                    Text(L10n.tr("IN THE SEARCH PANEL"))
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                        .tracking(PerglassesTokens.onboardingShortcutTipsTracking)
                        .foregroundStyle(.secondary)
                    KeyTip(caps: ["↩"], text: L10n.tr("Open the file"))
                    KeyTip(caps: ["⌘", "↩"], text: L10n.tr("Show it in Finder"))
                    KeyTip(caps: ["Space"], text: L10n.tr("Quick Look, after arrowing to a result"))
                    KeyTip(caps: ["⌘", "C"], text: L10n.tr("Copy the file, to paste anywhere"))
                    KeyTip(caps: ["esc"], text: L10n.tr("Close"))
                }
                Spacer(minLength: 0)
            }
            .padding(PerglassesTokens.onboardingShortcutCardPadding)
            .background(RoundedRectangle(cornerRadius: PerglassesTokens.onboardingShortcutCardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(PerglassesTokens.onboardingCardFillOpacity)))
            .frame(maxWidth: PerglassesTokens.onboardingShortcutCardMaxWidth, alignment: .leading)
            .padding(.top, PerglassesTokens.onboardingShortcutCardTop)
        }
        .task {
            handoffStatus = SpotlightHandoff.status(currentHotkey: state.model.hotkey)
            while !Task.isCancelled {
                let delayMs = waitingForHandoff
                    ? PerglassesTokens.spotlightHandoffPollActiveMs
                    : PerglassesTokens.spotlightHandoffPollIdleMs
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { break }
                let next = SpotlightHandoff.status(currentHotkey: state.model.hotkey)
                handoffStatus = next
                if waitingForHandoff, next == .available, let combo = KeyCombo("cmd+space") {
                    if state.app.setHotkey(combo) == nil {
                        waitingForHandoff = false
                        handoffStatus = .claimedByPerglasses
                    }
                }
            }
        }
    }
}

private struct KeyTip: View {
    let caps: [String]
    let text: String

    var body: some View {
        HStack(spacing: PerglassesTokens.onboardingKeyTipSpacing) {
            Keycaps(caps: caps, size: PerglassesTokens.onboardingKeyTipCapSize)
                .frame(width: PerglassesTokens.onboardingKeyTipWidth, alignment: .leading)
            Text(text).font(.system(size: PerglassesTokens.fontSubhead))
        }
    }
}

private struct ReadyStep: View {
    @Bindable var state: OnboardingState

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: PerglassesTokens.fontOnboardingSeal))
                .foregroundStyle(Brand.gradient)
                .padding(.top, PerglassesTokens.onboardingReadySealTop)
            Text(L10n.tr("You're all set"))
                .font(.system(size: PerglassesTokens.fontOnboardingReady, weight: .bold))
                .padding(.top, PerglassesTokens.onboardingReadyTitleTop)
            Text(progressNote)
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: PerglassesTokens.onboardingFeatureMaxWidth)
                .padding(.top, PerglassesTokens.onboardingReadySubtitleTop)
            VStack(alignment: .leading, spacing: PerglassesTokens.onboardingReadyCardSpacing) {
                SwitchRow(title: L10n.tr("Open Perglasses when you log in"), detail: L10n.tr("So the shortcut always works."),
                          isOn: $state.launchAtLogin)
                Divider()
                SwitchRow(title: AppSettings.batteryTitle, detail: AppSettings.batteryDetail,
                          isOn: $state.indexOnBattery)
            }
            .padding(PerglassesTokens.onboardingReadyCardPadding)
            .background(RoundedRectangle(cornerRadius: PerglassesTokens.onboardingShortcutCardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(PerglassesTokens.onboardingCardFillOpacity)))
            .frame(maxWidth: PerglassesTokens.onboardingFeatureMaxWidth, alignment: .leading)
            .padding(.top, PerglassesTokens.onboardingReadyCardTop)
            HStack(spacing: PerglassesTokens.onboardingReadyNoteSpacing) {
                Image(systemName: "sparkle.magnifyingglass")
                Text(L10n.tr("Perglasses lives in the menu bar, which shows how indexing is going."))
            }
            .font(.system(size: PerglassesTokens.fontSubhead))
            .foregroundStyle(.secondary)
            .padding(.top, PerglassesTokens.onboardingReadyNoteTop)
        }
        .frame(maxWidth: .infinity)
    }

    private var progressNote: String {
        let seconds = state.folders.totalSeconds, later = state.folders.totalLaterSeconds
        let time = seconds > 0 ? L10n.fmt(" (about %@ on this Mac)", roughDuration(seconds)) : ""
        let rest = later >= 30 ? " " + L10n.fmt("Long PDFs and documents get their first pages in that time, and the rest afterwards (about %@ more).", roughDuration(later)) : ""
        if state.download.isReady {
            return L10n.fmt("Perglasses is reading your folders%@, newest files first. You can search right away; results fill in as it goes.", time) + rest
        }
        return L10n.fmt("Perglasses starts reading your folders%@ once the model has downloaded (%@). Until then, search finds files by name.", time, state.download.progressText) + rest
    }
}

/// A setting with a title, a line about it, and a switch on the right.
struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: PerglassesTokens.onboardingSwitchSpacing) {
            VStack(alignment: .leading, spacing: PerglassesTokens.onboardingSwitchTextSpacing) {
                Text(title).font(.system(size: PerglassesTokens.fontBody, weight: .medium))
                Text(detail)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
