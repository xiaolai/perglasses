import AppKit
import CoreGraphics
import PerglassesCore
import SwiftUI

// MARK: - Non-Activating Floating Panel

final class PermissionsDragHelperPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }
}

// MARK: - System Settings Window Tracker (Zero TCC Permissions)

@MainActor
enum SystemSettingsWindowTracker {
    private static let systemSettingsBundleID = "com.apple.systempreferences"

    /// Locates the largest on-screen System Settings window using `CGWindowListCopyWindowInfo`,
    /// which always exposes `kCGWindowOwnerPID`, `kCGWindowLayer`, and `kCGWindowBounds`
    /// without requiring Screen Recording permission.
    static func currentSystemSettingsCGBounds() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: systemSettingsBundleID
        ).first else {
            return nil
        }
        let targetPID = app.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowInfoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var bestBounds: CGRect?
        var bestArea: CGFloat = 0

        for info in windowInfoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == targetPID else {
                continue
            }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= PerglassesTokens.dragHelperSettingsMinWindowWidth,
                  rect.height >= PerglassesTokens.dragHelperSettingsMinWindowHeight else {
                continue
            }

            let area = rect.width * rect.height
            if area > bestArea {
                bestArea = area
                bestBounds = rect
            }
        }
        return bestBounds
    }

    static func targetPanelFrame(settingsCGBounds: CGRect?) -> CGRect {
        let primaryScreenHeight = NSScreen.screens.first?.frame.height ?? PerglassesTokens.fallbackScreenHeight

        if let cgBounds = settingsCGBounds {
            let appKitRect = SystemSettingsWindowGeometry.cgToAppKitRect(
                cgBounds: cgBounds,
                primaryScreenHeight: primaryScreenHeight
            )
            let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
            let enclosingScreen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            let visibleFrame = enclosingScreen?.visibleFrame ?? CGRect(
                x: 0,
                y: 0,
                width: PerglassesTokens.fallbackScreenWidth,
                height: PerglassesTokens.fallbackScreenHeight
            )
            return SystemSettingsWindowGeometry.anchorFrame(
                settingsCGBounds: cgBounds,
                primaryScreenHeight: primaryScreenHeight,
                visibleScreenFrame: visibleFrame,
                panelMinWidth: PerglassesTokens.dragHelperMinWidth,
                panelMaxWidth: PerglassesTokens.dragHelperMaxWidth,
                panelHeight: PerglassesTokens.dragHelperHeight,
                sidebarEstimate: PerglassesTokens.dragHelperSettingsSidebarEstimate,
                horizontalMargin: PerglassesTokens.dragHelperHorizontalMargin,
                bottomInset: PerglassesTokens.dragHelperBottomInset
            )
        }

        let activeScreen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = activeScreen?.visibleFrame ?? CGRect(
            x: 0,
            y: 0,
            width: PerglassesTokens.fallbackScreenWidth,
            height: PerglassesTokens.fallbackScreenHeight
        )
        return SystemSettingsWindowGeometry.fallbackFrame(
            visibleScreenFrame: visibleFrame,
            panelWidth: PerglassesTokens.dragHelperMinWidth,
            panelHeight: PerglassesTokens.dragHelperHeight,
            inset: PerglassesTokens.dragHelperFallbackInset
        )
    }
}

// MARK: - AppKit NSDraggingSource App Row

private final class DraggableAppBundleNSView: NSView, NSDraggingSource {
    private var target: PermissionsDragTarget
    private var mouseDownLocation: NSPoint?
    private var didBeginDrag = false

    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let captionField = NSTextField(labelWithString: "")
    private let gripView = NSImageView()

    init(target: PermissionsDragTarget) {
        self.target = target
        super.init(frame: .zero)
        setupView()
        applyTarget(target)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func layout() {
        super.layout()
        updateLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    func update(target: PermissionsDragTarget) {
        guard self.target != target else { return }
        self.target = target
        applyTarget(target)
    }

    private func setupView() {
        wantsLayer = true
        layer?.cornerRadius = PerglassesTokens.dragRowCornerRadius
        layer?.borderWidth = PerglassesTokens.hairlineWidth
        layer?.masksToBounds = true
        updateLayerColors()

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = NSFont.systemFont(ofSize: PerglassesTokens.dragRowTitleFontSize, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail

        captionField.translatesAutoresizingMaskIntoConstraints = false
        captionField.font = NSFont.monospacedSystemFont(ofSize: PerglassesTokens.dragRowCaptionFontSize, weight: .regular)
        captionField.textColor = .secondaryLabelColor
        captionField.lineBreakMode = .byTruncatingMiddle

        gripView.translatesAutoresizingMaskIntoConstraints = false
        gripView.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: L10n.tr("Drag handle"))
        gripView.contentTintColor = .tertiaryLabelColor

        let textStack = NSStackView(views: [titleField, captionField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = PerglassesTokens.dragRowTextSpacing
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textStack)
        addSubview(gripView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PerglassesTokens.dragRowPaddingLeading),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: PerglassesTokens.dragRowIconSize),
            iconView.heightAnchor.constraint(equalToConstant: PerglassesTokens.dragRowIconSize),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: PerglassesTokens.dragRowSpacing),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: gripView.leadingAnchor, constant: -PerglassesTokens.dragRowSpacing),

            gripView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PerglassesTokens.dragRowPaddingTrailing),
            gripView.centerYAnchor.constraint(equalTo: centerYAnchor),
            gripView.widthAnchor.constraint(equalToConstant: PerglassesTokens.dragRowGripSize),
            gripView.heightAnchor.constraint(equalToConstant: PerglassesTokens.dragRowGripSize),

            heightAnchor.constraint(greaterThanOrEqualToConstant: PerglassesTokens.dragRowHeight),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: L10n.tr("Reveal in Finder")) { [weak self] in
                self?.revealTargetInFinder()
                return true
            }
        ])
    }

    private func applyTarget(_ target: PermissionsDragTarget) {
        let icon = NSWorkspace.shared.icon(forFile: target.fileURL.path)
        icon.size = NSSize(
            width: PerglassesTokens.dragRowIconSize,
            height: PerglassesTokens.dragRowIconSize
        )
        iconView.image = icon
        titleField.stringValue = target.displayName
        if let caption = target.captionPath, !caption.isEmpty {
            captionField.stringValue = caption
            captionField.isHidden = false
        } else {
            captionField.stringValue = ""
            captionField.isHidden = true
        }
        setAccessibilityLabel(L10n.fmt("Drag %@ into System Settings", target.displayName))
        setAccessibilityHelp(L10n.tr("Drag this item into the System Settings privacy list, or right-click to reveal in Finder."))
        toolTip = L10n.fmt("Drag %@ into System Settings, or right-click to Reveal in Finder", target.displayName)
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(PerglassesTokens.dragRowBorderOpacity).cgColor
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: target.displayName)
        let revealItem = NSMenuItem(
            title: L10n.tr("Reveal in Finder"),
            action: #selector(revealTargetInFinderAction(_:)),
            keyEquivalent: ""
        )
        revealItem.target = self
        menu.addItem(revealItem)
        return menu
    }

    @objc private func revealTargetInFinderAction(_ sender: Any?) {
        revealTargetInFinder()
    }

    private func revealTargetInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([target.fileURL])
    }

    // MARK: - Drag Session

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        didBeginDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didBeginDrag, let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= PerglassesTokens.dragRowThreshold else { return }

        didBeginDrag = true
        let draggingItem = NSDraggingItem(pasteboardWriter: target.fileURL as NSURL)
        let snapshotBounds = bounds
        let snapshotImage = renderDragSnapshot()
        draggingItem.setDraggingFrame(snapshotBounds, contents: snapshotImage)
        draggingItem.imageComponentsProvider = {
            let component = NSDraggingImageComponent(key: .icon)
            component.frame = NSRect(origin: .zero, size: snapshotBounds.size)
            component.contents = snapshotImage
            return [component]
        }
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        didBeginDrag = false
    }

    private func renderDragSnapshot() -> NSImage {
        let size = bounds.size
        guard size.width > 0, size.height > 0,
              let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else {
            return NSWorkspace.shared.icon(forFile: target.fileURL.path)
        }
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
}

private struct DraggableAppBundleRowView: NSViewRepresentable {
    let target: PermissionsDragTarget

    func makeNSView(context: Context) -> DraggableAppBundleNSView {
        DraggableAppBundleNSView(target: target)
    }

    func updateNSView(_ nsView: DraggableAppBundleNSView, context: Context) {
        nsView.update(target: target)
    }
}

// MARK: - Panel SwiftUI Content

struct PermissionsDragHelperContentView: View {
    let target: PermissionsDragTarget
    let onDismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PerglassesTokens.dragHelperCornerRadius, style: .continuous)
        HStack(alignment: .center, spacing: PerglassesTokens.dragHelperSpacing) {
            Button(action: onDismiss) {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(
                        width: PerglassesTokens.dragHelperBackButtonSize,
                        height: PerglassesTokens.dragHelperBackButtonSize
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("Dismiss drag helper"))
            .accessibilityLabel(L10n.tr("Dismiss drag helper"))

            VStack(alignment: .leading, spacing: PerglassesTokens.dragHelperInnerSpacing) {
                HStack(spacing: PerglassesTokens.dragHelperHeaderSpacing) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: PerglassesTokens.dragHelperArrowSize, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.fmt("Drag %@ into the list above", target.displayName))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                }

                DraggableAppBundleRowView(target: target)
                    .frame(height: PerglassesTokens.dragRowHeight)
            }
        }
        .padding(.horizontal, PerglassesTokens.dragHelperPaddingH)
        .padding(.vertical, PerglassesTokens.dragHelperPaddingV)
        .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(
            shape.strokeBorder(
                Color(nsColor: .separatorColor).opacity(PerglassesTokens.dragRowBorderOpacity),
                lineWidth: PerglassesTokens.hairlineWidth
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Panel Lifecycle Controller

@MainActor
final class PermissionsDragHelperPanelController {
    private var panel: PermissionsDragHelperPanel?
    private var currentTarget: PermissionsDragTarget?
    private var onDismiss: (() -> Void)?
    private var sawSystemSettingsWindow = false
    private var settingsMissingSince: Date?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var livePanel: NSPanel? {
        panel
    }

    func show(
        target: PermissionsDragTarget,
        onDismiss: @escaping () -> Void
    ) {
        self.currentTarget = target
        self.onDismiss = onDismiss
        self.sawSystemSettingsWindow = false
        self.settingsMissingSince = nil

        let settingsBounds = SystemSettingsWindowTracker.currentSystemSettingsCGBounds()
        if settingsBounds != nil {
            sawSystemSettingsWindow = true
        }
        let initialFrame = SystemSettingsWindowTracker.targetPanelFrame(settingsCGBounds: settingsBounds)

        let contentView = PermissionsDragHelperContentView(target: target) { [weak self] in
            self?.handleUserDismiss()
        }
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.frame = NSRect(origin: .zero, size: initialFrame.size)
        hostingView.autoresizingMask = [.width, .height]

        if let existingPanel = panel {
            existingPanel.appearance = NSApp.appearance
            existingPanel.contentView = hostingView
            existingPanel.setFrame(initialFrame, display: true, animate: false)
            existingPanel.orderFrontRegardless()
        } else {
            let newPanel = PermissionsDragHelperPanel(contentRect: initialFrame)
            newPanel.appearance = NSApp.appearance
            newPanel.contentView = hostingView
            newPanel.orderFrontRegardless()
            self.panel = newPanel
        }
    }

    /// Updates the floating panel's position to follow System Settings.
    /// Returns `true` if System Settings was previously visible on screen and has now been absent
    /// for longer than `PerglassesTokens.permissionSettingsCloseGraceSeconds` (signaling auto-dismiss).
    @discardableResult
    func updatePosition(animated: Bool, now: Date = Date()) -> Bool {
        guard let panel, panel.isVisible else { return false }

        let settingsBounds = SystemSettingsWindowTracker.currentSystemSettingsCGBounds()
        if let settingsBounds {
            sawSystemSettingsWindow = true
            settingsMissingSince = nil
            let targetFrame = SystemSettingsWindowTracker.targetPanelFrame(settingsCGBounds: settingsBounds)
            if !panel.frame.equalTo(targetFrame) {
                panel.setFrame(targetFrame, display: true, animate: animated)
            }
            return false
        }

        if sawSystemSettingsWindow {
            if let missingSince = settingsMissingSince {
                if now.timeIntervalSince(missingSince) >= PerglassesTokens.permissionSettingsCloseGraceSeconds {
                    return true
                }
            } else {
                settingsMissingSince = now
            }
        }
        return false
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        currentTarget = nil
        onDismiss = nil
        sawSystemSettingsWindow = false
        settingsMissingSince = nil
    }

    private func handleUserDismiss() {
        let callback = onDismiss
        dismiss()
        callback?()
    }
}
