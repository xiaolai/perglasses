// Shared platform types and macOS application support paths for Perglasses.
import Foundation

/// A file's own facts, as the crawl records them (`FileSystem.info`).
struct FileInfo {
    let isRegular: Bool   // not a link, device or socket
    let size: Int64
    let mtime: Double     // seconds since 1970, with the fraction the file system keeps
    let inode: UInt64
    let device: UInt64
    /// A cloud placeholder whose contents would be downloaded on read (never read).
    let dataless: Bool
}

extension Data {
    /// Writes the file atomically, replacing what was there so readers never observe a partial write.
    public func writeReplacing(_ url: URL) throws {
        try write(to: url, options: .atomic)
    }
}

/// Where Perglasses keeps its own files on macOS: the model, launcher data, and the index.
public enum AppPaths {
    public static var productName: String { "Perglasses" }

    /// Intentional one-time legacy migration constants preserving existing user indexes & preferences with zero re-indexing.
    public static let legacySupportDirectoryName = "Saltus"
    public static let legacyDefaultsSuite = "com.lixiaolai.saltus.macOS"
    private static let migrationLock = NSLock()
    private nonisolated(unsafe) static var didCheckLegacyMigration = false

    public static var indexingScratchPrefix: String { "\(productName)-" }

    /// macOS: ~/Library/Application Support/Perglasses (read-only getter; never mutates disk on CLI `--help`).
    public static var applicationSupport: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(productName)")
    }

    /// The default index folder (".noindex" keeps Spotlight out of it on a Mac).
    public static var defaultIndex: URL {
        applicationSupport.appendingPathComponent("index.noindex")
    }

    /// Explicitly migrates the legacy Application Support folder once during GUI app startup.
    /// Safe and atomic: if the target already exists or the move fails, leaves existing data untouched.
    public static func migrateLegacySupportDirectoryIfNeeded() {
        migrationLock.lock()
        defer { migrationLock.unlock() }
        guard !didCheckLegacyMigration else { return }
        didCheckLegacyMigration = true
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        _ = migrateLegacySupportDirectoryIfNeeded(inApplicationSupportBase: base, fileManager: fm)
    }

    /// Testable core migration routine operating on a caller-supplied Application Support directory.
    /// Returns `true` iff a migration move was performed; never clobbers an existing `Perglasses` directory.
    @discardableResult
    public static func migrateLegacySupportDirectoryIfNeeded(
        inApplicationSupportBase base: URL,
        fileManager fm: FileManager = .default
    ) -> Bool {
        let legacy = base.appendingPathComponent(legacySupportDirectoryName)
        let target = base.appendingPathComponent(productName)
        guard !fm.fileExists(atPath: target.path), fm.fileExists(atPath: legacy.path) else {
            return false
        }
        do {
            try fm.moveItem(at: legacy, to: target)
            return true
        } catch {
            return false
        }
    }
}
