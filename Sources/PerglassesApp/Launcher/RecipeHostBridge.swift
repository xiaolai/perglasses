import AppKit
import ApplicationServices
import Darwin
import os
import PerglassesCore
import PerglassesLauncher
import UserNotifications

/// Tracks protected/concealed clipboard generations across app switches so copies originating from
/// password vaults (Claviger, 1Password, Keychain, Passwords, Bitwarden, KeePassXC, SecurityAgent)
/// remain blocked even after the user switches to a different frontmost app.
final class ClipboardProvenanceTracker {
    private var protectedGenerations: Set<Int> = []
    private var generationOrder: [Int] = []
    private var lastBlockedAppDeactivatedAt: Date = .distantPast
    private var lastSeenChangeCount: Int = NSPasteboard.general.changeCount
    private var deactivateObserver: NSObjectProtocol?

    func start() {
        guard deactivateObserver == nil else { return }
        lastSeenChangeCount = NSPasteboard.general.changeCount
        deactivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundle = app?.bundleIdentifier
            let name = app?.localizedName
            MainActor.assumeIsolated {
                guard let self else { return }
                if ClipboardPrivacyFilter.shouldBlock(pasteboardTypes: [], frontmostBundleID: bundle, frontmostAppName: name) {
                    self.lastBlockedAppDeactivatedAt = Date()
                    self.markProtected(changeCount: NSPasteboard.general.changeCount)
                }
            }
        }
    }

    func stop() {
        if let deactivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(deactivateObserver)
            self.deactivateObserver = nil
        }
    }

    func markProtected(changeCount: Int) {
        if protectedGenerations.insert(changeCount).inserted {
            generationOrder.append(changeCount)
            if generationOrder.count > 128 {
                let oldest = generationOrder.removeFirst()
                protectedGenerations.remove(oldest)
            }
        }
    }

    /// Evaluates whether the current `NSPasteboard.general` generation is concealed, transient, or
    /// originated from a protected vault app (including across an app switch).
    func isCurrentPasteboardProtected() -> Bool {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        let types = (pb.types ?? []).map(\.rawValue)
        let front = NSWorkspace.shared.frontmostApplication

        if protectedGenerations.contains(current) {
            return true
        }
        if Date().timeIntervalSince(lastBlockedAppDeactivatedAt) < 1.5 {
            markProtected(changeCount: current)
            return true
        }
        if ClipboardPrivacyFilter.shouldBlock(
            pasteboardTypes: types,
            frontmostBundleID: front?.bundleIdentifier,
            frontmostAppName: front?.localizedName
        ) {
            markProtected(changeCount: current)
            return true
        }
        lastSeenChangeCount = current
        return false
    }

    /// Reads plain string from `NSPasteboard.general` ONLY if the generation is unprotected both
    /// BEFORE and AFTER the payload read (closing TOCTOU pasteboard-swap races).
    func readSafeString(expectedChangeCount: Int? = nil) -> (text: String, changeCount: Int)? {
        let pb = NSPasteboard.general
        let before = pb.changeCount
        if let expectedChangeCount, before != expectedChangeCount {
            return nil
        }
        guard !isCurrentPasteboardProtected() else {
            return nil
        }
        guard let text = pb.string(forType: .string) else {
            return nil
        }
        // Post-read generation & provenance re-check: reject if another process mutated pasteboard mid-read.
        guard pb.changeCount == before, !isCurrentPasteboardProtected() else {
            return nil
        }
        return (text, before)
    }
}

/// `<2ms` synchronous Context-by-Reference snapshotter for `PerglassesApp`.
/// Captures ONLY in-memory metadata & opaque handles (ZERO AX tree walks, ZERO AppleEvents, ZERO payload reads).
extension ContextPacket {
    @MainActor
    static func captureLive(provenance: ClipboardProvenanceTracker? = nil, indexGenID: UInt64 = 0) -> ContextPacket {
        let front = NSWorkspace.shared.frontmostApplication
        let isSelf = front?.bundleIdentifier == Bundle.main.bundleIdentifier
        let bundleID = isSelf ? nil : front?.bundleIdentifier
        let appName = isSelf ? nil : front?.localizedName
        let pid = isSelf ? nil : front?.processIdentifier

        let pb = NSPasteboard.general
        var types = (pb.types ?? []).map(\.rawValue)
        if provenance?.isCurrentPasteboardProtected() == true,
           !types.contains("org.nspasteboard.ConcealedType") {
            types.append("org.nspasteboard.ConcealedType")
        }

        let kind: String?
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) {
            kind = "file"
        } else if types.contains(NSPasteboard.PasteboardType.string.rawValue) {
            kind = "text"
        } else if types.contains(NSPasteboard.PasteboardType.png.rawValue)
                    || types.contains(NSPasteboard.PasteboardType.tiff.rawValue) {
            kind = "image"
        } else {
            kind = nil
        }

        return ContextPacket.capture(
            frontmostBundleID: bundleID,
            frontmostAppName: appName,
            frontmostPID: pid,
            pasteboardTypes: types,
            pasteboardChangeCount: pb.changeCount,
            pasteboardKind: kind,
            pasteboardPreviewByteCount: 0,
            indexGenID: indexGenID
        )
    }
}

/// Reads currently selected text via Accessibility from an external app, enforcing vault privacy filter.
enum LiveSelectionReader {
    static func readSelectedText(pid: pid_t, expectedBundleID: String? = nil) -> String? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return nil
        }
        if let expectedBundleID, app.bundleIdentifier != expectedBundleID {
            return nil
        }
        if ClipboardPrivacyFilter.shouldBlock(
            pasteboardTypes: [],
            frontmostBundleID: app.bundleIdentifier,
            frontmostAppName: app.localizedName
        ) {
            return nil
        }
        guard AXIsProcessTrusted() else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedRef as! AXUIElement, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
           let text = selectedRef as? String, !text.isEmpty {
            return text
        }
        return nil
    }
}

/// Lazy gated `ContextResolver` enforcing PID + bundleID liveness, pre+post `changeCount` staleness,
/// and cross-app-switch `ClipboardProvenanceTracker` protection.
final class LiveContextResolver: ContextResolver, @unchecked Sendable {
    private let provenance: ClipboardProvenanceTracker

    init(provenance: ClipboardProvenanceTracker) {
        self.provenance = provenance
    }

    func resolveSelection(_ handle: ContextPacket.SelectionHandle) async throws -> String? {
        try await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: handle.pid),
                  !app.isTerminated,
                  app.bundleIdentifier == handle.bundleID else {
                throw ContextError.staleHandle("Target app exited or PID changed")
            }
            if ClipboardPrivacyFilter.shouldBlock(
                pasteboardTypes: [],
                frontmostBundleID: app.bundleIdentifier,
                frontmostAppName: app.localizedName
            ) {
                throw ContextError.concealedContent
            }
            return LiveSelectionReader.readSelectedText(pid: handle.pid, expectedBundleID: handle.bundleID)
        }
    }

    func resolveFinderPaths(_ handle: ContextPacket.FinderSelectionHandle) async throws -> [String] {
        try await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: handle.pid),
                  !app.isTerminated,
                  app.bundleIdentifier?.lowercased() == "com.apple.finder" else {
                throw ContextError.staleHandle("Finder exited")
            }
            let script = NSAppleScript(source: "tell application \"Finder\" to get POSIX path of (selection as alias list)")
            var err: NSDictionary?
            guard let desc = script?.executeAndReturnError(&err) else { return [] }
            if desc.numberOfItems > 0 {
                return (1...desc.numberOfItems).compactMap { desc.atIndex($0)?.stringValue }
            }
            return desc.stringValue.map { [$0] } ?? []
        }
    }

    func resolveClipboardText(_ handle: ContextPacket.ClipboardHandle) async throws -> String? {
        try await MainActor.run {
            let pb = NSPasteboard.general
            guard pb.changeCount == handle.changeCount else {
                throw ContextError.staleHandle("Clipboard changed since panel opened")
            }
            if provenance.isCurrentPasteboardProtected() {
                throw ContextError.concealedContent
            }
            guard let safe = provenance.readSafeString(expectedChangeCount: handle.changeCount) else {
                if pb.changeCount != handle.changeCount {
                    throw ContextError.staleHandle("Clipboard changed during read")
                }
                if provenance.isCurrentPasteboardProtected() {
                    throw ContextError.concealedContent
                }
                return nil
            }
            return safe.text
        }
    }
}

/// Bridges `RecipeExecutor` to `PerglassesApp` host services (`AutoPasteService`, `WindowManager`, `SynthesisEngine`).
/// Strictly human-only — NEVER exposed to MCP or XPC.
final class RecipeHostBridge: RecipeHostDelegate, @unchecked Sendable {
    private let autoPaste: AutoPasteService
    private let clipboardMonitor: ClipboardMonitor?
    private let provenance: ClipboardProvenanceTracker
    private let windowManager: WindowManager
    private let synthesisEngine: SynthesisEngine
    private let synthesisConfigProvider: @Sendable () -> SynthesisConfig
    private let searchTrigger: @MainActor @Sendable (String, String?) -> Void

    init(
        autoPaste: AutoPasteService,
        clipboardMonitor: ClipboardMonitor?,
        provenance: ClipboardProvenanceTracker,
        windowManager: WindowManager,
        synthesisEngine: SynthesisEngine,
        synthesisConfigProvider: @escaping @Sendable () -> SynthesisConfig,
        searchTrigger: @escaping @MainActor @Sendable (String, String?) -> Void
    ) {
        self.autoPaste = autoPaste
        self.clipboardMonitor = clipboardMonitor
        self.provenance = provenance
        self.windowManager = windowManager
        self.synthesisEngine = synthesisEngine
        self.synthesisConfigProvider = synthesisConfigProvider
        self.searchTrigger = searchTrigger
    }

    func pasteText(_ text: String, autoPaste shouldAutoPaste: Bool) async throws -> String? {
        try await pasteTextWithRecord(text, autoPaste: shouldAutoPaste).previousText
    }

    func pasteTextWithRecord(_ text: String, autoPaste shouldAutoPaste: Bool) async throws -> PasteWriteOutcome {
        await MainActor.run {
            // Atomically check live provenance + capture previous text + write + capture exact written changeCount.
            let previous = self.provenance.readSafeString()?.text
            let writtenCount = self.autoPaste.pasteText(
                text,
                autoPaste: shouldAutoPaste,
                clipboardMonitor: self.clipboardMonitor,
                hidePanel: nil,
                completion: nil
            )
            return PasteWriteOutcome(previousText: previous, writtenChangeCount: writtenCount)
        }
    }

    func restoreClipboardText(_ text: String, expectedChangeCount: Int?) async throws -> (restored: Bool, newChangeCount: Int?) {
        await MainActor.run {
            // Fail closed on legacy records lacking a bound expectedChangeCount so unrelated clipboards are NEVER overwritten.
            guard let expectedChangeCount else { return (false, nil) }
            let pb = NSPasteboard.general
            guard pb.changeCount == expectedChangeCount else {
                return (false, nil)
            }
            if self.provenance.isCurrentPasteboardProtected() {
                return (false, nil)
            }
            pb.clearContents()
            guard pb.setString(text, forType: .string) else {
                return (false, nil)
            }
            let newCount = pb.changeCount
            self.clipboardMonitor?.ignoreCurrentChange()
            return (true, newCount)
        }
    }

    func openPathOrApp(_ path: String, revealInFinder: Bool) async throws {
        try RecipeValidator.validateSafePath(path)
        await MainActor.run {
            let url = URL(fileURLWithPath: path)
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else if path.lowercased().hasSuffix(".app") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func openURL(_ url: URL) async throws {
        await MainActor.run {
            _ = NSWorkspace.shared.open(url)
        }
    }

    func performWindowAction(_ action: WindowAction) async throws -> String {
        let record = try await performWindowActionWithRecord(action)
        return record.title
    }

    func performWindowActionWithRecord(_ action: WindowAction) async throws -> WindowMutationRecord {
        let outcome = await MainActor.run {
            self.windowManager.performWithRecord(action, targetApp: self.autoPaste.targetApplication)
        }
        guard outcome.succeeded else {
            throw RecipeExecutionError.stepFailed(outcome.message)
        }
        return WindowMutationRecord(
            title: outcome.message,
            windowKey: outcome.windowKey,
            previousFrame: outcome.previousQuartzFrame,
            appliedFrame: outcome.appliedQuartzFrame
        )
    }

    func undoLastWindowLayout() async throws {
        _ = await MainActor.run {
            self.windowManager.perform(.restore, targetApp: self.autoPaste.targetApplication)
        }
    }

    func undoWindowLayout(windowKey: String?, previousFrame: CGRect?, appliedFrame: CGRect?) async throws -> Bool {
        await MainActor.run {
            guard let windowKey, let previousFrame else {
                // Fail closed: never consume an unrelated focused window's restore stack.
                return false
            }
            return self.windowManager.restoreSpecificWindow(
                windowKey: windowKey,
                previousQuartzFrame: previousFrame,
                expectedCurrentFrame: appliedFrame
            )
        }
    }

    func lookupDictionary(_ query: String) async -> String? {
        NativeDictionary.lookup(query)?.definition
    }

    func searchIndex(_ query: String, kind: String?) async -> String {
        await MainActor.run {
            self.searchTrigger(query, kind)
        }
        return "Opened search"
    }

    func notify(title: String, body: String) async {
        // Metadata-only log: NEVER write expanded clipboard/selection strings to app.log.
        await MainActor.run {
            log("recipe notify: delivered")
        }
    }

    func runAIVerb(instruction: String, input: String) async throws -> String {
        let cfg = synthesisConfigProvider()
        return try await synthesisEngine.executeAIVerb(instruction: instruction, input: input, config: cfg)
    }

    func runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) async throws -> String {
        try await runSignedScript(executablePath: executablePath, expectedBinarySHA256: nil, argv: argv, timeoutMs: timeoutMs)
    }

    func runSignedScript(
        executablePath: String,
        expectedBinarySHA256: String?,
        argv: [String],
        timeoutMs: Int
    ) async throws -> String {
        let clampedTimeout = max(500, min(timeoutMs, 30_000))
        return try await Self.runBoundedProcess(
            executablePath: executablePath,
            expectedBinarySHA256: expectedBinarySHA256,
            validateSignedExecutable: true,
            argv: argv,
            environment: nil,
            timeoutMs: clampedTimeout
        )
    }

    /// Runs a child process with hard deadline, process-group SIGTERM->SIGKILL escalation, pipe fd closure,
    /// and bounded output drain so runaway grandchildren can never hang the caller or survive timeout.
    /// When `validateSignedExecutable` is `true`, validates canonical symlink-resolved executable path and
    /// verifies `SHA-256 == expectedBinarySHA256` immediately before `process.run()` on the spawn thread.
    nonisolated static func runBoundedProcess(
        executablePath: String,
        expectedBinarySHA256: String? = nil,
        validateSignedExecutable: Bool = false,
        argv: [String],
        environment: [String: String]?,
        timeoutMs: Int
    ) async throws -> String {
        let clampedTimeout = max(500, min(timeoutMs, 30_000))
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let spawnPath: String
                if validateSignedExecutable {
                    do {
                        let (canonicalPath, liveSHA) = try RecipeValidator.validateExecutablePath(executablePath, requireExists: true)
                        guard let liveSHA, !liveSHA.isEmpty else {
                            continuation.resume(throwing: RecipeExecutionError.stepFailed("Executable binary could not be verified"))
                            return
                        }
                        if let expectedBinarySHA256, liveSHA != expectedBinarySHA256 {
                            continuation.resume(throwing: RecipeExecutionError.stepFailed("Executable binary SHA-256 mismatch against approved digest"))
                            return
                        }
                        spawnPath = canonicalPath
                    } catch {
                        continuation.resume(throwing: RecipeExecutionError.stepFailed("Executable validation failed"))
                        return
                    }
                } else {
                    spawnPath = executablePath
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: spawnPath)
                process.arguments = argv
                if let environment { process.environment = environment }
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    try? pipe.fileHandleForReading.close()
                    try? pipe.fileHandleForWriting.close()
                    continuation.resume(throwing: RecipeExecutionError.stepFailed("Executable failed to start"))
                    return
                }
                // Close parent copy of write end so EOF arrives promptly when child exits.
                try? pipe.fileHandleForWriting.close()
                let pid = process.processIdentifier
                let hasProcessGroup = (setpgid(pid, pid) == 0)

                func terminateTree(forceKill: Bool) {
                    let sig = forceKill ? SIGKILL : SIGTERM
                    if hasProcessGroup {
                        _ = Darwin.kill(-pid, sig)
                    }
                    _ = Darwin.kill(pid, sig)
                    if !forceKill { process.terminate() }
                }

                let captured = OSAllocatedUnfairLock(initialState: Data())
                let drainGroup = DispatchGroup()
                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { drainGroup.leave() }
                    let handle = pipe.fileHandleForReading
                    while true {
                        let chunk = (try? handle.read(upToCount: 4096)) ?? Data()
                        if chunk.isEmpty { break }
                        captured.withLock { buf in
                            if buf.count < 8192 { buf.append(chunk.prefix(8192 - buf.count)) }
                        }
                    }
                }

                let exitGroup = DispatchGroup()
                exitGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    process.waitUntilExit()
                    exitGroup.leave()
                }

                if exitGroup.wait(timeout: .now() + .milliseconds(clampedTimeout)) == .timedOut {
                    terminateTree(forceKill: false)
                    _ = exitGroup.wait(timeout: .now() + .milliseconds(200))
                    // Always send SIGKILL to process group + PID so surviving descendants are also reaped.
                    terminateTree(forceKill: true)
                    _ = exitGroup.wait(timeout: .now() + .milliseconds(200))
                    try? pipe.fileHandleForReading.close()
                    _ = drainGroup.wait(timeout: .now() + .milliseconds(200))
                    continuation.resume(throwing: RecipeExecutionError.stepFailed("Tool timed out (\(clampedTimeout) ms)"))
                    return
                }

                // Bound drain wait so a grandchild holding stdout open cannot hang indefinitely.
                if drainGroup.wait(timeout: .now() + .milliseconds(400)) == .timedOut {
                    terminateTree(forceKill: false)
                    terminateTree(forceKill: true)
                    try? pipe.fileHandleForReading.close()
                    _ = drainGroup.wait(timeout: .now() + .milliseconds(150))
                } else {
                    try? pipe.fileHandleForReading.close()
                }

                let output = captured.withLock {
                    String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                if process.terminationStatus != 0 {
                    continuation.resume(throwing: RecipeExecutionError.stepFailed(
                        "Exited with status \(process.terminationStatus)"
                    ))
                } else {
                    continuation.resume(returning: output)
                }
            }
        }
    }
}
