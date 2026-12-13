import Foundation
import Testing
@testable import PerglassesCore

@Suite struct AppVersionInfoTests {
    @Test func formatsDisplayVersionAndUsesUpdatedDefaults() {
        let explicit = AppVersionInfo(name: "Perglasses", shortVersion: "0.2.1", build: "3")
        #expect(explicit.name == "Perglasses")
        #expect(explicit.shortVersion == "0.2.1")
        #expect(explicit.build == "3")
        #expect(explicit.displayVersion == "Version 0.2.1 (3)")

        #expect(AppVersionInfo.fallbackShortVersion == "0.2.1")
        #expect(AppVersionInfo.fallbackBuild == "3")
    }

    @Test func bundleInitFallsBackCleanlyOutsideAppBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesEmptyBundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bundle = try #require(Bundle(url: tempDir))
        let info = AppVersionInfo(bundle: bundle)
        #expect(info.name == "Perglasses")
        #expect(info.shortVersion == "0.2.1")
        #expect(info.build == "3")
        #expect(info.displayVersion == "Version 0.2.1 (3)")
    }
}
