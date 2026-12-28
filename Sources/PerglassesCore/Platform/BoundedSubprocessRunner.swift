import Darwin
import Foundation
import os

/// Outcome of a bounded subprocess invocation run via `BoundedSubprocessRunner`.
public struct BoundedSubprocessResult: Sendable, Equatable {
    public let exitStatus: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool
    public let launchFailed: Bool
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool

    public init(
        exitStatus: Int32,
        stdout: Data,
        stderr: Data,
        timedOut: Bool,
        launchFailed: Bool = false,
        stdoutTruncated: Bool = false,
        stderrTruncated: Bool = false
    ) {
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.launchFailed = launchFailed
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
    }

    public var succeeded: Bool { !timedOut && !launchFailed && exitStatus == 0 }

    public var stdoutString: String {
        Self.decodeUTF8LosslesslyTrimmingSplitTail(stdout, truncated: stdoutTruncated)
    }

    public var stderrString: String {
        Self.decodeUTF8LosslesslyTrimmingSplitTail(stderr, truncated: stderrTruncated)
    }

    /// Decodes UTF-8 without discarding the entire buffer if byte-cap truncation sliced a multi-byte scalar.
    private static func decodeUTF8LosslesslyTrimmingSplitTail(_ data: Data, truncated: Bool) -> String {
        guard !data.isEmpty else { return "" }
        if !truncated, let exact = String(data: data, encoding: .utf8) {
            return exact
        }
        var slice = data
        if truncated {
            // Trim up to 3 trailing bytes if they form an incomplete multi-byte UTF-8 sequence.
            var trimmed = 0
            while trimmed < 4, !slice.isEmpty {
                if let valid = String(data: slice, encoding: .utf8) {
                    return valid
                }
                let last = slice[slice.index(before: slice.endIndex)]
                // Only drop UTF-8 continuation bytes (10xxxxxx) or a trailing multi-byte lead byte (11xxxxxx).
                guard last >= 0x80 else { break }
                slice = slice.dropLast()
                trimmed += 1
                // Once we drop the lead byte (11xxxxxx), stop trimming.
                if (last & 0xC0) == 0xC0 { break }
            }
        }
        return String(decoding: slice, as: UTF8.self)
    }
}

/// Deadlock-free bounded subprocess runner shared across Perglasses targets.
///
/// Concurrently drains `stdout` and `stderr` pipes on background threads *before* waiting for process
/// termination or timeout, eliminating >64 KB kernel pipe-buffer deadlocks and termination races.
public enum BoundedSubprocessRunner {
    private static let drainQueue = DispatchQueue(
        label: "Perglasses.subprocess.drain",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let utilityDrainQueue = DispatchQueue(
        label: "Perglasses.subprocess.drain.utility",
        qos: .utility,
        attributes: .concurrent
    )

    /// Runs `executablePath` synchronously (intended for background queues / detached tasks) with strict timeout
    /// and concurrent pipe draining.
    public static func run(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 5.0,
        maxOutputBytes: Int? = 4 * 1024 * 1024,
        captureStderr: Bool = true,
        stdinData: Data? = nil,
        qos: DispatchQoS = .userInitiated
    ) -> BoundedSubprocessResult {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return BoundedSubprocessResult(exitStatus: -1, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        switch qos {
        case .background: process.qualityOfService = .background
        case .utility: process.qualityOfService = .utility
        default: process.qualityOfService = .userInitiated
        }
        let stdinPipe: Pipe? = stdinData != nil ? Pipe() : nil
        process.standardInput = stdinPipe ?? FileHandle.nullDevice

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        let stderrPipe: Pipe? = captureStderr ? Pipe() : nil
        process.standardError = stderrPipe ?? FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdinPipe?.fileHandleForReading.close()
            try? stdinPipe?.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            if let stderrPipe {
                try? stderrPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForWriting.close()
            }
            return BoundedSubprocessResult(exitStatus: -1, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }

        // Close parent copies of write ends so EOF arrives immediately when the child exits.
        try? stdinPipe?.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        if let stderrPipe {
            try? stderrPipe.fileHandleForWriting.close()
        }

        let activeDrainQueue = (qos == .utility || qos == .background) ? utilityDrainQueue : drainQueue
        if let stdinPipe, let stdinData {
            activeDrainQueue.async {
                defer { try? stdinPipe.fileHandleForWriting.close() }
                try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
            }
        }

        let stdoutBox = OSAllocatedUnfairLock(initialState: (data: Data(), truncated: false))
        let stderrBox = OSAllocatedUnfairLock(initialState: (data: Data(), truncated: false))
        let drainGroup = DispatchGroup()

        drainGroup.enter()
        activeDrainQueue.async {
            defer { drainGroup.leave() }
            drain(handle: stdoutPipe.fileHandleForReading, into: stdoutBox, maxBytes: maxOutputBytes)
        }

        if let stderrPipe {
            drainGroup.enter()
            activeDrainQueue.async {
                defer { drainGroup.leave() }
                drain(handle: stderrPipe.fileHandleForReading, into: stderrBox, maxBytes: maxOutputBytes)
            }
        }

        let effectiveTimeout = max(0.01, timeoutSeconds)
        let waitResult = exitSemaphore.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            let pid = process.processIdentifier
            if process.isRunning {
                process.terminate()
                _ = Darwin.kill(pid, SIGTERM)
            }
            if exitSemaphore.wait(timeout: .now() + .milliseconds(200)) == .timedOut, process.isRunning {
                _ = Darwin.kill(pid, SIGKILL)
                _ = exitSemaphore.wait(timeout: .now() + .milliseconds(200))
            }
            try? stdoutPipe.fileHandleForReading.close()
            if let stderrPipe {
                try? stderrPipe.fileHandleForReading.close()
            }
            _ = drainGroup.wait(timeout: .now() + .milliseconds(300))
            let outState = stdoutBox.withLock { $0 }
            let errState = stderrBox.withLock { $0 }
            return BoundedSubprocessResult(
                exitStatus: -1,
                stdout: outState.data,
                stderr: errState.data,
                timedOut: true,
                stdoutTruncated: outState.truncated,
                stderrTruncated: errState.truncated
            )
        }

        // Wait boundedly for readers to finish draining buffered pipe bytes after child exit.
        // Fail closed (`timedOut: true`) if draining ever times out so callers never treat empty/partial
        // stdout as a valid zero-item result (e.g. `git ls-files` under heavy CPU load).
        var drainTimedOut = false
        if drainGroup.wait(timeout: .now() + .seconds(10)) == .timedOut {
            drainTimedOut = true
            try? stdoutPipe.fileHandleForReading.close()
            if let stderrPipe {
                try? stderrPipe.fileHandleForReading.close()
            }
            _ = drainGroup.wait(timeout: .now() + .milliseconds(500))
        }

        let outState = stdoutBox.withLock { $0 }
        let errState = stderrBox.withLock { $0 }
        return BoundedSubprocessResult(
            exitStatus: drainTimedOut ? -1 : process.terminationStatus,
            stdout: outState.data,
            stderr: errState.data,
            timedOut: drainTimedOut,
            stdoutTruncated: outState.truncated,
            stderrTruncated: errState.truncated
        )
    }

    /// Reads until EOF so the child never stalls on a full kernel pipe buffer, capping retained bytes to `maxBytes`.
    private static func drain(
        handle: FileHandle,
        into box: OSAllocatedUnfairLock<(data: Data, truncated: Bool)>,
        maxBytes: Int?
    ) {
        defer { try? handle.close() }
        while true {
            let chunk = (try? handle.read(upToCount: 65536)) ?? Data()
            if chunk.isEmpty { break }
            box.withLock { state in
                if let maxBytes {
                    let remaining = maxBytes - state.data.count
                    if remaining > 0 {
                        state.data.append(chunk.prefix(remaining))
                        if chunk.count > remaining {
                            state.truncated = true
                        }
                    } else {
                        state.truncated = true
                    }
                } else {
                    state.data.append(chunk)
                }
            }
        }
    }
}
