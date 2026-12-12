import AppKit
import ApplicationServices
import os
import PerglassesCore
import PerglassesLauncher
import UserNotifications

/// `<2ms` synchronous Context-by-Reference snapshotter for `PerglassesApp`.
/// Captures ONLY in-memory metadata & opaque handles (ZERO AX tree walks, ZERO AppleEvents, ZERO payload reads).
extension ContextPacket {
    @MainActor
    static func captureLive(indexGenID: UInt64 = 0) -> ContextPacket {
        let front = NSWorkspace.shared.frontmostApplication
        let isSelf = front?.bundleIdentifier == Bundle.main.bundleIdentifier
        let bundleID = isSelf ? nil : front?.bundleIdentifier
        let appName = isSelf ? nil : front?.localizedName
        let pid = isSelf ? nil : front?.processIdentifier

        let pb = NSPasteboard.general
        let types = (pb.types ?? []).map(\.rawValue)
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

/// Lazy gated `ContextResolver` enforcing PID liveness, `changeCount` staleness, and `ClipboardPrivacyFilter`.
final class LiveContextResolver: ContextResolver, @unchecked Sendable {
    func resolveSelection(_ handle: ContextPacket.SelectionHandle) async throws -> String? {
        try await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: handle.pid), !app.isTerminated else {
                throw ContextError.staleHandle("Target app exited")
            }
            guard AXIsProcessTrusted() else { return nil }
            let appEl = AXUIElementCreateApplication(handle.pid)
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

    func resolveFinderPaths(_ handle: ContextPacket.FinderSelectionHandle) async throws -> [String] {
        try await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: handle.pid), !app.isTerminated else {
                throw ContextError.staleHandle("Finder exited")
            }
            // Fast non-blocking Finder selection lookup via NSAppleScript only when explicitly requested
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
            let types = (pb.types ?? []).map(\.rawValue)
            let front = NSWorkspace.shared.frontmostApplication
            if ClipboardPrivacyFilter.shouldBlock(
                pasteboardTypes: types,
                frontmostBundleID: front?.bundleIdentifier,
                frontmostAppName: front?.localizedName
            ) {
                throw ContextError.concealedContent
            }
            return pb.string(forType: .string)
        }
    }
}

/// Bridges `RecipeExecutor` to `PerglassesApp` host services (`AutoPasteService`, `WindowManager`, `SynthesisEngine`, `ControlClient`).
/// Strictly human-only — NEVER exposed to MCP or XPC.
final class RecipeHostBridge: RecipeHostDelegate, @unchecked Sendable {
    private let autoPaste: AutoPasteService
    private let clipboardMonitor: ClipboardMonitor?
    private let windowManager: WindowManager
    private let synthesisEngine: SynthesisEngine
    private let synthesisConfigProvider: @Sendable () -> SynthesisConfig
    private let searchTrigger: @MainActor @Sendable (String) -> Void

    init(
        autoPaste: AutoPasteService,
        clipboardMonitor: ClipboardMonitor?,
        windowManager: WindowManager,
        synthesisEngine: SynthesisEngine,
        synthesisConfigProvider: @escaping @Sendable () -> SynthesisConfig,
        searchTrigger: @escaping @MainActor @Sendable (String) -> Void
    ) {
        self.autoPaste = autoPaste
        self.clipboardMonitor = clipboardMonitor
        self.windowManager = windowManager
        self.synthesisEngine = synthesisEngine
        self.synthesisConfigProvider = synthesisConfigProvider
        self.searchTrigger = searchTrigger
    }

    func pasteText(_ text: String, autoPaste shouldAutoPaste: Bool) async throws -> String? {
        await MainActor.run {
            let previous = NSPasteboard.general.string(forType: .string)
            self.autoPaste.pasteText(
                text,
                autoPaste: shouldAutoPaste,
                clipboardMonitor: self.clipboardMonitor,
                hidePanel: nil,
                completion: nil
            )
            return previous
        }
    }

    func openPathOrApp(_ path: String, revealInFinder: Bool) async throws {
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
        await MainActor.run {
            self.windowManager.perform(action, targetApp: self.autoPaste.targetApplication)
        }
    }

    func undoLastWindowLayout() async throws {
        _ = await MainActor.run {
            self.windowManager.perform(.restore, targetApp: self.autoPaste.targetApplication)
        }
    }

    func lookupDictionary(_ query: String) async -> String? {
        NativeDictionary.lookup(query)?.definition
    }

    func searchIndex(_ query: String, kind: String?) async -> String {
        await MainActor.run {
            self.searchTrigger(query)
        }
        return "Opened search for “\(query)”"
    }

    func notify(title: String, body: String) async {
        await MainActor.run {
            log("recipe notify: \(title) — \(body)")
        }
    }

    func runAIVerb(instruction: String, input: String) async throws -> String {
        let cfg = synthesisConfigProvider()
        return try await synthesisEngine.executeAIVerb(instruction: instruction, input: input, config: cfg)
    }

    func runSignedScript(executablePath: String, argv: [String], timeoutMs: Int) async throws -> String {
        let clampedTimeout = max(500, min(timeoutMs, 30_000))
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = argv
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: RecipeExecutionError.stepFailed(error.localizedDescription))
                    return
                }
                let captured = OSAllocatedUnfairLock(initialState: Data())
                let drainGroup = DispatchGroup()
                drainGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { drainGroup.leave() }
                    let handle = pipe.fileHandleForReading
                    while true {
                        let chunk = handle.availableData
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
                    process.terminate()
                    continuation.resume(throwing: RecipeExecutionError.stepFailed("Tool timed out (\(clampedTimeout) ms)"))
                    return
                }
                drainGroup.wait()
                let output = captured.withLock {
                    String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                if process.terminationStatus != 0 {
                    continuation.resume(throwing: RecipeExecutionError.stepFailed(
                        output.isEmpty ? "Exited with status \(process.terminationStatus)" : String(output.prefix(200))
                    ))
                } else {
                    continuation.resume(returning: output)
                }
            }
        }
    }
}
