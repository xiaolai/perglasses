import Foundation
import PerglassesCore
import PerglassesLauncher
import Testing

@Suite("ShortcutsCatalog & Quick Keys (G7)")
struct ShortcutsCatalogTests {
    @Test("Parses /usr/bin/shortcuts list stdout cleanly with deduplication")
    func parseShortcutsListOutput() {
        let stdout = """
          New Reminder  

        Remove Background
        New Reminder
        Start 25m Focus Timer
        
        移除背景
        """
        let parsed = ShortcutsCatalog.parseShortcutsList(stdout)
        #expect(parsed == [
            "New Reminder",
            "Remove Background",
            "Start 25m Focus Timer",
            "移除背景",
        ])
        #expect(ShortcutsCatalog.parseShortcutsList("  \n\n ").isEmpty)
    }

    @Test("QuickKeyNormalizer accepts 2–4 alphanumeric keys and rejects invalid inputs")
    func quickKeyValidation() {
        #expect(QuickKeyNormalizer.normalize("em") == "em")
        #expect(QuickKeyNormalizer.normalize("  NR ") == "nr")
        #expect(QuickKeyNormalizer.normalize("ab12") == "ab12")
        #expect(QuickKeyNormalizer.normalize("a") == nil)
        #expect(QuickKeyNormalizer.normalize("abcde") == nil)
        #expect(QuickKeyNormalizer.normalize("a-b") == nil)
        #expect(QuickKeyNormalizer.normalize("a b") == nil)
        #expect(QuickKeyNormalizer.normalize("") == nil)
        #expect(QuickKeyNormalizer.normalize(nil) == nil)
    }

    @Test("Exact Quick Key promotes shortcut to #1 and captures inline parameter text")
    func quickKeyPromotionAndInlineArgument() {
        let catalog = ShortcutsCatalog(initialShortcuts: [
            ShortcutItem(name: "Note Reader", folder: "Notes"),
            ShortcutItem(name: "New Reminder", folder: "Productivity", quickKey: "nr"),
            ShortcutItem(name: "Remove Background", folder: "Images", quickKey: "rb"),
        ])

        let bare = catalog.match("nr")
        #expect(bare.first?.item.name == "New Reminder")
        #expect(bare.first?.matchedQuickKey == "nr")
        #expect(bare.first?.argument == "")
        #expect(bare.first?.isExactQuickKeyMatch == true)
        #expect(bare.first?.score == ShortcutsCatalog.exactQuickKeyScore)

        let withArg = catalog.match("nr buy milk and coffee")
        #expect(withArg.first?.item.name == "New Reminder")
        #expect(withArg.first?.matchedQuickKey == "nr")
        #expect(withArg.first?.argument == "buy milk and coffee")
    }

    @Test("Supports inline input after full shortcut name and G1 multilingual matching")
    func multilingualAndInlineNameMatching() {
        let catalog = ShortcutsCatalog(initialShortcuts: [
            ShortcutItem(name: "Timer", folder: "Clock"),
            ShortcutItem(name: "Remove Background", folder: "Images"),
            ShortcutItem(name: "移除背景", folder: "图片"),
            ShortcutItem(name: "Résumé Formatter", folder: "Writing"),
        ])

        let inlineNamed = catalog.match("Timer 15 min")
        #expect(inlineNamed.first?.item.name == "Timer")
        #expect(inlineNamed.first?.argument == "15 min")

        let multiWord = catalog.match("remove bg")
        #expect(multiWord.first?.item.name == "Remove Background")

        let zhPinyin = catalog.match("yichu")
        #expect(zhPinyin.contains(where: { $0.item.name == "移除背景" }))

        let accented = catalog.match("resume")
        #expect(accented.first?.item.name == "Résumé Formatter")
    }

    @Test("buildRunArguments passes shortcut name and input file strictly as argv with zero shell interpolation")
    func safeRunArguments() {
        let unsafeName = "Test; rm -rf / && $(whoami)"
        let noInput = ShortcutsCatalog.buildRunArguments(shortcutName: unsafeName, inputFilePath: nil)
        #expect(noInput == ["run", unsafeName])

        let withInput = ShortcutsCatalog.buildRunArguments(shortcutName: "New Reminder", inputFilePath: "/tmp/input.txt")
        #expect(withInput == ["run", "New Reminder", "-i", "/tmp/input.txt"])
    }

    @Test("Unavailable shortcuts binary fails gracefully with zero crash")
    func gracefulMissingBinary() {
        #expect(ShortcutsCatalog.discoverShortcutNames(executablePath: "/nonexistent/shortcuts") == nil)
        let res = ShortcutsCatalog.executeSync(
            executablePath: "/nonexistent/shortcuts",
            shortcutName: "Anything",
            inputText: "hello"
        )
        #expect(res.succeeded == false)
        #expect(res.errorMessage != nil)
    }

    @Test("Quick Key assignments persist across catalog reloads and clear cleanly")
    func quickKeyPersistenceRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perglasses-shortcuts-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keysURL = tempDir.appendingPathComponent("shortcuts-quickkeys.json")
        let initial = [ShortcutItem(name: "New Reminder"), ShortcutItem(name: "Focus Timer")]

        let catalog1 = ShortcutsCatalog(quickKeysURL: keysURL, initialShortcuts: initial)
        let saved = try catalog1.setQuickKey("NR", forShortcut: "New Reminder")
        #expect(saved == "nr")
        #expect(catalog1.quickKey(forShortcut: "New Reminder") == "nr")

        let catalog2 = ShortcutsCatalog(quickKeysURL: keysURL, initialShortcuts: initial)
        #expect(catalog2.quickKey(forShortcut: "New Reminder") == "nr")
        #expect(catalog2.match("nr milk").first?.item.name == "New Reminder")

        let cleared = try catalog2.setQuickKey("", forShortcut: "New Reminder")
        #expect(cleared == nil)
        let catalog3 = ShortcutsCatalog(quickKeysURL: keysURL, initialShortcuts: initial)
        #expect(catalog3.quickKey(forShortcut: "New Reminder") == nil)
    }
}
