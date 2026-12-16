import Foundation
import Testing
@testable import PerglassesCore

@Suite struct AppVersionInfoTests {
    @Test func formatsDisplayVersionAndUsesUpdatedDefaults() {
        let explicit = AppVersionInfo(name: "Perglasses", shortVersion: "0.5.5", build: "11")
        #expect(explicit.name == "Perglasses")
        #expect(explicit.shortVersion == "0.5.5")
        #expect(explicit.build == "11")
        #expect(explicit.displayVersion == "Version 0.5.5 (11)")

        #expect(AppVersionInfo.fallbackShortVersion == "0.5.5")
        #expect(AppVersionInfo.fallbackBuild == "11")
    }

    @Test func bundleInitFallsBackCleanlyOutsideAppBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesEmptyBundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bundle = try #require(Bundle(url: tempDir))
        let info = AppVersionInfo(bundle: bundle)
        #expect(info.name == "Perglasses")
        #expect(info.shortVersion == "0.5.5")
        #expect(info.build == "11")
        #expect(info.displayVersion == "Version 0.5.5 (11)")
    }

    @Test func infoPlistConfiguresLiveSparkleFeedAndValidEd25519PublicKey() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let plist = try #require(raw as? [String: Any])

        let feed = try #require(plist["SUFeedURL"] as? String)
        let feedURL = try #require(URL(string: feed))
        #expect(feedURL.scheme == "https")
        #expect(feedURL.host != nil)
        #expect(feedURL.path.hasSuffix("/appcast.xml"))

        let pubKey = try #require(plist["SUPublicEDKey"] as? String)
        let decoded = try #require(Data(base64Encoded: pubKey))
        #expect(decoded.count == 32)
        #expect(plist["CFBundleShortVersionString"] as? String == AppVersionInfo.fallbackShortVersion)
        #expect(plist["CFBundleVersion"] as? String == AppVersionInfo.fallbackBuild)
    }
}
