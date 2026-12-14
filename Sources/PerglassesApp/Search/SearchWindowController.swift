import AppKit
import PerglassesCore
import PerglassesLauncher
import Quartz
import SwiftUI

/// The search window, for the searches the panel is too small for: a native SwiftUI titlebar search capsule,
/// segmented kind scopes, the results as a grid of pictures, and the selected one in a preview pane with why it
/// matched. The Dock icon shows while it's open, and closing it frees its views (the app goes back to its idle size).
final class SearchWindowController: NSWindowController, NSWindowDelegate {
    let search: SearchModel
    private unowned let app: AppController
    private var qlWindow: QuickLookWindow?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?

    init(app: AppController) {
        self.app = app
        search = SearchModel(engine: app.engine)
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isVisible: Bool { window?.isVisible == true }

    func show(query: String? = nil, kind: ResultGroupKind? = nil) {
        let window = self.qlWindow ?? makeWindow()
        if let query {
            if search.deepMode {
                search.deepMode = false
            }
            search.filter = kind
            search.query = query
        }
        app.present(window)
        if !AppController.offscreen { search.focusField() }
        installKeyMonitor()
    }

    /// Promotes a natural-language question directly into Deep Search in the main window.
    func showDeepSearch(query: String) {
        let window = self.qlWindow ?? makeWindow()
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        search.deepMode = true
        search.query = cleaned
        app.present(window)
        installKeyMonitor()
        if !cleaned.isEmpty {
            search.submitDeepSearch()
        } else if !AppController.offscreen {
            search.focusField()
        }
    }

    override func close() {
        window?.close()
    }

    private func makeWindow() -> QuickLookWindow {
        let window = QuickLookWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: PerglassesTokens.windowDefaultWidth,
                height: PerglassesTokens.windowDefaultHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.title = "Perglasses"
        window.minSize = NSSize(width: PerglassesTokens.windowMinWidth, height: PerglassesTokens.windowMinHeight)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // The frame is remembered in the app's real defaults, so dev runs (their own -defaultsSuite) don't keep it.
        if UserDefaults.standard.string(forKey: "defaultsSuite") == nil {
            window.setFrameAutosaveName("PerglassesSearchWindow")
        }
        let host = NSHostingView(rootView: SearchWindowView(search: search, model: app.model, app: app).appLayoutDirection())
        host.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        window.contentView = host
        if window.frame.origin == .zero { window.center() }
        self.qlWindow = window
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        removeKeyMonitor()
        PreviewPlayback.shared.stop()
        window?.contentView = nil
        qlWindow = nil
        window = nil
        app.windowClosed()
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(window, to: url)
    }

    // MARK: Keys

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window else { return event }
            // Keys typed here, or in Quick Look while this window is the one showing it (not the panel's).
            let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
                && event.window === QLPreviewPanel.shared() && QLPreviewPanel.shared().dataSource === window
            guard event.window === window || previewing else { return event }
            return handle(event) ? nil : event
        }
        // A click back in the search field: Space and ← → type again (after a click on a result, they were its).
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window, event.window === window, let field = search.field else { return event }
            if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { search.editing() }
            return event
        }
    }

    private func removeKeyMonitor() {
        for monitor in [keyMonitor, mouseMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        mouseMonitor = nil
    }

    /// Arrows move through the grid (← → only once you've arrowed, so they still move the cursor while you type),
    /// ↩ opens, ⌘↩ reveals, Space previews, ⌘C copies, Esc closes the preview or clears the search.
    private func handle(_ event: NSEvent) -> Bool {
        // An input method is composing (Japanese, Chinese…): ↩, the arrows and Esc are its keys until it's done.
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
            || (search.field?.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            return false
        }
        // Don't hijack Return, Space, or arrows when another interactive control or SwiftUI focus target owns focus.
        if [36, 76, 49, 123, 124, 125, 126].contains(event.keyCode),
           let responder = window?.firstResponder,
           isNonSearchInteractiveFocus(responder) {
            return false
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let previewing = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
        switch event.keyCode {
        case 125, 126:   // ↓ ↑
            guard modifiers.isEmpty else { return false }
            search.move(by: event.keyCode == 125 ? search.columns : -search.columns)
        case 123, 124:   // ← →
            guard modifiers.isEmpty, search.navigated || previewing else { return false }
            search.move(by: event.keyCode == 124 ? 1 : -1)
        case 36, 76:   // ↩
            if search.deepMode, modifiers.isEmpty, (!search.navigated || !search.deepHasSubmitted) {
                search.submitDeepSearch()
                break
            }
            guard !search.isSearching, !search.deepIsRunning, let row = search.selectedRow else { return false }
            if modifiers == .command {
                NSWorkspace.shared.activateFileViewerSelecting([row.url])
            } else if modifiers.isEmpty {
                search.open(row)
            } else {
                return false
            }
        case 49 where modifiers.isEmpty && (search.navigated || previewing)
            && !search.isSearching && search.selectedRow != nil:   // Space
            toggleQuickLook()
        case 16 where modifiers == .command:   // ⌘Y
            toggleQuickLook()
        case 3 where modifiers == .command:    // ⌘F
            search.focusField()
        case 2 where modifiers == [.command, .option]:   // ⌥⌘D
            search.deepMode.toggle()
        case 17 where modifiers == .command && search.effectiveHasResults:   // ⌘T: Talk to Selected / Results
            search.talkToResults()
        case 1 where modifiers == [.command, .shift] && search.effectiveHasResults:   // ⇧⌘S: Save as AI Folder
            search.presentSaveAIFolderSheet()
        case 0 where modifiers == .command && search.navigated && search.effectiveHasResults:   // ⌘A: Select all results
            search.selectAll()
        case 35 where modifiers == [.command, .option]:   // ⌥⌘P
            guard search.effectiveHasResults, search.selectedRow != nil else { return false }
            search.showsPreview.toggle()
        case 18...21 where modifiers == .command, 23 where modifiers == .command:   // ⌘1 all, ⌘2…⌘5 one kind
            let kinds: [ResultGroupKind?] = [nil] + ResultGroupKind.files
            let index = [18, 19, 20, 21, 23].firstIndex(of: Int(event.keyCode)) ?? 0   // key codes of 1…5
            search.selectScope(kinds[index])
        case 22 where modifiers == .command && app.model.hasCode:   // ⌘6: code
            search.selectScope(.code)
        case 8 where modifiers == .command && search.navigated && !search.isSearching:   // ⌘C
            guard let row = search.selectedRow else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([row.url as NSURL])
        case 53:   // Esc
            if previewing {
                QLPreviewPanel.shared().orderOut(nil)
            } else if !search.query.isEmpty {
                search.query = ""
            } else {
                return false
            }
        default:
            return false
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { updateQuickLook() }
        return true
    }

    private func isNonSearchInteractiveFocus(_ responder: NSResponder) -> Bool {
        if responder === window || responder === window?.contentView || responder === qlWindow { return false }
        if responder === search.field || responder === search.field?.currentEditor() { return false }
        if let field = search.field, let view = responder as? NSView, view.isDescendant(of: field) { return false }
        if responder is NSScrollView || responder is NSClipView || responder is NSTextView { return false }
        return true
    }

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if !search.isSearching, search.selectedRow != nil {
            updateQuickLook()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Quick Look shows the selected result at its page or moment.
    private func updateQuickLook() {
        qlWindow?.previewURL = search.selectedRow?.url
        QLPreviewPanel.shared().reloadData()
        QuickLookMoment.show(search.selectedRow, in: QLPreviewPanel.shared())
    }
}

/// A window that hands Quick Look the selected file (Space / ⌘Y).
final class QuickLookWindow: NSWindow, QLPreviewPanelDataSource {
    var previewURL: URL?

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = self }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURL as NSURL?
    }
}
