import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PerglassesLauncher

/// Human-only auto-paste service for Clipboard History, Snippets, and Hotkey Actions.
/// Snapshots the previously frontmost application before showing panels, writes the payload to `NSPasteboard.general`,
/// hides the panel if open, and posts a synthetic `⌘V` `CGEvent` when Accessibility is granted (falling back cleanly to
/// copy-only otherwise). Enforces pasteboard provenance and generation ownership before both `⌘V` and restore.
/// Strictly human-only — NEVER exposed to MCP or XPC.
final class AutoPasteService {
    enum Outcome: Equatable {
        case pasted
        case copiedOnlyNoAccessibility
        case failed(String)
    }

    static let restoreClipboardDefaultsKey = "restoreClipboardAfterPaste"

    private(set) var targetApplication: NSRunningApplication?
    private let provenance: ClipboardProvenanceTracker
    private var pasteGeneration: UInt64 = 0

    init(provenance: ClipboardProvenanceTracker = ClipboardProvenanceTracker()) {
        self.provenance = provenance
    }

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    var restoreClipboardAfterPaste: Bool {
        get { AppSettings.defaults.bool(forKey: Self.restoreClipboardDefaultsKey) }
        set { AppSettings.defaults.set(newValue, forKey: Self.restoreClipboardDefaultsKey) }
    }

    /// Captures the currently frontmost external application before Perglasses shows a floating panel.
    func captureFrontmostApplication() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        targetApplication = front
    }

    /// Writes `text` to the pasteboard and optionally triggers synthetic `⌘V` into the target application.
    /// Returns the exact pasteboard `changeCount` written (or `nil` if the write failed).
    @discardableResult
    func pasteText(
        _ text: String,
        autoPaste: Bool = true,
        clipboardMonitor: ClipboardMonitor?,
        hidePanel: (() -> Void)? = nil,
        completion: ((Outcome) -> Void)? = nil
    ) -> Int? {
        let pb = NSPasteboard.general
        // NEVER save concealed/vault clipboard content (republishing it later would strip concealment markers!).
        let savedText = (autoPaste && restoreClipboardAfterPaste) ? provenance.readSafeString()?.text : nil
        pb.clearContents()
        guard pb.setString(text, forType: .string) else {
            completion?(.failed("Could not write to clipboard"))
            return nil
        }
        let writtenChangeCount = pb.changeCount
        clipboardMonitor?.ignoreCurrentChange()

        finishPaste(
            autoPaste: autoPaste,
            savedText: savedText,
            writtenChangeCount: writtenChangeCount,
            clipboardMonitor: clipboardMonitor,
            hidePanel: hidePanel,
            completion: completion
        )
        return writtenChangeCount
    }

    /// Restores a stored `ClipboardItem` (text, file URLs, or image) to `NSPasteboard.general` and optionally auto-pastes.
    func pasteClipboardItem(
        _ item: ClipboardItem,
        autoPaste: Bool = true,
        clipboardMonitor: ClipboardMonitor?,
        hidePanel: (() -> Void)? = nil,
        completion: ((Outcome) -> Void)? = nil
    ) {
        let pb = NSPasteboard.general
        // NEVER save concealed/vault clipboard content before overwriting.
        let savedText = (autoPaste && restoreClipboardAfterPaste) ? provenance.readSafeString()?.text : nil

        let wrote: Bool
        switch item.kind {
        case .text:
            guard let text = item.text else {
                completion?(.failed("Clipboard item has no text"))
                return
            }
            pb.clearContents()
            wrote = pb.setString(text, forType: .string)
        case .fileURL:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else {
                completion?(.failed("No file paths in clipboard item"))
                return
            }
            pb.clearContents()
            wrote = pb.writeObjects(urls)
        case .image:
            guard let path = item.blobPath, let img = NSImage(contentsOfFile: path) else {
                completion?(.failed("Image is no longer available"))
                return
            }
            pb.clearContents()
            wrote = pb.writeObjects([img])
        }
        guard wrote else {
            completion?(.failed("Could not write item to clipboard"))
            return
        }
        let writtenChangeCount = pb.changeCount
        clipboardMonitor?.ignoreCurrentChange()

        finishPaste(
            autoPaste: autoPaste,
            savedText: savedText,
            writtenChangeCount: writtenChangeCount,
            clipboardMonitor: clipboardMonitor,
            hidePanel: hidePanel,
            completion: completion
        )
    }

    private func finishPaste(
        autoPaste: Bool,
        savedText: String?,
        writtenChangeCount: Int,
        clipboardMonitor: ClipboardMonitor?,
        hidePanel: (() -> Void)?,
        completion: ((Outcome) -> Void)?
    ) {
        pasteGeneration &+= 1
        let myGeneration = pasteGeneration
        let hadPanel = hidePanel != nil
        hidePanel?()

        guard autoPaste else {
            completion?(.pasted)
            return
        }

        guard isAccessibilityTrusted else {
            completion?(.copiedOnlyNoAccessibility)
            return
        }

        // Resolve a concrete live external target app before posting synthetic Cmd+V (never paste into nil or Perglasses itself).
        let liveFront = NSWorkspace.shared.frontmostApplication
        let resolvedTarget: NSRunningApplication?
        if hadPanel {
            resolvedTarget = targetApplication
        } else if let liveFront, liveFront.bundleIdentifier != Bundle.main.bundleIdentifier {
            resolvedTarget = liveFront
        } else {
            resolvedTarget = targetApplication
        }
        guard let expectedTarget = resolvedTarget,
              !expectedTarget.isTerminated,
              expectedTarget.bundleIdentifier != Bundle.main.bundleIdentifier else {
            completion?(.failed("No external target application for auto-paste"))
            return
        }
        if hadPanel {
            expectedTarget.activate(options: [])
        }

        let initialDelay: TimeInterval = hadPanel ? 0.08 : 0.03
        waitForModifiersReleaseAndPaste(
            myGeneration: myGeneration,
            writtenChangeCount: writtenChangeCount,
            expectedTarget: expectedTarget,
            initialDelay: initialDelay,
            maxWaitSeconds: 0.30
        ) { [weak self, weak clipboardMonitor] posted in
            guard let self else { return }
            guard posted else {
                completion?(.failed("Clipboard or target changed before paste"))
                return
            }
            completion?(.pasted)

            if let savedText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak clipboardMonitor] in
                    guard let self, self.pasteGeneration == myGeneration, !expectedTarget.isTerminated else { return }
                    let pb = NSPasteboard.general
                    // Abort restore if the user or another app copied anything new since our write!
                    guard pb.changeCount == writtenChangeCount else { return }
                    pb.clearContents()
                    if pb.setString(savedText, forType: .string) {
                        clipboardMonitor?.ignoreCurrentChange()
                    }
                }
            }
        }
    }

    /// Waits briefly until interfering physical modifiers (⌥, ⌃, ⇧) from the triggering hotkey are released
    /// (up to `maxWaitSeconds`), verifying pasteboard ownership and live external frontmost target before posting `⌘V`.
    private func waitForModifiersReleaseAndPaste(
        myGeneration: UInt64,
        writtenChangeCount: Int,
        expectedTarget: NSRunningApplication,
        initialDelay: TimeInterval,
        maxWaitSeconds: TimeInterval,
        then done: @escaping @MainActor (Bool) -> Void
    ) {
        let deadline = Date().addingTimeInterval(initialDelay + maxWaitSeconds)
        func poll() {
            guard self.pasteGeneration == myGeneration,
                  NSPasteboard.general.changeCount == writtenChangeCount else {
                done(false)
                return
            }
            let flags = CGEventSource.flagsState(.hidSystemState)
            let interfering: CGEventFlags = [.maskAlternate, .maskControl, .maskShift]
            if flags.intersection(interfering).isEmpty || Date() >= deadline {
                // Strictly verify expected external target app is still alive and frontmost before posting Cmd+V.
                guard !expectedTarget.isTerminated,
                      let front = NSWorkspace.shared.frontmostApplication,
                      front.processIdentifier == expectedTarget.processIdentifier,
                      front.bundleIdentifier != Bundle.main.bundleIdentifier else {
                    done(false)
                    return
                }
                Self.postCommandV()
                done(true)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    poll()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + initialDelay) {
            poll()
        }
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .privateState) ?? CGEventSource(stateID: .combinedSessionState)
        guard let source else { return }
        let keyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
    }
}
