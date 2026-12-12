import Foundation
import Testing
@testable import PerglassesCore

struct AppMigrationTests {
    private func makeTempSupportBase() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    @Test func migratesLegacySupportDirectoryWhenTargetMissing() throws {
        let base = try makeTempSupportBase()
        defer { try? FileManager.default.removeItem(at: base) }

        let legacyDir = base.appendingPathComponent(AppPaths.legacySupportDirectoryName, isDirectory: true)
        let indexDir = legacyDir.appendingPathComponent("index.noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)
        let sentinel = indexDir.appendingPathComponent("index.sqlite")
        try Data("perglasses-zero-reindex-sentinel".utf8).write(to: sentinel)

        let moved = AppPaths.migrateLegacySupportDirectoryIfNeeded(inApplicationSupportBase: base)
        #expect(moved == true)

        let targetDir = base.appendingPathComponent(AppPaths.productName, isDirectory: true)
        let migratedSentinel = targetDir.appendingPathComponent("index.noindex/index.sqlite")
        #expect(FileManager.default.fileExists(atPath: migratedSentinel.path))
        #expect(!FileManager.default.fileExists(atPath: legacyDir.path))
        let content = try String(contentsOf: migratedSentinel, encoding: .utf8)
        #expect(content == "perglasses-zero-reindex-sentinel")
    }

    @Test func preservesExistingPerglassesDirectoryWithoutClobbering() throws {
        let base = try makeTempSupportBase()
        defer { try? FileManager.default.removeItem(at: base) }

        let legacyDir = base.appendingPathComponent(AppPaths.legacySupportDirectoryName, isDirectory: true)
        let targetDir = base.appendingPathComponent(AppPaths.productName, isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        try Data("legacy-data".utf8).write(to: legacyDir.appendingPathComponent("marker.txt"))
        try Data("current-perglasses-data".utf8).write(to: targetDir.appendingPathComponent("marker.txt"))

        let moved = AppPaths.migrateLegacySupportDirectoryIfNeeded(inApplicationSupportBase: base)
        #expect(moved == false)

        let preserved = try String(contentsOf: targetDir.appendingPathComponent("marker.txt"), encoding: .utf8)
        #expect(preserved == "current-perglasses-data")
        #expect(FileManager.default.fileExists(atPath: legacyDir.appendingPathComponent("marker.txt").path))
    }

    @Test func noOpsCleanlyWhenLegacyDirectoryAbsent() throws {
        let base = try makeTempSupportBase()
        defer { try? FileManager.default.removeItem(at: base) }

        let moved = AppPaths.migrateLegacySupportDirectoryIfNeeded(inApplicationSupportBase: base)
        #expect(moved == false)
        let targetDir = base.appendingPathComponent(AppPaths.productName, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: targetDir.path))
    }
}
