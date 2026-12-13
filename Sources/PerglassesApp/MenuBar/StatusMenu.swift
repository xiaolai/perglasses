import AppKit
import PerglassesCore
import PerglassesControl
import SwiftUI

/// The Perglasses menu bar icon. While the model downloads or files index, a clockwise sweep reveals the mark.
/// Pause has its own mark.
enum StatusIcon {
    private static let logo = picture("perglasses-tray"), dimmed = picture("perglasses-tray-dim"), pausedLogo = picture("perglasses-tray-paused")

    private static func picture(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    /// `update`: a newer version is waiting, a dot at the top right.
    static func image(progress: Double?, paused: Bool = false, update: Bool = false) -> NSImage {
        let image = NSImage(
            size: NSSize(width: PerglassesTokens.menuIconWidth, height: PerglassesTokens.menuIconHeight),
            flipped: false
        ) { rect in
            if paused {
                pausedLogo?.draw(in: rect)
            } else if let progress {
                dimmed?.draw(in: rect)
                NSGraphicsContext.saveGraphicsState()
                let center = NSPoint(x: rect.midX, y: rect.midY)
                let reached = NSBezierPath()
                reached.move(to: center)
                reached.appendArc(
                    withCenter: center,
                    radius: rect.width,
                    startAngle: PerglassesTokens.menuIconFullArcStartDegrees,
                    endAngle: PerglassesTokens.menuIconFullArcStartDegrees
                        - PerglassesTokens.menuIconFullArcDegrees * min(1, max(0, progress)),
                    clockwise: true
                )
                reached.close()
                reached.addClip()
                logo?.draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                logo?.draw(in: rect)
            }
            if update {
                // Cut a gap around it, so it reads as a dot on the logo and not part of it.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(
                    x: rect.maxX - PerglassesTokens.menuUpdateGapInsetX,
                    y: PerglassesTokens.menuUpdateGapY,
                    width: PerglassesTokens.menuUpdateGapSize,
                    height: PerglassesTokens.menuUpdateGapSize
                )).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(
                    x: rect.maxX - PerglassesTokens.menuUpdateDotInsetX,
                    y: PerglassesTokens.menuUpdateDotY,
                    width: PerglassesTokens.menuUpdateDotSize,
                    height: PerglassesTokens.menuUpdateDotSize
                )).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Perglasses"
        return image
    }

    /// Monochrome template Perglasses mark sized for the main window's leading titlebar slot.
    static func titlebarImage() -> NSImage {
        let size = NSSize(width: PerglassesTokens.titlebarIconWidth, height: PerglassesTokens.titlebarIconHeight)
        guard let logo,
              let cgImage = logo.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            let fallback = NSImage(size: size)
            fallback.isTemplate = true
            fallback.accessibilityDescription = "Perglasses"
            return fallback
        }
        // Rasterize eagerly into a bitmap rep so AppKit/SwiftUI never invokes an off-main-thread
        // NSImage drawingHandler closure during Liquid Glass toolbar rendering.
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        image.accessibilityDescription = "Perglasses"
        return image
    }
}

/// The menubar icon and its menu: what's going on (with a progress bar), Search…, the window, Pause, Settings, Quit.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let control: ControlClient
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    var onSearch: () -> Void = {}
    var onOpenWindow: () -> Void = {}
    var onSettings: () -> Void = {}
    var onChooseFolders: () -> Void = {}
    var onPauseChanged: (Bool) -> Void = { _ in }
    var onCheckForUpdates: (() -> Void)?
    private var shownProgress: Double?
    private var shownPaused = false
    private var shownUpdate = false

    init(model: AppModel, control: ControlClient) {
        self.model = model
        self.control = control
        super.init()
        menu.delegate = self
        statusItem.menu = menu
        refreshButton()
        observeModel()
    }

    private func observeModel() {
        withObservationTracking {
            _ = model.status
            _ = model.progress
            _ = model.updateAvailable
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshButton()
                self?.observeModel()
            }
        }
    }

    private func refreshButton() {
        guard let button = statusItem.button else { return }
        let progress = model.progress.map { ($0 * 50).rounded() / 50 }   // redraw in 2% steps, not every file
        let paused = model.status.paused, update = model.updateAvailable != nil
        if progress != shownProgress || paused != shownPaused || update != shownUpdate || button.image == nil {
            button.image = StatusIcon.image(progress: progress, paused: paused, update: update)
            shownProgress = progress
            shownPaused = paused
            shownUpdate = update
        }
        button.toolTip = "Perglasses — \(model.statusLine)"
        button.setAccessibilityLabel("Perglasses, \(model.statusLine)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem()
        let view = NSHostingView(rootView: MenuStatusView(model: model, activeGrant: control.activeGrant).appLayoutDirection())
        view.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        view.frame.size = view.fittingSize
        header.view = view
        menu.addItem(header)
        if let grant = control.activeGrant {
            menu.addItem(ActionMenuItem(L10n.fmt("Revoke %@ Control (⌃⌥⌘.)", grant.appName)) { [weak self] in
                self?.control.revokeAll(reason: "menubar_revoke")
            })
        }
        menu.addItem(.separator())
        if let version = model.updateAvailable {
            menu.addItem(ActionMenuItem(L10n.fmt("Update to Perglasses %@…", version)) { [weak self] in self?.onCheckForUpdates?() })
            menu.addItem(.separator())
        }

        if !model.hasFolders {
            menu.addItem(ActionMenuItem(L10n.tr("Choose Folders to Search…")) { [weak self] in self?.onChooseFolders() })
        }
        let search = ActionMenuItem(L10n.tr("Search…")) { [weak self] in self?.onSearch() }
        if let hotkey = model.hotkey, let (key, modifiers) = hotkey.menuEquivalent {
            search.keyEquivalent = key
            search.keyEquivalentModifierMask = modifiers
        }
        menu.addItem(search)
        menu.addItem(ActionMenuItem(L10n.tr("Open Perglasses")) { [weak self] in self?.onOpenWindow() })
        if model.hasFolders {
            menu.addItem(.separator())
            let paused = model.status.paused
            menu.addItem(ActionMenuItem(paused ? L10n.tr("Resume Indexing") : L10n.tr("Pause Indexing")) { [weak self] in
                self?.onPauseChanged(!paused)
            })
        }
        switch model.download.phase {
        case .failed, .needed:
            menu.addItem(ActionMenuItem(L10n.tr("Download the Model")) { [weak self] in self?.model.download.start() })
        default:
            break
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L10n.tr("Settings…"), key: ",") { [weak self] in self?.onSettings() })
        if onCheckForUpdates != nil, model.updateAvailable == nil {
            menu.addItem(ActionMenuItem(L10n.tr("Check for Updates…")) { [weak self] in self?.onCheckForUpdates?() })
        }
        menu.addItem(ActionMenuItem(L10n.tr("Quit Perglasses")) { AppDelegate.requestExplicitQuit() })
    }

    /// The menu as text, for the -debugMenu launch argument (menus can't be clicked from a script).
    func describeMenu() -> String {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu.items.map { item in
            if item.isSeparatorItem { return "—" }
            if item.view != nil { return "[\(model.statusLine)]" }
            return item.title + (item.isEnabled ? "" : " (disabled)")
        }.joined(separator: " | ")
    }

    /// Runs a menu item by title, for -debugMenu.
    func performItem(titled title: String) {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}

/// The top of the menu: the status line, a detail (where, or how long), and progress while there is some.
struct MenuStatusView: View {
    let model: AppModel
    var activeGrant: ControlGrant? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.menuStatusSpacing) {
            if let grant = activeGrant {
                let isPaused = grant.pausedReason != nil
                HStack(spacing: PerglassesTokens.launcherStatusPillSpacing) {
                    Image(systemName: isPaused ? "pause.circle.fill" : "hand.raised.circle.fill")
                        .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(isPaused
                         ? L10n.fmt("Control Paused: %@ (%@)", grant.appName, grant.pausedReason?.replacingOccurrences(of: "_", with: " ") ?? L10n.tr("paused"))
                         : L10n.fmt("Control Active: %@ (%@)", grant.appName, grant.mode.rawValue))
                        .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            Text(model.statusLine)
                .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let progress = model.progress {
                ProgressView(value: progress)
                    .controlSize(.small)
                    .padding(.top, PerglassesTokens.menuStatusProgressTopPadding)
            }
        }
        .padding(.horizontal, PerglassesTokens.menuStatusHorizontalPadding)
        .padding(.vertical, PerglassesTokens.menuStatusVerticalPadding)
        .frame(width: PerglassesTokens.menuStatusWidth, alignment: .leading)
    }

    private var detail: String? {
        if model.download.isActive { return model.download.progressText }
        if case .failed(let message) = model.download.phase { return message }
        guard model.hasFolders else { return L10n.tr("Pick the folders it should search.") }
        let missing = Set(model.status.missingRoots), unreadable = Set(model.status.unreadableRoots)
        let names = model.settings.roots.map { root in
            root.lastPathComponent + (missing.contains(root.path) ? " (\(L10n.tr("not connected")))"
                                      : unreadable.contains(root.path) ? " (\(L10n.tr("no access")))" : "")
        }
        return L10n.fmt("In %@", names.joined(separator: ", "))
    }
}

/// Makes an NSMenuItem that runs a closure.
private final class MenuAction: NSObject {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() { handler() }
}

func ActionMenuItem(_ title: String, key: String = "", handler: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: key)
    item.target = action
    item.representedObject = action  // `target` is weak; this keeps the action alive
    return item
}
