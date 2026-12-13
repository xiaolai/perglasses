import Foundation
import PerglassesCore
import PerglassesLauncher
import Testing

@Suite("MenuBarIndex & Active-App Menu Bar Search (G6)")
struct MenuBarSearchTests {
    private func samplePreviewCommands() -> [MenuBarCommand] {
        [
            MenuBarCommand(
                title: "Export as PDF…",
                breadcrumb: ["File"],
                appName: "Preview",
                appBundleID: "com.apple.Preview",
                appPID: 101,
                shortcutDisplay: "⇧⌘E",
                axIdentifier: "exportAsPDF:"
            ),
            MenuBarCommand(
                title: "Export…",
                breadcrumb: ["File"],
                appName: "Preview",
                appBundleID: "com.apple.Preview",
                appPID: 101,
                shortcutDisplay: "⌥⌘E"
            ),
            MenuBarCommand(
                title: "Split Horizontally",
                breadcrumb: ["View", "Layout"],
                appName: "Preview",
                appBundleID: "com.apple.Preview",
                appPID: 101,
                shortcutDisplay: "⌃⌘S"
            ),
            MenuBarCommand(
                title: "Pin Tab",
                breadcrumb: ["Window"],
                appName: "Safari",
                appBundleID: "com.apple.Safari",
                appPID: 202,
                shortcutDisplay: nil
            ),
            MenuBarCommand(
                title: "导出为 PDF…",
                breadcrumb: ["文件"],
                appName: "预览",
                appBundleID: "com.apple.Preview",
                appPID: 101,
                shortcutDisplay: "⇧⌘E"
            ),
            MenuBarCommand(
                title: "Résumé Preview",
                breadcrumb: ["File", "Templates"],
                appName: "Pages",
                appBundleID: "com.apple.iWork.Pages",
                appPID: 303
            ),
            MenuBarCommand(
                title: "メモを書き出す…",
                breadcrumb: ["ファイル"],
                appName: "メモ",
                appBundleID: "com.apple.Notes",
                appPID: 404
            ),
            MenuBarCommand(
                title: "환경설정…",
                breadcrumb: ["앱"],
                appName: "메모",
                appBundleID: "com.apple.Notes",
                appPID: 404
            ),
        ]
    }

    @Test("Breadcrumb formatting and ellipsis normalization")
    func breadcrumbFormatting() {
        let cmd = MenuBarCommand(
            title: "Export as PDF…",
            breadcrumb: ["File", "Share"],
            appName: "Preview",
            appBundleID: "com.apple.Preview",
            appPID: 101,
            shortcutDisplay: "⇧⌘E"
        )
        #expect(cmd.menuPath == ["File", "Share", "Export as PDF…"])
        #expect(cmd.parentBreadcrumbDisplay == "File › Share")
        #expect(cmd.fullBreadcrumbDisplay == "File › Share › Export as PDF…")
        #expect(cmd.rowSubtitle == "Preview · File › Share")
        #expect(MenuBarIndex.normalizeTitle("Export as PDF…") == "Export as PDF")
        #expect(MenuBarIndex.normalizeTitle("Save As...") == "Save As")
    }

    @Test("Disabled items, separators, empty titles, and Apple menu are filtered out")
    func filteringSkippableItems() {
        #expect(MenuBarIndex.isSkippable(title: "Print…", enabled: false) == true)
        #expect(MenuBarIndex.isSkippable(title: "", enabled: true) == true)
        #expect(MenuBarIndex.isSkippable(title: "   ", enabled: true) == true)
        #expect(MenuBarIndex.isSkippable(title: nil, enabled: true) == true)
        #expect(MenuBarIndex.isSkippable(title: "---", enabled: true) == true)
        #expect(MenuBarIndex.isSkippable(title: "Save", enabled: true, role: "AXMenuItemSeparator") == true)
        #expect(MenuBarIndex.isSkippable(title: "Apple", enabled: true, isTopLevelMenuBarItem: true) == true)
        #expect(MenuBarIndex.isSkippable(title: "\u{F8FF}", enabled: true, isTopLevelMenuBarItem: true) == true)
        #expect(MenuBarIndex.isSkippable(title: "File", enabled: true, isTopLevelMenuBarItem: true) == false)
        #expect(MenuBarIndex.isSkippable(title: "Export as PDF…", enabled: true) == false)
    }

    @Test("AX menu shortcut formatter builds crisp macOS glyphs")
    func shortcutFormatter() {
        // Default modifiers == 0 implies Command (bit 3 not set)
        #expect(MenuBarShortcutFormatter.format(cmdChar: "s", modifiers: 0) == "⌘S")
        #expect(MenuBarShortcutFormatter.format(cmdChar: "e", modifiers: MenuBarShortcutFormatter.shiftMask) == "⇧⌘E")
        #expect(
            MenuBarShortcutFormatter.format(
                cmdChar: "k",
                modifiers: MenuBarShortcutFormatter.controlMask | MenuBarShortcutFormatter.optionMask | MenuBarShortcutFormatter.shiftMask
            ) == "⌃⌥⇧⌘K"
        )
        // noCommandMask suppresses ⌘
        #expect(
            MenuBarShortcutFormatter.format(
                cmdChar: "f",
                modifiers: MenuBarShortcutFormatter.controlMask | MenuBarShortcutFormatter.noCommandMask
            ) == "⌃F"
        )
        // Virtual key & glyph fallbacks
        #expect(MenuBarShortcutFormatter.format(cmdChar: nil, modifiers: 0, virtualKey: 51) == "⌘⌫")
        #expect(MenuBarShortcutFormatter.format(cmdChar: nil, modifiers: MenuBarShortcutFormatter.noCommandMask, glyph: 115) == "F5")
        #expect(MenuBarShortcutFormatter.format(cmdChar: nil, modifiers: 0, virtualKey: nil, glyph: nil) == nil)
    }

    @Test("Multi-word and breadcrumb queries match accurately")
    func multiWordAndBreadcrumbMatching() {
        let commands = samplePreviewCommands()

        let exportPDF = MenuBarIndex.match("export pdf", in: commands)
        #expect(exportPDF.first?.title == "Export as PDF…")
        #expect(exportPDF.first?.shortcutDisplay == "⇧⌘E")

        let pinTab = MenuBarIndex.match("pin tab", in: commands)
        #expect(pinTab.first?.title == "Pin Tab")
        #expect(pinTab.first?.rowSubtitle == "Safari · Window")

        let layoutSplit = MenuBarIndex.match("layout split", in: commands)
        #expect(layoutSplit.first?.title == "Split Horizontally")
        #expect(layoutSplit.first?.fullBreadcrumbDisplay == "View › Layout › Split Horizontally")

        let fileExport = MenuBarIndex.match("file export", in: commands)
        #expect(fileExport.contains(where: { $0.title == "Export as PDF…" }))
        #expect(fileExport.contains(where: { $0.title == "Export…" }))
    }

    @Test("G1 multilingual matching works across Chinese/Pinyin, diacritics, Japanese, and Korean")
    func multilingualMatching() {
        let commands = samplePreviewCommands()

        // Chinese direct + Simplified/Traditional + Pinyin
        let zhDirect = MenuBarIndex.match("导出", in: commands)
        #expect(zhDirect.first?.title == "导出为 PDF…")

        let zhTraditional = MenuBarIndex.match("導出", in: commands)
        #expect(zhTraditional.first?.title == "导出为 PDF…")

        let zhPinyin = MenuBarIndex.match("daochu", in: commands)
        #expect(zhPinyin.contains(where: { $0.title == "导出为 PDF…" }))

        // Latin diacritics folding ("resume" -> "Résumé Preview")
        let accented = MenuBarIndex.match("resume", in: commands)
        #expect(accented.first?.title == "Résumé Preview")

        // Japanese Hiragana <-> Katakana folding ("めも" -> "メモを書き出す…")
        let jaKana = MenuBarIndex.match("めも", in: commands)
        #expect(jaKana.contains(where: { $0.title == "メモを書き出す…" }))

        // Korean Choseong ("ㅎㄱ" -> "환경설정…")
        let koCho = MenuBarIndex.match("ㅎㄱ", in: commands)
        #expect(koCho.contains(where: { $0.title == "환경설정…" }))
    }

    @Test("Snapshot limits enforce safe non-zero bounds for depth, count, and timeouts")
    func snapshotLimitsGuard() {
        let defaults = MenuBarSnapshotLimits.default
        #expect(defaults.maxDepth <= 4)
        #expect(defaults.maxItems <= 400)
        #expect(defaults.perCallTimeoutSeconds <= 0.04)
        #expect(defaults.totalBudgetSeconds <= 0.15)

        let clamped = MenuBarSnapshotLimits(maxDepth: 0, maxItems: -5, perCallTimeoutSeconds: 0, totalBudgetSeconds: 0)
        #expect(clamped.maxDepth == 1)
        #expect(clamped.maxItems == 1)
        #expect(clamped.perCallTimeoutSeconds >= 0.005)
        #expect(clamped.totalBudgetSeconds >= 0.01)
    }
}
