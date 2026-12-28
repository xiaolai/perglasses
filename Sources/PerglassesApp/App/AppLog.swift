import Foundation

/// Timestamped lines in `<index folder>/app.log` and on stderr. This is how the app gets measured during
/// development (launch, sync, search and indexing timings), so lines say what happened and how long it took.
nonisolated final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    static let maxBytes: UInt64 = 5 * 1024 * 1024
    private let lock = NSLock()
    private var file: FileHandle?
    private var logURL: URL?
    private var bytesWritten: UInt64 = 0

    func open(in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("app.log")
        lock.withLock {
            logURL = url
            rotateIfNeededLocked(at: url, incoming: 0)
            openLocked(url)
        }
    }

    func write(_ message: String) {
        let data = Data("\(Self.timestamp()) \(message)\n".utf8)
        lock.withLock {
            if let url = logURL, bytesWritten + UInt64(data.count) > Self.maxBytes {
                rotateIfNeededLocked(at: url, incoming: UInt64(data.count))
                openLocked(url)
            }
            file?.write(data)
            bytesWritten += UInt64(data.count)
        }
        FileHandle.standardError.write(data)
    }

    private func openLocked(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            file = nil
            bytesWritten = 0
            return
        }
        bytesWritten = handle.seekToEndOfFile()
        file = handle
    }

    private func rotateIfNeededLocked(at url: URL, incoming: UInt64) {
        let currentSize = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0)
        guard currentSize + incoming > Self.maxBytes else { return }
        try? file?.close()
        file = nil
        bytesWritten = 0
        let backup = url.deletingLastPathComponent().appendingPathComponent("app.log.1")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
    }

    /// Local wall-clock time with milliseconds, e.g. "03:41:07.218".
    static func timestamp() -> String {
        var now = timeval()
        gettimeofday(&now, nil)
        var seconds = now.tv_sec
        var parts = tm()
        localtime_r(&seconds, &parts)
        return String(format: "%02d:%02d:%02d.%03d", parts.tm_hour, parts.tm_min, parts.tm_sec, now.tv_usec / 1000)
    }
}

nonisolated func log(_ message: String) {
    AppLog.shared.write(message)
}

/// Milliseconds from `start` to `end` (default: now), for log lines.
nonisolated func ms(since start: Date, until end: Date = Date()) -> String {
    String(format: "%.0f ms", end.timeIntervalSince(start) * 1000)
}
