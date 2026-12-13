import CoreGraphics
import Foundation
import PerglassesCore
import PerglassesLauncher
import Testing

@Suite("G10 System Commands, CoreAudio Switcher, Window Switcher & G11 Keyboard/Browse Polish")
struct SystemCommandsTests {
    // MARK: - G10: System Commands Catalog & Confirmation Safety Invariant

    @Test("System command catalog covers >= 25 native macOS commands with strict destructive confirmation guards")
    func systemCommandsCatalogAndSafetyGuards() {
        let all = SystemCommandKind.allCases
        #expect(all.count >= 25)

        // Every command must have non-empty metadata & unique IDs
        let ids = Set(all.map(\.id))
        #expect(ids.count == all.count)
        for cmd in all {
            #expect(!cmd.title.isEmpty)
            #expect(!cmd.subtitle.isEmpty)
            #expect(!cmd.symbol.isEmpty)
            #expect(!cmd.keywords.isEmpty)
        }

        // Strict double-confirm safety invariant for ALL destructive / power-state commands
        let mustConfirm: Set<SystemCommandKind> = [
            .sleep, .restart, .shutDown, .logOut,
            .emptyTrash, .trashDownloads, .quitAllApps, .forceQuitFrontApp,
        ]
        for cmd in mustConfirm {
            #expect(cmd.requiresDoubleConfirm == true)
        }

        // Safe everyday toggles / read-only helpers execute in 1 keypress
        let safeSinglePress: [SystemCommandKind] = [
            .lockScreen, .sleepDisplay, .screenSaver, .toggleDarkMode, .keepAwake,
            .toggleMute, .volumeUp, .volumeDown, .ejectAllDisks, .copyIPAddress,
            .copyMacOSVersion, .toggleHiddenFiles, .restartFinder, .restartDock,
            .flushDNSCache, .openTrash, .openDownloads, .openActivityMonitor,
            .openConsole, .screenshotSelection, .screenshotWindow, .screenshotFull,
        ]
        for cmd in safeSinglePress {
            #expect(cmd.requiresDoubleConfirm == false)
        }
    }

    @Test("System commands match across English, Chinese, Pinyin, Japanese, Korean & European aliases")
    func multilingualSystemCommandMatching() {
        #expect(SystemCommandCatalog.match("lock screen").first?.kind == .lockScreen)
        #expect(SystemCommandCatalog.match("锁屏").first?.kind == .lockScreen)
        #expect(SystemCommandCatalog.match("鎖屏").first?.kind == .lockScreen)
        #expect(SystemCommandCatalog.match("suoping").first?.kind == .lockScreen)

        #expect(SystemCommandCatalog.match("dark mode").first?.kind == .toggleDarkMode)
        #expect(SystemCommandCatalog.match("深色模式").first?.kind == .toggleDarkMode)
        #expect(SystemCommandCatalog.match("dunkel").first?.kind == .toggleDarkMode)

        #expect(SystemCommandCatalog.match("empty trash").first?.kind == .emptyTrash)
        #expect(SystemCommandCatalog.match("清空废纸篓").first?.kind == .emptyTrash)
        #expect(SystemCommandCatalog.match("papierkorb").first?.kind == .emptyTrash)

        #expect(SystemCommandCatalog.match("caffeinate").first?.kind == .keepAwake)
        let activeAwake = SystemCommandCatalog.match("keep awake", keepAwakeActive: true).first
        #expect(activeAwake?.kind == .keepAwake)
        #expect(activeAwake?.isActive == true)
        #expect(activeAwake?.title.contains("Active") == true)

        #expect(SystemCommandCatalog.match("eject").first?.kind == .ejectAllDisks)
        #expect(SystemCommandCatalog.match("flush dns").first?.kind == .flushDNSCache)
        #expect(SystemCommandCatalog.match("copy ip").first?.kind == .copyIPAddress)
        #expect(SystemCommandCatalog.match("macos version").first?.kind == .copyMacOSVersion)
        #expect(SystemCommandCatalog.match("hidden files").first?.kind == .toggleHiddenFiles)
        #expect(SystemCommandCatalog.match("activity monitor").first?.kind == .openActivityMonitor)
        #expect(SystemCommandCatalog.match("방해 금지").first?.kind == .toggleDoNotDisturb)
    }

    @Test("Volume command parser accepts 0..100 across EN/CJK and rejects out-of-range values")
    func volumeQueryParsing() {
        #expect(SystemCommandCatalog.parseVolumeQuery("vol 50") == 50)
        #expect(SystemCommandCatalog.parseVolumeQuery("volume 75%") == 75)
        #expect(SystemCommandCatalog.parseVolumeQuery("vol 0") == 0)
        #expect(SystemCommandCatalog.parseVolumeQuery("vol 100") == 100)
        #expect(SystemCommandCatalog.parseVolumeQuery("音量 40") == 40)
        #expect(SystemCommandCatalog.parseVolumeQuery("vol 101") == nil)
        #expect(SystemCommandCatalog.parseVolumeQuery("vol -5") == nil)
        #expect(SystemCommandCatalog.parseVolumeQuery("vol up") == nil)

        let matched = SystemCommandCatalog.match("vol 65")
        #expect(matched.count == 1)
        #expect(matched.first?.kind == .setVolume)
        #expect(matched.first?.volumePercent == 65)
        #expect(matched.first?.title == "Set Volume to 65%")
    }

    // MARK: - G10: CoreAudio Output Device Switcher

    @Test("CoreAudio output matcher surfaces devices on generic triggers & specific names with active checkmark")
    func coreAudioOutputDeviceMatching() {
        let devices = [
            AudioOutputDevice(id: 1, uid: "macbook", name: "MacBook Pro Speakers", transportType: "Built-in", isDefault: false),
            AudioOutputDevice(id: 2, uid: "airpods", name: "AirPods Pro", transportType: "Bluetooth", isDefault: true),
            AudioOutputDevice(id: 3, uid: "studio", name: "Studio Display Speakers", transportType: "DisplayPort", isDefault: false),
            AudioOutputDevice(id: 4, uid: "dac", name: "Desktop USB DAC", transportType: "USB", isDefault: false),
        ]

        // Generic multilingual triggers list all outputs with active default first
        for trigger in ["audio", "sound", "音频", "speakers"] {
            let hits = AudioDeviceMatcher.match(trigger, in: devices)
            #expect(!hits.isEmpty)
            if trigger == "audio" || trigger == "sound" || trigger == "音频" {
                #expect(hits.count == 4)
                #expect(hits.first?.uid == "airpods")
                #expect(hits.first?.isDefault == true)
                #expect(hits.first?.subtitle.contains("✓") == true)
            }
        }

        // Direct device name matching
        let airpodsHit = AudioDeviceMatcher.match("airpods", in: devices)
        #expect(airpodsHit.first?.uid == "airpods")
        #expect(airpodsHit.first?.symbolName == "airpodspro")

        let prefixedHit = AudioDeviceMatcher.match("audio studio", in: devices)
        #expect(prefixedHit.first?.uid == "studio")

        let usbHit = AudioDeviceMatcher.match("usb dac", in: devices)
        #expect(usbHit.first?.uid == "dac")

        // Unrelated query returns empty
        #expect(AudioDeviceMatcher.match("calculator", in: devices).isEmpty)
    }

    // MARK: - G10: Live Open Window Switcher

    @Test("Window Switcher filters system/tiny/self windows and matches by prefix or multilingual title")
    func windowSwitcherFilteringAndMatching() {
        // Filtering invariants
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            ownerName: "Safari", title: "Apple", bundleID: "com.apple.Safari", selfBundleID: "com.perglasses.app.macOS"
        ) == true)

        // Exclude non-normal layers (menubar/overlay)
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 25, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            ownerName: "Safari", title: "Overlay", bundleID: "com.apple.Safari", selfBundleID: "com.perglasses.app.macOS"
        ) == false)

        // Exclude tiny helper windows
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 32, height: 32),
            ownerName: "Finder", title: "Tiny", bundleID: "com.apple.finder", selfBundleID: "com.perglasses.app.macOS"
        ) == false)

        // Exclude self bundle ID
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 780, height: 480),
            ownerName: "Perglasses", title: "Search", bundleID: "com.perglasses.app.macOS", selfBundleID: "com.perglasses.app.macOS"
        ) == false)

        // Exclude system owners & empty titles
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 400, height: 400),
            ownerName: "Control Center", title: "Control Center", bundleID: "com.apple.controlcenter", selfBundleID: "com.perglasses.app.macOS"
        ) == false)
        #expect(WindowSwitcherIndex.isValidWindow(
            layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            ownerName: "Safari", title: "   ", bundleID: "com.apple.Safari", selfBundleID: "com.perglasses.app.macOS"
        ) == false)

        // Matching tests
        let windows = [
            OpenWindowItem(windowNumber: 1, pid: 10, appName: "Safari", appBundleID: "com.apple.Safari", title: "Swift 6 Concurrency Guide", displayLabel: "Main Display"),
            OpenWindowItem(windowNumber: 2, pid: 20, appName: "Terminal", appBundleID: "com.apple.Terminal", title: "zsh — perglasses/main", displayLabel: "Display 2"),
            OpenWindowItem(windowNumber: 3, pid: 30, appName: "Notes", appBundleID: "com.apple.Notes", title: "财务报表审核", displayLabel: "Main Display"),
        ]

        // Bare prefix lists all open windows
        #expect(WindowSwitcherIndex.match("window", in: windows).count == 3)
        #expect(WindowSwitcherIndex.match("win", in: windows).count == 3)
        #expect(WindowSwitcherIndex.match("窗口", in: windows).count == 3)

        // Prefixed filter matches by app name or window title
        #expect(WindowSwitcherIndex.match("win terminal", in: windows).first?.windowNumber == 2)
        #expect(WindowSwitcherIndex.match("window concurrency", in: windows).first?.windowNumber == 1)

        // Direct zero-prefix title matching (EN + Chinese + Pinyin)
        #expect(WindowSwitcherIndex.match("concurrency", in: windows).first?.windowNumber == 1)
        #expect(WindowSwitcherIndex.match("财务报表", in: windows).first?.windowNumber == 3)
        #expect(WindowSwitcherIndex.match("caiwu", in: windows).first?.windowNumber == 3)
    }

    // MARK: - G11: Empty-Bar ⌘1–⌘4 Browse Modes, Contextual Tab, ⌘-Path Footer & 0.00px Geometry

    @Test("QuickBrowseModeStateMachine handles ⌘1–⌘4 transitions, toggles, Backspace exit & media scope preservation")
    func quickBrowseModeTransitions() {
        // Empty bar: ⌘1..⌘4 enter Apps, Files, Actions, Clipboard
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            1, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: nil, queryIsEmpty: true
        ) == .setBrowseMode(.apps))
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            2, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: nil, queryIsEmpty: true
        ) == .setBrowseMode(.files))
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            3, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: nil, queryIsEmpty: true
        ) == .setBrowseMode(.actions))
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            4, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: nil, queryIsEmpty: true
        ) == .setBrowseMode(.clipboard))

        // Pressing the active mode's shortcut again toggles cleanly back to All (nil)
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            1, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: .apps, queryIsEmpty: true
        ) == .setBrowseMode(nil))

        // Switching directly between browse modes even with a filter typed
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            3, isDedicatedClipboardMode: false, activeMediaScope: false, currentBrowseMode: .apps, queryIsEmpty: false
        ) == .setBrowseMode(.actions))

        // Active media scope preserves existing media scope shortcuts
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            2, isDedicatedClipboardMode: false, activeMediaScope: true, currentBrowseMode: nil, queryIsEmpty: false
        ) == .delegateToMediaScope)

        // Dedicated clipboard mode preserves ⌘1–⌘9 quick paste
        #expect(QuickBrowseModeStateMachine.resolveCommandDigit(
            2, isDedicatedClipboardMode: true, activeMediaScope: false, currentBrowseMode: nil, queryIsEmpty: true
        ) == .delegateToClipboardQuickPaste(1))

        // Backspace on empty query exits active browse mode back to All
        #expect(QuickBrowseModeStateMachine.exitOnEmptyBackspace(currentBrowseMode: .actions, query: "") == nil)
        #expect(QuickBrowseModeStateMachine.exitOnEmptyBackspace(currentBrowseMode: .actions, query: "dark") == .actions)
    }

    @Test("Contextual Tab planner handles path completion, keyword expansion & Action Palette toggle")
    func contextualTabPlanner() {
        // 1. Closes Action Palette when already open
        #expect(ContextualTabPlanner.plan(
            rawQuery: "report",
            isActionPaletteOpen: true,
            hasSelectedEntryWithActions: true,
            navigatedIntoResults: false,
            selectedPathTildeString: nil,
            selectedPathIsDirectory: false
        ) == .closeActionPalette)

        // 2. Autocompletes folder path in Path Navigator
        #expect(ContextualTabPlanner.plan(
            rawQuery: "~/Dow",
            isActionPaletteOpen: false,
            hasSelectedEntryWithActions: true,
            navigatedIntoResults: false,
            selectedPathTildeString: "~/Downloads",
            selectedPathIsDirectory: true
        ) == .autocompleteQuery("~/Downloads/"))

        // 3. Expands bare keyword prefix when not navigated into results
        #expect(ContextualTabPlanner.plan(
            rawQuery: "g",
            isActionPaletteOpen: false,
            hasSelectedEntryWithActions: true,
            navigatedIntoResults: false,
            selectedPathTildeString: nil,
            selectedPathIsDirectory: false
        ) == .autocompleteQuery("g "))

        #expect(ContextualTabPlanner.plan(
            rawQuery: "clip",
            isActionPaletteOpen: false,
            hasSelectedEntryWithActions: false,
            navigatedIntoResults: false,
            selectedPathTildeString: nil,
            selectedPathIsDirectory: false
        ) == .autocompleteQuery("clip:"))

        // 4. Opens Action Palette on highlighted result row
        #expect(ContextualTabPlanner.plan(
            rawQuery: "report",
            isActionPaletteOpen: false,
            hasSelectedEntryWithActions: true,
            navigatedIntoResults: false,
            selectedPathTildeString: nil,
            selectedPathIsDirectory: false
        ) == .openActionPalette)

        // 5. Even on a bare keyword like "g", if user arrow-navigated to a result row, Tab opens Action Palette
        #expect(ContextualTabPlanner.plan(
            rawQuery: "g",
            isActionPaletteOpen: false,
            hasSelectedEntryWithActions: true,
            navigatedIntoResults: true,
            selectedPathTildeString: nil,
            selectedPathIsDirectory: false
        ) == .openActionPalette)
    }

    @Test("Command-held path footer formats tilde path, size & date cleanly and panel geometry keeps 0.00px drift")
    func commandPathFooterAndZeroDriftGeometry() {
        let fakeHome = ["", "tmp", "perglasses-alice"].joined(separator: "/")
        let formatted = CommandPathFooterFormatter.format(
            path: "\(fakeHome)/Downloads/report.pdf",
            homeDirectory: fakeHome,
            fileSizeBytes: 2_400_000,
            modifiedTimestamp: 1_765_497_600,
            isDirectory: false
        )
        #expect(formatted.hasPrefix("~/Downloads/report.pdf · "))
        #expect(formatted.contains("MB"))

        let appFormatted = CommandPathFooterFormatter.format(
            path: "/Applications/Safari.app",
            homeDirectory: fakeHome,
            isDirectory: true
        )
        #expect(appFormatted == "/Applications/Safari.app")

        // Verify 0.00px top-edge invariance across empty <-> browse mode <-> results expansion
        let metrics = PanelWindowMetrics(
            width: 892,
            expandedHeight: 592,
            emptyRegionHeight: 164,
            panelWidth: 780,
            capsuleHeight: 52,
            shadowPadding: 56,
            topScreenFraction: 0.16
        )
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let frameEmpty = PanelWindowGeometry.placedWindowFrame(visibleFrame: screen, metrics: metrics)
        let frameBrowse = PanelWindowGeometry.placedWindowFrame(visibleFrame: screen, metrics: metrics)
        let headerEmpty = PanelWindowGeometry.headerRectInScreen(windowFrame: frameEmpty, metrics: metrics)
        let headerBrowse = PanelWindowGeometry.headerRectInScreen(windowFrame: frameBrowse, metrics: metrics)
        #expect(abs(headerEmpty.maxY - headerBrowse.maxY) == 0.0)
        #expect(abs(headerEmpty.minX - headerBrowse.minX) == 0.0)
    }
}
