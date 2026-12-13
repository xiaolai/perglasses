import AppKit
import PerglassesCore
import PerglassesControl
import SwiftUI

/// Anti-spoof native macOS 27 single-use confirmation sheet for irreversible Interactive Control actions.
///
/// Security invariants:
/// - While visible, `ControlClient.setConfirmationSheetOpen(true)` hard-suspends ALL broker mutations globally.
/// - `perglasses-control` permanently refuses any call targeting `Perglasses.app`'s PID, preventing self-approval.
/// - Approving mints a single-use 30-second token bound strictly to `(grantID, fingerprint)`.
struct ControlConfirmSheetView: View {
    let request: ControlConfirmationRequest
    let onCancel: () -> Void
    let onApproveOnce: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.confirmSheetSpacing) {
            HStack(alignment: .top, spacing: PerglassesTokens.confirmSheetCardPadding) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleSpacing) {
                    Text(L10n.tr("Confirm Interactive Action"))
                        .font(.headline)
                    Text(request.reason.displayTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: PerglassesTokens.panelRowTitleMetaSpacing) {
                LabeledContent(L10n.tr("Target App")) {
                    Text(verbatim: "\(request.appName) (\(request.bundleID))")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .ltrPinned()
                }
                LabeledContent(L10n.tr("Requested Action")) {
                    Text(request.actionSummary)
                        .font(.callout.weight(.medium))
                }
            }
            .padding(PerglassesTokens.confirmSheetCardPadding)
            .background(.quaternary.opacity(PerglassesTokens.confirmSheetTintOpacity), in: RoundedRectangle(cornerRadius: PerglassesTokens.confirmSheetCardRadius))

            Text(L10n.tr("All automated OS-Control actions are suspended while this sheet is open. Approval applies once to this exact action only."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(L10n.tr("Press ⌃⌥⌘. anytime to revoke all grants"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.tr("Cancel"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Approve Once"), role: .destructive, action: onApproveOnce)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(PerglassesTokens.confirmSheetPadding)
        .frame(width: PerglassesTokens.confirmSheetWidth)
    }
}

/// Hosts `ControlConfirmSheetView` inside a floating native `NSPanel` for live confirmation & snapshot tests.
final class ControlConfirmSheetController {
    private var panel: NSPanel?

    func show(
        request: ControlConfirmationRequest,
        control: ControlClient,
        onComplete: @escaping (Bool) -> Void
    ) -> NSWindow {
        dismiss(control: control)
        control.setConfirmationSheetOpen(true)

        let view = ControlConfirmSheetView(
            request: request,
            onCancel: { [weak self] in
                self?.dismiss(control: control)
                onComplete(false)
            },
            onApproveOnce: { [weak self] in
                control.approveConfirmationOnce(request)
                self?.dismiss(control: control)
                onComplete(true)
            }
        )
        let host = NSHostingController(rootView: view.appLayoutDirection())
        host.view.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        let win = NSPanel(contentViewController: host)
        win.title = L10n.tr("Perglasses Security Confirmation")
        win.styleMask = [.titled, .fullSizeContentView]
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isFloatingPanel = true
        win.level = .modalPanel
        win.center()
        win.makeKeyAndOrderFront(nil)
        panel = win
        return win
    }

    func dismiss(control: ControlClient) {
        if let panel {
            panel.orderOut(nil)
            self.panel = nil
            control.setConfirmationSheetOpen(false)
        }
    }
}
