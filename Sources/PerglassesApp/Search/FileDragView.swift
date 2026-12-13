import AppKit
import PerglassesCore
import PerglassesLauncher
import SwiftUI

struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = PerglassesTokens.panelSearchFontSize
    let placeholder: String
    var accessibilityLabel: String = L10n.tr("Search")
    var onMake: (NSTextField) -> Void = { _ in }
    var onFocus: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingField()
        field.onFocus = onFocus
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize)
        field.alignment = .natural
        field.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(accessibilityLabel)
        onMake(field)
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let height = PerglassesTokens.panelSearchFieldHeight
        if let width = proposal.width, width.isFinite {
            return CGSize(width: max(0, width), height: height)
        }
        return CGSize(width: PerglassesTokens.panelListWidth, height: height)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        (field as? FocusReportingField)?.onFocus = onFocus
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.accessibilityLabel() != accessibilityLabel { field.setAccessibilityLabel(accessibilityLabel) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

final class FocusReportingField: NSTextField {
    var onFocus: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(true) }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus(false)
    }
}

struct FileDragArea: NSViewRepresentable {
    let urls: [URL]
    var openTitle: String
    var canAct: () -> Bool = { true }
    var onClipboardWrite: (() -> Void)? = nil
    let onClick: () -> Void
    let onOpen: () -> Void

    init(
        url: URL,
        openTitle: String = L10n.tr("Open"),
        canAct: @escaping () -> Bool = { true },
        onClipboardWrite: (() -> Void)? = nil,
        onClick: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.urls = [url]
        self.openTitle = openTitle
        self.canAct = canAct
        self.onClipboardWrite = onClipboardWrite
        self.onClick = onClick
        self.onOpen = onOpen
    }

    init(
        urls: [URL],
        openTitle: String = L10n.tr("Open"),
        canAct: @escaping () -> Bool = { true },
        onClipboardWrite: (() -> Void)? = nil,
        onClick: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.urls = urls
        self.openTitle = openTitle
        self.canAct = canAct
        self.onClipboardWrite = onClipboardWrite
        self.onClick = onClick
        self.onOpen = onOpen
    }

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.urls = urls
        view.openTitle = openTitle
        view.canAct = canAct
        view.onClipboardWrite = onClipboardWrite
        view.onClick = onClick
        view.onOpen = onOpen
    }
}

final class FileDragView: NSView, NSDraggingSource {
    /// Global fallback clipboard-ignore hook wired by `AppController` so `Copy` / `Copy Path`
    /// in any window (`SearchPanel`, `SearchWindow`, `DeepSearch`) never re-captures self-writes.
    static var defaultClipboardWriteHandler: (() -> Void)?

    var urls: [URL] = []
    var openTitle: String = L10n.tr("Open")
    var canAct: () -> Bool = { true }
    var onClipboardWrite: (() -> Void)?
    var onClick: () -> Void = {}
    var onOpen: () -> Void = {}
    private var mouseDownEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    nonisolated override func isAccessibilityElement() -> Bool { false }
    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }

    override func mouseDown(with event: NSEvent) {
        guard canAct() else {
            mouseDownEvent = nil
            return
        }
        if event.clickCount == 2 {
            mouseDownEvent = nil
            onOpen()
        } else {
            mouseDownEvent = event
            onClick()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard canAct(), let down = mouseDownEvent, !urls.isEmpty else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy > PerglassesTokens.dragThresholdSquared else { return }
        mouseDownEvent = nil
        let point = convert(down.locationInWindow, from: nil)
        let side = PerglassesTokens.dragImageSide
        let dragItems: [NSDraggingItem] = urls.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let image = Thumbnails.shared.cached(url, side: ThumbnailView.side) ?? NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
                                  contents: image)
            return item
        }
        beginDraggingSession(with: dragItems, event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canAct(), let url = urls.first else { return nil }
        onClick()
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(openTitle) { [canAct, onOpen] in
            guard canAct() else { return }
            onOpen()
        })
        menu.addItem(ActionMenuItem(L10n.tr("Show in Finder")) { [canAct, urls] in
            guard canAct() else { return }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        })
        menu.addItem(.separator())
        let notifyClipboard = onClipboardWrite ?? Self.defaultClipboardWriteHandler
        menu.addItem(ActionMenuItem(L10n.tr("Copy")) { [canAct, urls, notifyClipboard] in
            guard canAct() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
            notifyClipboard?()
        })
        menu.addItem(ActionMenuItem(L10n.tr("Copy Path")) { [canAct, notifyClipboard] in
            guard canAct() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
            notifyClipboard?()
        })
        return menu
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }
}
