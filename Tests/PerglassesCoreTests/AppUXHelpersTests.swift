import CoreGraphics
import Foundation
import Testing
@testable import PerglassesCore

@Suite("Issues #3, #4, #5 — Window Centering, Gravitas Handoff & Model Download Progress")
struct AppUXHelpersTests {

    // MARK: - Issue #3: Settings Window Centering & Clamping

    @Test("Centers Settings window cleanly inside a 1512x982 built-in display visibleFrame")
    func centersSettingsWindowOnBuiltIn1512x982Display() {
        let visibleFrame = CGRect(x: 0, y: 68, width: 1512, height: 876) // 1512x982 minus menu bar & Dock
        let settingsSize = CGSize(width: 820, height: 640)

        let placed = WindowFramePlacer.centeredFrame(size: settingsSize, in: visibleFrame)

        #expect(placed.width == 820)
        #expect(placed.height == 640)
        #expect(placed.minX == 346) // (1512 - 820) / 2 = 346
        #expect(placed.minY == 186) // 68 + (876 - 640) / 2 = 186
        #expect(placed.minX >= visibleFrame.minX)
        #expect(placed.minY >= visibleFrame.minY)
        #expect(placed.maxX <= visibleFrame.maxX)
        #expect(placed.maxY <= visibleFrame.maxY)
    }

    @Test("Clamps oversized or off-screen Settings frames so no edge clips past a 1512x982 display")
    func clampsOffScreenAndOversizedFramesOn1512x982Display() {
        let visibleFrame = CGRect(x: 0, y: 68, width: 1512, height: 876)

        // Shifted off-screen to bottom-right (e.g. after unplugging external monitor)
        let offRightBottom = CGRect(x: 1200, y: -120, width: 820, height: 640)
        let clamped1 = WindowFramePlacer.clampedFrame(offRightBottom, in: visibleFrame)
        #expect(clamped1.maxX <= visibleFrame.maxX)
        #expect(clamped1.minY >= visibleFrame.minY)
        #expect(clamped1.minX == 692) // 1512 - 820
        #expect(clamped1.minY == 68)

        // Oversized window taller/wider than visibleFrame
        let oversized = CGSize(width: 1800, height: 1100)
        let clamped2 = WindowFramePlacer.centeredFrame(size: oversized, in: visibleFrame)
        #expect(clamped2.width == visibleFrame.width)
        #expect(clamped2.height == visibleFrame.height)
        #expect(clamped2.minX == visibleFrame.minX)
        #expect(clamped2.minY == visibleFrame.minY)
    }

    // MARK: - Issue #6: Guard Degenerate 1×1 Frame Persistence & Self-Heal on Restore

    @Test("Rejects persisting degenerate 1x1, 0x0, and sub-minimum Settings frames")
    func rejectsPersistingDegenerateFrames() {
        let minSize = CGSize(width: 760, height: 580)
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 949)
        let suiteName = "com.perglasses.tests.issue6.reject.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed a valid user-positioned frame first.
        let validFrame = CGRect(x: 200, y: 120, width: 920, height: 680)
        #expect(WindowFramePlacer.shouldPersistFrame(validFrame, minimumSize: minSize))
        #expect(WindowFramePlacer.saveFrameIfValid(validFrame, screenFrame: visibleFrame, minimumSize: minSize, defaults: defaults))
        let savedValid = defaults.string(forKey: WindowFramePlacer.settingsAutosaveDefaultsKey)
        #expect(savedValid != nil)

        // Degenerate frames (exact v0.5.3/v0.5.4 1x1 regression, 0x0, below minSize, NaN) must be rejected.
        let degenerateFrames: [CGRect] = [
            CGRect(x: 755, y: 505, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: 0, height: 0),
            CGRect(x: 100, y: 100, width: 759, height: 580),
            CGRect(x: 100, y: 100, width: 760, height: 579),
            CGRect(x: CGFloat.nan, y: 100, width: 820, height: 640),
        ]
        for bad in degenerateFrames {
            #expect(!WindowFramePlacer.shouldPersistFrame(bad, minimumSize: minSize))
            #expect(!WindowFramePlacer.saveFrameIfValid(bad, screenFrame: visibleFrame, minimumSize: minSize, defaults: defaults))
        }

        // Previously persisted valid frame must remain intact.
        #expect(defaults.string(forKey: WindowFramePlacer.settingsAutosaveDefaultsKey) == savedValid)
    }

    @Test("Automatically recovers and heals a pre-existing 1x1 persisted Settings frame on restore")
    func recoversCorruptedOneByOnePersistedFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 949)
        let defaultSize = CGSize(width: 820, height: 640)
        let minSize = CGSize(width: 760, height: 580)
        let suiteName = "com.perglasses.tests.issue6.recover.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Exact corrupted UserDefaults value reported in xiaolai/perglasses#6.
        defaults.set("755 505 1 1 0 0 1512 949 ", forKey: WindowFramePlacer.settingsAutosaveDefaultsKey)

        let parsed = WindowFramePlacer.parseAutosaveFrame(defaults.string(forKey: WindowFramePlacer.settingsAutosaveDefaultsKey))
        #expect(parsed == CGRect(x: 755, y: 505, width: 1, height: 1))

        let recovered = WindowFramePlacer.loadRestoredOrDefaultFrame(
            defaults: defaults,
            defaultSize: defaultSize,
            minimumSize: minSize,
            in: visibleFrame
        )
        #expect(recovered.didRecover)
        #expect(recovered.frame.width == defaultSize.width)
        #expect(recovered.frame.height == defaultSize.height)
        #expect(recovered.frame.minX == 346) // (1512 - 820) / 2
        #expect(recovered.frame.minY == 154) // (949 - 640) / 2 = 154.5 -> 154

        // Corrupted defaults entry must now be healed so subsequent opens restore cleanly without recovery.
        let secondLoad = WindowFramePlacer.loadRestoredOrDefaultFrame(
            defaults: defaults,
            defaultSize: defaultSize,
            minimumSize: minSize,
            in: visibleFrame
        )
        #expect(!secondLoad.didRecover)
        #expect(secondLoad.frame == recovered.frame)
    }

    @Test("Preserves valid persisted Settings frames and clamps them inside visible screen bounds")
    func preservesValidPersistedFrameAndClampsOffScreen() {
        let visibleFrame = CGRect(x: 0, y: 68, width: 1512, height: 876)
        let defaultSize = CGSize(width: 820, height: 640)
        let minSize = CGSize(width: 760, height: 580)
        let suiteName = "com.perglasses.tests.issue6.valid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Valid custom-sized frame that drifted partly off the right/bottom edge.
        defaults.set("900 -40 900 700 0 0 1512 982 ", forKey: WindowFramePlacer.settingsAutosaveDefaultsKey)

        let restored = WindowFramePlacer.loadRestoredOrDefaultFrame(
            defaults: defaults,
            defaultSize: defaultSize,
            minimumSize: minSize,
            in: visibleFrame
        )
        #expect(!restored.didRecover)
        #expect(restored.frame.width == 900)
        #expect(restored.frame.height == 700)
        #expect(restored.frame.minX == 612) // 1512 - 900
        #expect(restored.frame.minY == 68)
    }

    // MARK: - Issue #4: Gravitas Bundle ID Resolution, Handoff Toast & MCP Installer

    @Test("Resolves com.lixiaolai.gravitas.app first and preserves legacy fallbacks")
    func resolvesGravitasBundleIDInPriorityOrder() {
        #expect(GravitasBundleResolver.bundleIdentifiers.first == "com.lixiaolai.gravitas.app")
        #expect(GravitasBundleResolver.bundleIdentifiers.contains("com.lixiaolai.gravitas"))
        #expect(GravitasBundleResolver.bundleIdentifiers.contains("com.lixiaolai.Gravitas"))

        let primaryURL = URL(fileURLWithPath: "/Applications/Gravitas.app")
        let legacyURL = URL(fileURLWithPath: "/Applications/LegacyGravitas.app")

        // When both primary and legacy exist, primary wins
        var queried: [String] = []
        let resolvedPrimary = GravitasBundleResolver.resolveApplicationURL(
            lookup: { id in
                queried.append(id)
                if id == "com.lixiaolai.gravitas.app" { return primaryURL }
                if id == "com.lixiaolai.gravitas" { return legacyURL }
                return nil
            },
            fileExists: { _ in false }
        )
        #expect(resolvedPrimary == primaryURL)
        #expect(queried == ["com.lixiaolai.gravitas.app"])

        // When primary is absent, legacy bundle ID fallback works
        let resolvedLegacy = GravitasBundleResolver.resolveApplicationURL(
            lookup: { id in id == "com.lixiaolai.gravitas" ? legacyURL : nil },
            fileExists: { _ in false }
        )
        #expect(resolvedLegacy == legacyURL)

        // When no bundle IDs match, /Applications/Gravitas.app fallback works
        let resolvedPath = GravitasBundleResolver.resolveApplicationURL(
            lookup: { _ in nil },
            fileExists: { $0 == "/Applications/Gravitas.app" }
        )
        #expect(resolvedPath == primaryURL)

        // When nothing is installed, returns nil
        let resolvedNil = GravitasBundleResolver.resolveApplicationURL(
            lookup: { _ in nil },
            fileExists: { _ in false }
        )
        #expect(resolvedNil == nil)
    }

    @Test("Handoff toast copy reflects whether Gravitas opened or fell back to clipboard")
    func handoffToastCopyReflectsOpenState() {
        let opened = GravitasHandoffResult.defaultToastMessage(openedGravitas: true)
        let copied = GravitasHandoffResult.defaultToastMessage(openedGravitas: false)
        #expect(opened.contains("Gravitas"))
        #expect(opened.contains("⌘V"))
        #expect(copied.contains("Copied"))
        #expect(copied.contains("⌘V"))
        #expect(opened != copied)
    }

    @Test("GravitasMCPInstaller registers perglasses MCP server while preserving existing servers")
    func mcpInstallerPreservesExistingServers() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pg-mcp-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let configURL = tempDir.appendingPathComponent("mcp_config.json")

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let existing = """
        {
          "mcpServers": {
            "other-tool": {
              "command": "/usr/local/bin/other",
              "args": ["serve"]
            }
          }
        }
        """
        try existing.data(using: .utf8)!.write(to: configURL)

        #expect(!GravitasMCPInstaller.isInstalled(at: configURL))

        try GravitasMCPInstaller.install(at: configURL, helperPath: GravitasMCPInstaller.defaultHelperPath)
        #expect(GravitasMCPInstaller.isInstalled(at: configURL))

        let data = try Data(contentsOf: configURL)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let servers = json?["mcpServers"] as? [String: Any]
        #expect(servers?["other-tool"] != nil)
        let pg = servers?["perglasses"] as? [String: Any]
        #expect(pg?["command"] as? String == "/Applications/Perglasses.app/Contents/Helpers/perglasses")
        #expect(pg?["args"] as? [String] == ["mcp"])
    }

    // MARK: - Issue #5: Model Download Progress Formatting

    @Test("Formats 0% indeterminate state before first bytes arrive")
    func formatsIndeterminateZeroPercentState() {
        let snap = ModelDownloadSnapshot(
            phase: .downloading,
            receivedBytes: 0,
            totalBytes: 864_700_000,
            bytesPerSecond: 0
        )
        #expect(snap.isIndeterminate)
        #expect(snap.percent == 0)
        #expect(snap.secondsLeft == nil)
        #expect(ModelDownloadProgressFormatter.inlineDetail(snap) == "Starting download… (0 / 865 MB)")
        #expect(ModelDownloadProgressFormatter.menuBarItemTitle(snap) == "Downloading AI Model… (0 / 865 MB)")
    }

    @Test("Formats mid-download progress with percentage, MB, speed, and ETA")
    func formatsMidDownloadWithSpeedAndETA() {
        let snap = ModelDownloadSnapshot(
            phase: .downloading,
            receivedBytes: 124_000_000,
            totalBytes: 864_700_000,
            bytesPerSecond: 18_400_000 // ~40s remaining
        )
        #expect(!snap.isIndeterminate)
        #expect(snap.percent == 14)

        let inline = ModelDownloadProgressFormatter.inlineDetail(snap)
        #expect(inline == "14% · 124 / 865 MB · 18.4 MB/s · 40s left")

        let menu = ModelDownloadProgressFormatter.menuBarItemTitle(snap)
        #expect(menu == "Downloading AI Model… 14% (124 / 865 MB)")
    }

    @Test("Formats completion, verifying, retrying, and failure states cleanly")
    func formatsCompletionVerifyingRetryingAndFailureStates() {
        let ready = ModelDownloadSnapshot(phase: .ready, receivedBytes: 864_700_000, totalBytes: 864_700_000)
        #expect(ModelDownloadProgressFormatter.inlineDetail(ready) == "Ready")
        #expect(ModelDownloadProgressFormatter.menuBarItemTitle(ready) == nil)

        let verifying = ModelDownloadSnapshot(phase: .verifying, receivedBytes: 864_700_000, totalBytes: 864_700_000)
        #expect(ModelDownloadProgressFormatter.inlineDetail(verifying) == "Checking the download…")
        #expect(ModelDownloadProgressFormatter.menuBarItemTitle(verifying) == "Verifying AI Model…")

        let retrying = ModelDownloadSnapshot(phase: .retrying("Offline"), receivedBytes: 100_000_000, totalBytes: 864_700_000)
        #expect(ModelDownloadProgressFormatter.inlineDetail(retrying) == "Waiting for the network…")
        #expect(ModelDownloadProgressFormatter.menuBarItemTitle(retrying) == "Downloading AI Model… (waiting for network)")

        let failed = ModelDownloadSnapshot(phase: .failed("Needs 1 GB free on this disk"), receivedBytes: 50_000_000, totalBytes: 864_700_000)
        #expect(ModelDownloadProgressFormatter.inlineDetail(failed) == "Needs 1 GB free on this disk")
        #expect(ModelDownloadProgressFormatter.menuBarItemTitle(failed) == nil)
    }
}
