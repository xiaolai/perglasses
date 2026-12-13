import Foundation
import Testing
@testable import PerglassesCore

@Suite struct AppVersionInfoTests {
    @Test func formatsDisplayVersionAndUsesUpdatedDefaults() {
        let explicit = AppVersionInfo(name: "Perglasses", shortVersion: "0.2.2", build: "4")
        #expect(explicit.name == "Perglasses")
        #expect(explicit.shortVersion == "0.2.2")
        #expect(explicit.build == "4")
        #expect(explicit.displayVersion == "Version 0.2.2 (4)")

        #expect(AppVersionInfo.fallbackShortVersion == "0.2.2")
        #expect(AppVersionInfo.fallbackBuild == "4")
    }

    @Test func bundleInitFallsBackCleanlyOutsideAppBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesEmptyBundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bundle = try #require(Bundle(url: tempDir))
        let info = AppVersionInfo(bundle: bundle)
        #expect(info.name == "Perglasses")
        #expect(info.shortVersion == "0.2.2")
        #expect(info.build == "4")
        #expect(info.displayVersion == "Version 0.2.2 (4)")
    }
}
