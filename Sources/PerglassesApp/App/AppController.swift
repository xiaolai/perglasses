import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import ServiceManagement

/// Owns the app's parts (engine, model download, hotkey, panel, windows, menu) and carries out what they ask for:
/// new folders, a new hotkey, the login item, which window to show.
final class AppController {
    /// `-debugOffscreen YES`: windows and the panel are built and drawn but never shown, and the app never activates,
    /// so snapshot tests don't take the keyboard from whoever is using the Mac.
    static let offscreen = UserDefaults.standard.bool(forKey: "debugOffscreen")

    let model: AppModel
    let engine: Engine
    let download: ModelDownload
    let launcher: LauncherServices
    let control = ControlClient()
    let permissions = PerglassesPermissionCenter()
    let hotkeys = HotkeyCenter()
    let doubleTapMonitor = DoubleCommandTapMonitor()
    let updates: Updates
    private let power: PowerPolicy
    private let schedule: IndexSchedule
    private(set) var panel: SearchPanelController!
    private(set) var searchWindow: SearchWindowController!
    private(set) var settingsWindow: SettingsWindowController!
    private(set) var statusMenu: StatusMenuController!
    private(set) var onboarding: OnboardingController?
    private var observers: [NSObjectProtocol] = []
    /// Set while onboarding's shortcut step waits for you to try the hotkey: a press goes there, not to the panel.
    var hotkeyTester: (() -> Void)?

    init(settings: AppSettings) {
        L10n.configureBridges()
        let download = ModelDownload(folder: settings.modelsDirectory)
        let model = AppModel(settings: settings, download: download)
        var engineRef: Engine?
        let power = PowerPolicy(indexOnBattery: settings.indexOnBattery) { blocker in
            engineRef?.setBackfillBlocker(blocker)
        }
        log("power: \(PowerPolicy.onACPower() ? "AC" : "battery"), backfill \(power.blocker.map { "waits (\($0))" } ?? "may run")")
        let schedule = IndexSchedule(hours: settings.indexHoursOn ? settings.indexHours : nil) { until in
            engineRef?.setHeldUntil(until)
        }
        if let until = schedule.waitsUntil {
            log("schedule: indexing waits until \(until.formatted(date: .omitted, time: .shortened))")
        }
        var lastLoggedStatus = ""
        var lastLoggedProgressAt = Date.distantPast
        var lastLoggedProgressBucket = -1
        let engine = Engine(settings: settings, backfillBlocker: power.blocker,
                            heldUntil: schedule.waitsUntil) { status in
            let before = model.statusLine
            model.status = status
            let line = model.statusLine
            guard line != before else { return }
            let now = Date()
            let progressPercent: Int? = switch status.activity {
            case .indexing(let done, let total): total > 0 ? Int((Double(done) / Double(total) * 100).rounded(.down)) : 0
            case .finishing(let done, let total, _): total > 0 ? Int((Double(done) / Double(total) * 100).rounded(.down)) : 0
            case .idle:
                status.code.indexing.flatMap { $0.total > 0 ? Int((Double($0.done) / Double($0.total) * 100).rounded(.down)) : 0 }
            default: nil
            }
            if let pct = progressPercent {
                let bucket = pct / 5
                let kindTag: String = switch status.activity {
                case .indexing: "indexing"
                case .finishing: "finishing"
                default: "code"
                }
                if kindTag == lastLoggedStatus && bucket == lastLoggedProgressBucket && now.timeIntervalSince(lastLoggedProgressAt) < 10 {
                    return
                }
                lastLoggedStatus = kindTag
                lastLoggedProgressBucket = bucket
                lastLoggedProgressAt = now
            } else {
                lastLoggedStatus = line
                lastLoggedProgressBucket = -1
                lastLoggedProgressAt = now
            }
            log("status: \(line)")
        }
        engineRef = engine
        Estimates.indexDirectory = settings.indexDirectory
        self.download = download
        self.model = model
        self.power = power
        self.schedule = schedule
        self.engine = engine
        self.launcher = LauncherServices(settings: settings)
        let clipboardMonitor = self.launcher.clipboardMonitor
        FileDragView.defaultClipboardWriteHandler = {
            clipboardMonitor?.ignoreCurrentChange()
        }
        updates = Updates(model: model)
    }

    /// `showWindow`: opened by hand (not at login), so the search window comes up once the app is set up.
    func start(showWindow: Bool = false) {
        panel = SearchPanelController(app: self)
        searchWindow = SearchWindowController(app: self)
        settingsWindow = SettingsWindowController(app: self)
        statusMenu = StatusMenuController(model: model, control: control)
        statusMenu.onSearch = { [weak self] in self?.panel.show() }
        statusMenu.onOpenWindow = { [weak self] in self?.showSearchWindow() }
        statusMenu.onSettings = { [weak self] in self?.showSettings() }
        statusMenu.onChooseFolders = { [weak self] in self?.chooseFolders() }
        statusMenu.onPauseChanged = { [weak self] paused in self?.engine.setPaused(paused) }
        if updates.enabled {
            statusMenu.onCheckForUpdates = { [weak self] in self?.updates.checkNow() }
        }
        updates.onSessionEnded = { [weak self] in self?.windowClosed() }

        if let combo = KeyCombo(model.settings.hotkey) {
            let ok = hotkeys.register(id: "app.search", combo: combo) { [weak self] in
                guard let self else { return }
                if let hotkeyTester { hotkeyTester() } else { panel.toggle() }
            }
            model.hotkey = ok ? combo : nil
            log(model.hotkey == nil ? "hotkey \(combo.display) is taken by another app" : "hotkey \(combo.display)")
        } else {
            log("hotkey: can't read \"\(model.settings.hotkey)\" (try cmd+shift+space)")
        }

        doubleTapMonitor.onTrigger = { [weak self] in
            guard let self else { return }
            if let hotkeyTester { hotkeyTester() } else { panel.toggle() }
        }
        if model.settings.doubleTapCommandEnabled {
            doubleTapMonitor.start()
            log("hotkey: double-tap ⌘ enabled")
        }

        if let clipCombo = KeyCombo(model.settings.clipboardHotkey) {
            let ok = hotkeys.register(id: "app.clipboard", combo: clipCombo) { [weak self] in
                self?.panel.toggleClipboard()
            }
            model.clipboardHotkey = ok ? clipCombo : nil
            log(model.clipboardHotkey == nil
                ? "clipboard hotkey \(clipCombo.display) is taken by another app"
                : "clipboard hotkey \(clipCombo.display)")
        }
        launcher.onRecipeSearchRequest = { [weak self] query, kindRaw in
            guard let self else { return }
            let resolvedKind = kindRaw.flatMap { raw in
                ResultGroupKind.allCases.first { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }
            }
            self.showSearchWindow(query: query, kind: resolvedKind)
        }
        launcher.onPluginsHotReload = { [weak self] in
            self?.reloadDynamicHotkeys()
        }
        reloadDynamicHotkeys()
        launcher.start()
        control.start()
        permissions.attachControlClient(control)
        Task { await permissions.refresh(includeBroker: true) }

        Previews.shared.passage = { [engine] id, code in await engine.text(ofSegment: id, code: code) }
        CodeEditor.current = CodeEditor.chosen(model.settings.codeEditor)
        download.onReady = { [weak self] in self?.engine.modelArrived() }
        engine.start()
        let settings = model.settings
        if showWindow, !settings.onboarded, settings.roots.isEmpty {
            showOnboarding()
        } else {
            // Normal launch stays quietly in the menu bar tray; download starts if already onboarded/configured.
            if (settings.onboarded || !settings.roots.isEmpty), !download.isReady { download.start() }
            if showWindow { showSearchWindow() }
        }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil,
                                                                               queue: .main) { [weak self] note in
                let volume = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                MainActor.assumeIsolated { self?.volumeChanged(volume) }
            })
        }
    }

    /// A drive was connected or ejected: only a chosen folder on it (or one that's missing) is of interest.
    private func volumeChanged(_ volume: String?) {
        guard let volume else { return }
        let prefix = volume.hasSuffix("/") ? volume : volume + "/"
        let affected = model.settings.roots.contains { $0.path == volume || $0.path.hasPrefix(prefix) }
            || !model.status.missingRoots.isEmpty
        guard affected else { return }
        log("volume: \(volume) came or went")
        engine.volumesChanged()
    }

    // MARK: Folders

    /// The folders to index from now on, and those to skip in them (and the file types, when given); the engine
    /// follows without a relaunch. A folder another chosen one already searches is dropped (its files would be found
    /// twice), and so is a skip with nothing around it to skip from (`FolderSelection`).
    func applyFolders(_ roots: [URL], excluded: [URL]? = nil, types: [String]? = nil) {
        let selection = FolderSelection(chosen: roots.map { AppSettings.folderURL($0.path).path },
                                        skipped: (excluded ?? model.settings.excludedFolders).map(\.path))
        let roots = selection.folders.map(AppSettings.folderURL)
        let excluded = selection.effectiveSkips.map(AppSettings.folderURL)
        let types = types ?? model.settings.excludedTypes
        if roots.count < selection.chosen.count {
            log("folders: \(selection.chosen.count - roots.count) inside another chosen folder, already covered")
        }
        let settings = model.settings
        guard roots != settings.roots || excluded != settings.excludedFolders || types != settings.excludedTypes
        else { return }
        AppSettings.save(roots: roots)
        AppSettings.save(excludedFolders: excluded)
        AppSettings.save(excludedTypes: types)
        model.settings.roots = roots
        model.settings.excludedFolders = excluded
        model.settings.excludedTypes = types
        engine.setFolders(roots: roots, excluded: excluded, excludedTypes: types)
    }

    func removeFolder(_ root: URL) {
        applyFolders(model.settings.roots.filter { $0.path != root.path })
    }

    func setExcluded(_ folders: [URL]) {
        AppSettings.save(excludedFolders: folders)
        model.settings.excludedFolders = folders
        engine.setFolders(roots: model.settings.roots, excluded: folders, excludedTypes: model.settings.excludedTypes)
    }

    /// File extensions never to index ("heic, .txt"); files of those types already indexed leave the index.
    func setExcludedTypes(_ text: String) {
        let types = IndexOptions.extensions(text).sorted()
        guard types != model.settings.excludedTypes else { return }
        AppSettings.save(excludedTypes: types)
        model.settings.excludedTypes = types
        engine.setFolders(roots: model.settings.roots, excluded: model.settings.excludedFolders, excludedTypes: types)
    }

    // MARK: Code search

    /// The code folders from now on (none turns code search off and deletes the code index), and those skipped in
    /// them, by `FolderSelection`'s rule.
    func applyCodeFolders(_ roots: [URL], excluded: [URL]) {
        let selection = FolderSelection(chosen: roots.map { AppSettings.folderURL($0.path).path },
                                        skipped: excluded.map(\.path))
        let roots = selection.folders.map(AppSettings.folderURL)
        let excluded = selection.effectiveSkips.map(AppSettings.folderURL)
        guard roots != model.settings.codeRoots || excluded != model.settings.codeExcluded else { return }
        AppSettings.save(codeRoots: roots, excluded: excluded)
        model.settings.codeRoots = roots
        model.settings.codeExcluded = excluded
        engine.setCodeFolders(roots: roots, excluded: excluded)
    }

    func removeCodeFolder(_ root: URL) {
        applyCodeFolders(model.settings.codeRoots.filter { $0.path != root.path },
                         excluded: model.settings.codeExcluded.filter { !FolderSelection.isInside($0.path, root.path) })
    }

    /// The editor code results open in (a bundle id; "" for each file's default app).
    func setCodeEditor(_ id: String) {
        AppSettings.save(codeEditor: id)
        model.settings.codeEditor = id
        CodeEditor.current = CodeEditor.chosen(id)
        log("code results open in \(CodeEditor.current.name)")
    }

    func setIndexOnBattery(_ on: Bool) {
        AppSettings.save(indexOnBattery: on)
        model.settings.indexOnBattery = on
        power.setIndexOnBattery(on)
    }

    func setSpotlightFallbackEnabled(_ enabled: Bool) {
        AppSettings.save(spotlightFallbackEnabled: enabled)
        model.settings.spotlightFallbackEnabled = enabled
        engine.setSpotlightFallbackEnabled(enabled)
        log("spotlight whole-Mac metadata search: \(enabled ? "on" : "off")")
    }

    func setMenuBarSearchEnabled(_ enabled: Bool) {
        AppSettings.save(menuBarSearchEnabled: enabled)
        model.settings.menuBarSearchEnabled = enabled
        launcher.setMenuBarSearchEnabled(enabled)
        log("active-app menu bar search: \(enabled ? "on" : "off")")
    }

    func quickKeyConflictMessage(
        for alias: String,
        excludingWorkflowID: String? = nil,
        excludingShortcutName: String? = nil
    ) -> String? {
        launcher.pluginStore.quickKeyConflict(
            for: alias,
            excludingWorkflowID: excludingWorkflowID,
            shortcutQuickKeys: launcher.shortcutsCatalog.quickKeys,
            excludingShortcutName: excludingShortcutName
        )
    }

    /// "Index only at set hours": on or off, and the hours (kept while it's off).
    func setIndexHours(on: Bool, hours: IndexHours) {
        AppSettings.save(indexHoursOn: on, hours: hours)
        model.settings.indexHoursOn = on
        model.settings.indexHours = hours
        schedule.setHours(on ? hours : nil)
    }

    /// Asks for folders with the standard open panel (as a sheet when there's a window).
    func pickFolders(
        for window: NSWindow?,
        prompt: String = "Add",
        message: String = "Choose folders for Perglasses to search.",
        then done: @escaping ([URL]) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = prompt
        panel.message = message
        let finish = { (response: NSApplication.ModalResponse) in
            done(response == .OK ? panel.urls.map { AppSettings.folderURL($0.path) } : [])
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// No folders yet: onboarding if it never ran, else Settings' folder list with Add Folders open.
    func chooseFolders() {
        guard model.settings.onboarded else { return showOnboarding() }
        showSettings(.indexing)
        settingsWindow.addFolders()
    }

    /// Settings → Folders & Code with its code folders' sheet open.
    func chooseCodeFolders() {
        showSettings(.indexing)
        settingsWindow.addCodeFolders()
    }

    // MARK: Hotkey

    /// Nil when `combo` is now the hotkey, else why it can't be.
    func setHotkey(_ combo: KeyCombo) -> String? {
        if let conflict = combo.systemConflict { return conflict }
        if let owner = hotkeys.ownerID(of: combo, excluding: "app.search") {
            return L10n.fmt("%@ is already assigned to %@", L10n.ltr(combo.display), owner)
        }
        let ok = hotkeys.register(id: "app.search", combo: combo) { [weak self] in
            guard let self else { return }
            if let hotkeyTester { hotkeyTester() } else { panel.toggle() }
        }
        guard ok else { return L10n.fmt("Another app is using %@", L10n.ltr(combo.display)) }
        AppSettings.save(hotkey: combo.spec)
        model.settings.hotkey = combo.spec
        model.hotkey = combo
        log("hotkey: \(combo.display)")
        return nil
    }

    /// Nil when `combo` is now the Unified Clipboard & Snippets hotkey, else why it can't be.
    func setClipboardHotkey(_ combo: KeyCombo) -> String? {
        if combo.spec == "cmd+space", let conflict = combo.systemConflict { return conflict }
        if let owner = hotkeys.ownerID(of: combo, excluding: "app.clipboard") {
            return L10n.fmt("%@ is already assigned to %@", L10n.ltr(combo.display), owner)
        }
        let ok = hotkeys.register(id: "app.clipboard", combo: combo) { [weak self] in
            self?.panel.toggleClipboard()
        }
        guard ok else { return L10n.fmt("Another app is using %@", L10n.ltr(combo.display)) }
        AppSettings.save(clipboardHotkey: combo.spec)
        model.settings.clipboardHotkey = combo.spec
        model.clipboardHotkey = combo
        log("clipboard hotkey: \(combo.display)")
        return nil
    }

    /// Re-registers all dynamic global hotkeys for `.pgflow` workflows, Plugin Packs, and legacy Snippets/Actions.
    func reloadDynamicHotkeys() {
        // 0. Clipboard Pack Hotkey
        if launcher.pluginStore.isPackEnabled(.clipboard),
           let clipCombo = KeyCombo(model.settings.clipboardHotkey) {
            let ok = hotkeys.register(id: "app.clipboard", combo: clipCombo) { [weak self] in
                self?.panel.toggleClipboard()
            }
            model.clipboardHotkey = ok ? clipCombo : nil
        } else {
            hotkeys.unregister(id: "app.clipboard")
            model.clipboardHotkey = nil
        }

        var claimedSpecs: Set<String> = [model.settings.hotkey.lowercased()]
        if let clipSpec = model.clipboardHotkey?.spec.lowercased() {
            claimedSpecs.insert(clipSpec)
        }

        // 1. Personal `.pgflow` Workflows (`workflows/*.pgflow`)
        var flowBindings: [(id: String, combo: KeyCombo, action: () -> Void)] = []
        for flow in launcher.pluginStore.workflows where flow.enabled && launcher.pluginStore.isTrusted(flow) {
            guard let spec = flow.trigger.hotkey, let combo = KeyCombo(spec) else { continue }
            guard claimedSpecs.insert(combo.spec.lowercased()).inserted else { continue }
            let recipe = launcher.pluginStore.approvedRecipeIR(for: flow)
            flowBindings.append((id: flow.id, combo: combo, action: { [weak self] in
                guard let self else { return }
                let ctx = ContextPacket.captureLive(provenance: self.launcher.provenance)
                if recipe.computedTier() >= .t2DestructiveOrExternal {
                    self.panel.presentRecipeConfirmation(recipe, context: ctx)
                    return
                }
                let token = self.launcher.gestureIssuer.issue(forRecipeID: recipe.id)
                Task {
                    do {
                        let report = try await self.launcher.recipeExecutor.execute(recipe: recipe, context: ctx, token: token)
                        log("pgflow \(flow.id): completed \(report.stepsExecuted) step(s)")
                    } catch {
                        log("pgflow \(flow.id): execution failed")
                    }
                }
            }))
        }
        _ = hotkeys.replaceAll(prefix: "pgflow:", bindings: flowBindings)

        // 2. Hotkey Snippets (`snippets.json`)
        var snippetBindings: [(id: String, combo: KeyCombo, action: () -> Void)] = []
        if launcher.pluginStore.isPackEnabled(.clipboard) {
            for snippet in launcher.dataStore.snippets {
                guard let spec = snippet.hotkey, let combo = KeyCombo(spec) else { continue }
                guard claimedSpecs.insert(combo.spec.lowercased()).inserted else { continue }
                snippetBindings.append((id: snippet.id, combo: combo, action: { [weak self] in
                    guard let self else { return }
                    self.launcher.autoPaste.pasteText(
                        snippet.content,
                        autoPaste: snippet.autoPaste,
                        clipboardMonitor: self.launcher.clipboardMonitor,
                        hidePanel: nil
                    ) { outcome in
                        if outcome == .copiedOnlyNoAccessibility {
                            log("snippet \(snippet.name): copied (Accessibility not granted for Auto-Paste)")
                        }
                    }
                }))
            }
        }
        _ = hotkeys.replaceAll(prefix: "snippet:", bindings: snippetBindings)

        // 3. Declarative Actions (`actions.json`)
        var actionBindings: [(id: String, combo: KeyCombo, action: () -> Void)] = []
        for (idx, item) in launcher.dataStore.actions.enumerated() where item.enabled {
            guard let spec = item.hotkey, let combo = KeyCombo(spec) else { continue }
            guard claimedSpecs.insert(combo.spec.lowercased()).inserted else { continue }
            actionBindings.append((id: "\(item.id)#\(idx)", combo: combo, action: { [weak self] in
                guard let self else { return }
                self.launcher.executeAction(
                    item,
                    openPicker: { [weak self] picker in self?.openPicker(named: picker) },
                    feedback: { msg in log("action \(item.title): \(msg)") }
                )
            }))
        }
        let failedActions = hotkeys.replaceAll(prefix: "action:", bindings: actionBindings)
        if !actionBindings.isEmpty {
            log("actions: registered \(actionBindings.count - failedActions.count)/\(actionBindings.count) hotkey action(s)")
        }

        // 4. Window Tiling Plugin Pack (`window-tiling` — unregistered cleanly when pack is disabled)
        var windowBindings: [(id: String, combo: KeyCombo, action: () -> Void)] = []
        if launcher.pluginStore.isPackEnabled(.windowTiling) {
            for winAction in WindowAction.allCases {
                guard let spec = launcher.windowManager.config.shortcutSpec(for: winAction),
                      let combo = KeyCombo(spec) else { continue }
                guard claimedSpecs.insert(combo.spec.lowercased()).inserted else { continue }
                windowBindings.append((id: winAction.rawValue, combo: combo, action: { [weak self] in
                    guard let self else { return }
                    let msg = self.launcher.windowManager.perform(winAction)
                    log("window \(winAction.rawValue): \(msg)")
                }))
            }
        }
        _ = hotkeys.replaceAll(prefix: "window:", bindings: windowBindings)

        // 5. Promoted Reflex Recipes (`recipes/*.json`)
        var recipeBindings: [(id: String, combo: KeyCombo, action: () -> Void)] = []
        for recipe in launcher.recipeStore.recipes where recipe.isApproved {
            guard let spec = recipe.hotkey, let combo = KeyCombo(spec) else { continue }
            guard claimedSpecs.insert(combo.spec.lowercased()).inserted else { continue }
            recipeBindings.append((id: recipe.id, combo: combo, action: { [weak self] in
                guard let self else { return }
                let ctx = ContextPacket.captureLive(provenance: self.launcher.provenance)
                // T2 recipes (AI verbs / CLI tools) ALWAYS require per-run dry-run confirmation bound to resolved inputs.
                if recipe.computedTier() >= .t2DestructiveOrExternal {
                    self.panel.presentRecipeConfirmation(recipe, context: ctx)
                    return
                }
                let token = self.launcher.gestureIssuer.issue(forRecipeID: recipe.id)
                Task {
                    do {
                        let report = try await self.launcher.recipeExecutor.execute(
                            recipe: recipe,
                            context: ctx,
                            token: token
                        )
                        log("recipe \(recipe.id): completed \(report.stepsExecuted) step(s)")
                    } catch {
                        log("recipe \(recipe.id): execution failed")
                    }
                }
            }))
        }
        _ = hotkeys.replaceAll(prefix: "recipe:", bindings: recipeBindings)
    }

    /// Validates whether `combo` conflicts with a macOS system shortcut or an existing Perglasses hotkey before saving.
    func hotkeyConflictMessage(for combo: KeyCombo, excluding excludedID: String? = nil) -> String? {
        if combo.spec == "cmd+space", let conflict = combo.systemConflict { return conflict }
        if let owner = hotkeys.ownerID(of: combo, excluding: excludedID) {
            return L10n.fmt("%@ is already assigned to %@", L10n.ltr(combo.display), owner)
        }
        return nil
    }

    func allAssignedHotkeys() -> Set<String> {
        var specs: Set<String> = []
        specs.insert(model.settings.hotkey.lowercased())
        specs.insert(model.settings.clipboardHotkey.lowercased())
        for s in launcher.dataStore.snippets {
            if let hk = s.hotkey { specs.insert(hk.lowercased()) }
        }
        for a in launcher.dataStore.actions where a.enabled {
            if let hk = a.hotkey { specs.insert(hk.lowercased()) }
        }
        for (_, hk) in launcher.windowManager.config.shortcuts where !hk.isEmpty {
            specs.insert(hk.lowercased())
        }
        for r in launcher.recipeStore.recipes {
            if let hk = r.hotkey { specs.insert(hk.lowercased()) }
        }
        return specs
    }

    func openPicker(named name: String) {
        switch name.lowercased() {
        case "clipboard", "clip":
            panel.showClipboard()
        case "snippets", "snip":
            panel.showSnippets()
        case "symbols", "ipa":
            panel.show()
            panel.query = "ipa "
        default:
            panel.show()
        }
    }

    func setClipboardPaused(_ paused: Bool) {
        AppSettings.save(clipboardPaused: paused)
        model.settings.clipboardPaused = paused
        launcher.setClipboardPaused(paused)
    }

    func setDefaultCurrency(_ code: String) {
        let resolved = Converter.resolvedDefaultCurrency(code)
        AppSettings.save(defaultCurrency: resolved)
        model.settings.defaultCurrency = resolved
        launcher.updateConverterSettings(
            defaultCurrency: resolved,
            liveFXRatesEnabled: model.settings.liveFXRatesEnabled
        )
    }

    func setLiveFXRatesEnabled(_ enabled: Bool) {
        AppSettings.save(liveFXRatesEnabled: enabled)
        model.settings.liveFXRatesEnabled = enabled
        launcher.updateConverterSettings(
            defaultCurrency: model.settings.defaultCurrency,
            liveFXRatesEnabled: enabled
        )
    }

    func setDoubleTapCommandEnabled(_ enabled: Bool) {
        AppSettings.save(doubleTapCommandEnabled: enabled)
        model.settings.doubleTapCommandEnabled = enabled
        if enabled {
            doubleTapMonitor.start()
        } else {
            doubleTapMonitor.stop()
        }
        log("hotkey: double-tap ⌘ \(enabled ? "on" : "off")")
    }

    func setContactsSearchEnabled(_ enabled: Bool) {
        AppSettings.save(contactsSearchEnabled: enabled)
        model.settings.contactsSearchEnabled = enabled
        launcher.updatePersonalDataSettings(
            contacts: enabled,
            calendar: model.settings.calendarSearchEnabled,
            reminders: model.settings.remindersSearchEnabled
        )
        log("personal data: contacts \(enabled ? "on" : "off")")
    }

    func setCalendarSearchEnabled(_ enabled: Bool) {
        AppSettings.save(calendarSearchEnabled: enabled)
        model.settings.calendarSearchEnabled = enabled
        launcher.updatePersonalDataSettings(
            contacts: model.settings.contactsSearchEnabled,
            calendar: enabled,
            reminders: model.settings.remindersSearchEnabled
        )
        log("personal data: calendar \(enabled ? "on" : "off")")
    }

    func setRemindersSearchEnabled(_ enabled: Bool) {
        AppSettings.save(remindersSearchEnabled: enabled)
        model.settings.remindersSearchEnabled = enabled
        launcher.updatePersonalDataSettings(
            contacts: model.settings.contactsSearchEnabled,
            calendar: model.settings.calendarSearchEnabled,
            reminders: enabled
        )
        log("personal data: reminders \(enabled ? "on" : "off")")
    }

    func setBrowserBookmarksEnabled(_ enabled: Bool) {
        AppSettings.save(browserBookmarksEnabled: enabled)
        model.settings.browserBookmarksEnabled = enabled
        syncBrowserIndex()
        log("browser index: bookmarks \(enabled ? "on" : "off")")
    }

    func setBrowserOpenTabsEnabled(_ enabled: Bool) {
        AppSettings.save(browserOpenTabsEnabled: enabled)
        model.settings.browserOpenTabsEnabled = enabled
        syncBrowserIndex()
        log("browser index: open tabs \(enabled ? "on" : "off")")
    }

    func setBrowserEnabled(_ browser: BrowserKind, _ enabled: Bool) {
        var current = Set(model.settings.enabledBrowsers.compactMap(BrowserKind.init(rawValue:)))
        if enabled {
            current.insert(browser)
        } else {
            current.remove(browser)
        }
        let sorted = BrowserKind.allCases.filter { current.contains($0) }.map(\.rawValue)
        AppSettings.save(enabledBrowsers: sorted)
        model.settings.enabledBrowsers = sorted
        syncBrowserIndex()
    }

    private func syncBrowserIndex() {
        let browsers = Set(model.settings.enabledBrowsers.compactMap(BrowserKind.init(rawValue:)))
        launcher.updateBrowserSettings(
            bookmarks: model.settings.browserBookmarksEnabled,
            openTabs: model.settings.browserOpenTabsEnabled,
            browsers: browsers
        )
    }

    @discardableResult
    func setLauncherSyncDirectory(_ url: URL) -> String? {
        let resolved = AppSettings.folderURL(url.path)
        if launcher.recipeTrustStore.overlaps(directory: resolved) {
            return L10n.tr("Sync folder cannot overlap Perglasses' local trust directory.")
        }
        AppSettings.save(launcherSyncDirectory: resolved)
        model.settings.launcherSyncDirectory = resolved
        launcher.updateSyncDirectory(resolved)
        reloadDynamicHotkeys()
        return nil
    }

    /// The shortcut recorder is listening (the hotkey steps aside so pressing it reaches the recorder).
    func hotkeyRecording(_ on: Bool) {
        doubleTapMonitor.setPaused(on)
        if on {
            hotkeys.suspend()
        } else {
            let failed = hotkeys.resume()
            if !failed.isEmpty {
                log("hotkeys: \(failed.count) shortcut(s) could not be re-registered on resume")
            }
        }
    }

    // MARK: Login item

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Dev builds (anywhere but /Applications) don't suggest it, so trying a build never adds a login item.
    var suggestsLaunchAtLogin: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    /// Nil when done, else why it failed.
    func setLaunchAtLogin(_ on: Bool) -> String? {
        guard on != launchesAtLogin else { return nil }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            log("login item: \(on ? "on" : "off")")
            return nil
        } catch {
            log("login item: \(error)")
            return error.localizedDescription
        }
    }

    // MARK: Windows

    func showSearchWindow(query: String? = nil, kind: ResultGroupKind? = nil) {
        searchWindow.show(query: query, kind: kind)
    }

    func showDeepSearchWindow(query: String) {
        searchWindow.showDeepSearch(query: query)
    }

    func showSettings(_ tab: SettingsTab = .general) {
        settingsWindow.show(tab)
    }

    /// Opens a `.pgflow` file (e.g. double-clicked in Finder) in Settings → Plugins & Workflows for review & approval.
    func openPGFlowFile(_ url: URL) {
        guard url.pathExtension.lowercased() == "pgflow",
              let data = try? Data(contentsOf: url),
              let doc = try? PGFlowDocument.decode(from: data) else {
            return
        }
        settingsWindow.state.pendingImportFlow = doc
        showSettings(.workflows)
    }

    /// Invoked on `⌘Q`: hides the quick search panel or closes the key window while keeping Perglasses alive in the menu bar.
    func closeFrontmostWindowForCmdQ() {
        if panel.isVisible {
            panel.hide()
            return
        }
        if let key = NSApp.keyWindow {
            key.performClose(nil)
            return
        }
        if settingsWindow.isVisible {
            settingsWindow.liveWindow?.performClose(nil)
        } else if searchWindow.isVisible {
            searchWindow.close()
        }
    }

    func showOnboarding() {
        let onboarding = self.onboarding ?? OnboardingController(app: self)
        self.onboarding = onboarding
        onboarding.show()
    }

    /// Onboarding closed: by Done, or by its close button. Folders chosen by then count as set up.
    func onboardingClosed() {
        hotkeyTester = nil
        if model.hasFolders {
            AppSettings.saveOnboarded()
            model.settings.onboarded = true
        }
        onboarding = nil
        windowClosed()
    }

    /// Brings a window forward, with the Dock icon showing while any window is open. Offscreen test runs only build it.
    func present(_ window: NSWindow) {
        guard !Self.offscreen else { return }
        NSApp.setActivationPolicy(.regular)
        bringAppToFront()
        window.makeKeyAndOrderFront(nil)
    }

    /// A window closed: the Dock icon goes once none is left.
    func windowClosed() {
        DispatchQueue.main.async { [self] in
            let open = [searchWindow?.isVisible, settingsWindow?.isVisible, onboarding?.isVisible]
                .contains { $0 == true }
            if !open {
                NSApp.setActivationPolicy(.accessory)
                Thumbnails.shared.clear()
                Previews.shared.clear()
            }
        }
    }
}
