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

    public init(
        exitStatus: Int32,
        stdout: Data,
        stderr: Data,
        timedOut: Bool,
        launchFailed: Bool = false
    ) {
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.launchFailed = launchFailed
    }

    public var succeeded: Bool { !timedOut && !launchFailed && exitStatus == 0 }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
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

    /// Runs `executablePath` synchronously (intended for background queues / detached tasks) with strict timeout
    /// and concurrent pipe draining.
    public static func run(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 5.0,
        maxOutputBytes: Int? = 4 * 1024 * 1024,
        captureStderr: Bool = true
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
        process.standardInput = FileHandle.nullDevice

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
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            if let stderrPipe {
                try? stderrPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForWriting.close()
            }
            return BoundedSubprocessResult(exitStatus: -1, stdout: Data(), stderr: Data(), timedOut: false, launchFailed: true)
        }

        // Close parent copies of write ends so EOF arrives immediately when the child exits.
        try? stdoutPipe.fileHandleForWriting.close()
        if let stderrPipe {
            try? stderrPipe.fileHandleForWriting.close()
        }

        let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
        let stderrBox = OSAllocatedUnfairLock(initialState: Data())
        let drainGroup = DispatchGroup()

        drainGroup.enter()
        drainQueue.async {
            defer { drainGroup.leave() }
            drain(handle: stdoutPipe.fileHandleForReading, into: stdoutBox, maxBytes: maxOutputBytes)
        }

        if let stderrPipe {
            drainGroup.enter()
            drainQueue.async {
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
            return BoundedSubprocessResult(
                exitStatus: -1,
                stdout: stdoutBox.withLock { $0 },
                stderr: stderrBox.withLock { $0 },
                timedOut: true
            )
        }

        // Wait boundedly for readers to finish draining buffered pipe bytes after child exit.
        if drainGroup.wait(timeout: .now() + .seconds(2)) == .timedOut {
            try? stdoutPipe.fileHandleForReading.close()
            if let stderrPipe {
                try? stderrPipe.fileHandleForReading.close()
            }
            _ = drainGroup.wait(timeout: .now() + .milliseconds(200))
        }

        return BoundedSubprocessResult(
            exitStatus: process.terminationStatus,
            stdout: stdoutBox.withLock { $0 },
            stderr: stderrBox.withLock { $0 },
            timedOut: false
        )
    }

    /// Reads until EOF so the child never stalls on a full kernel pipe buffer, capping retained bytes to `maxBytes`.
    private static func drain(handle: FileHandle, into box: OSAllocatedUnfairLock<Data>, maxBytes: Int?) {
        defer { try? handle.close() }
        while true {
            let chunk = (try? handle.read(upToCount: 8192)) ?? Data()
            if chunk.isEmpty { break }
            box.withLock { buf in
                if let maxBytes {
                    let remaining = maxBytes - buf.count
                    if remaining > 0 {
                        buf.append(chunk.prefix(remaining))
                    }
                } else {
                    buf.append(chunk)
                }
            }
        }
    }
}
