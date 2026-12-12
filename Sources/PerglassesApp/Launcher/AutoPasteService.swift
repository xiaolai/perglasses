import AppKit
import ApplicationServices
import Carbon.HIToolbox
import PerglassesLauncher

/// Human-only auto-paste service for Clipboard History, Snippets, and Hotkey Actions.
/// Snapshots the previously frontmost application before showing panels, writes the payload to `NSPasteboard.general`,
/// hides the panel if open, and posts a synthetic `⌘V` `CGEvent` when Accessibility is granted (falling back cleanly to
/// copy-only otherwise). Strictly human-only — NEVER exposed to MCP or XPC.
final class AutoPasteService {
    enum Outcome: Equatable {
        case pasted
        case copiedOnlyNoAccessibility
        case failed(String)
    }

    static let restoreClipboardDefaultsKey = "restoreClipboardAfterPaste"

    private(set) var targetApplication: NSRunningApplication?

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
    func pasteText(
        _ text: String,
        autoPaste: Bool = true,
        clipboardMonitor: ClipboardMonitor?,
        hidePanel: (() -> Void)? = nil,
        completion: ((Outcome) -> Void)? = nil
    ) {
        let pb = NSPasteboard.general
        let savedText = (autoPaste && restoreClipboardAfterPaste) ? pb.string(forType: .string) : nil
        pb.clearContents()
        pb.setString(text, forType: .string)
        clipboardMonitor?.ignoreCurrentChange()

        finishPaste(
            autoPaste: autoPaste,
            savedText: savedText,
            clipboardMonitor: clipboardMonitor,
            hidePanel: hidePanel,
            completion: completion
        )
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
        let savedText = (autoPaste && restoreClipboardAfterPaste) ? pb.string(forType: .string) : nil

        switch item.kind {
        case .text:
            guard let text = item.text else {
                completion?(.failed("Clipboard item has no text"))
                return
            }
            pb.clearContents()
            pb.setString(text, forType: .string)
            clipboardMonitor?.ignoreCurrentChange()
        case .fileURL:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else {
                completion?(.failed("No file paths in clipboard item"))
                return
            }
            pb.clearContents()
            pb.writeObjects(urls)
            clipboardMonitor?.ignoreCurrentChange()
        case .image:
            guard let path = item.blobPath, let img = NSImage(contentsOfFile: path) else {
                completion?(.failed("Image is no longer available"))
                return
            }
            pb.clearContents()
            pb.writeObjects([img])
            clipboardMonitor?.ignoreCurrentChange()
        }

        finishPaste(
            autoPaste: autoPaste,
            savedText: savedText,
            clipboardMonitor: clipboardMonitor,
            hidePanel: hidePanel,
            completion: completion
        )
    }

    private func finishPaste(
        autoPaste: Bool,
        savedText: String?,
        clipboardMonitor: ClipboardMonitor?,
        hidePanel: (() -> Void)?,
        completion: ((Outcome) -> Void)?
    ) {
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

        if hadPanel, let target = targetApplication, !target.isTerminated {
            target.activate(options: [])
        }

        let pasteDelay: TimeInterval = hadPanel ? 0.08 : 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + pasteDelay) { [weak clipboardMonitor] in
            Self.postCommandV()
            completion?(.pasted)

            if let savedText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(savedText, forType: .string)
                    clipboardMonitor?.ignoreCurrentChange()
                }
            }
        }
    }

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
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
