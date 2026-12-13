import AppKit
import Carbon.HIToolbox
import PerglassesCore
import SwiftUI

/// Perglasses uses its blue palette for search accents and onboarding. Selection and controls use the system accent.
enum Brand {
    static let sky = Color(red: 0.322, green: 0.514, blue: 0.929)
    static let cobalt = Color(red: 0.184, green: 0.302, blue: 0.663)
    static let indigo = Color(red: 0.149, green: 0.243, blue: 0.580)
    static let blue = Color(red: 0.239, green: 0.408, blue: 0.820)
    static let mist = Color(red: 0.651, green: 0.780, blue: 0.992)
    static let gradient = LinearGradient(colors: [sky, cobalt], startPoint: .top, endPoint: .bottom)
    static let tile = LinearGradient(colors: [blue, indigo], startPoint: .top, endPoint: .bottom)
    static let wash = LinearGradient(colors: [mist, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// ⇧ ⌘ Space as keycaps.
struct Keycaps: View {
    let caps: [String]
    var size: CGFloat = PerglassesTokens.keycapDefaultSize

    var body: some View {
        HStack(spacing: size * PerglassesTokens.keycapSpacingRatio) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(verbatim: cap)
                    .font(.system(size: size, weight: .medium, design: .rounded))
                    .frame(minWidth: size * PerglassesTokens.keycapMinWidthRatio)
                    .padding(.horizontal, size * PerglassesTokens.keycapHorizontalRatio)
                    .padding(.vertical, size * PerglassesTokens.keycapVerticalRatio)
                    .background(RoundedRectangle(cornerRadius: size * PerglassesTokens.keycapCornerRatio, style: .continuous)
                        .fill(Color.primary.opacity(PerglassesTokens.keycapFillOpacity)))
                    .overlay(RoundedRectangle(cornerRadius: size * PerglassesTokens.keycapCornerRatio, style: .continuous)
                        .strokeBorder(Color.primary.opacity(PerglassesTokens.keycapStrokeOpacity), lineWidth: PerglassesTokens.hairlineWidth))
            }
        }
        .ltrPinned()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caps.joined(separator: " "))
    }
}

/// "p. 3" or "0:06" on a result: the page or moment that matched.
struct PlaceBadge: View {
    let text: String
    var onImage = false

    var body: some View {
        Text(text)
            .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold).monospacedDigit())
            .foregroundStyle(onImage ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, PerglassesTokens.placeBadgeHorizontalPadding)
            .padding(.vertical, PerglassesTokens.placeBadgeVerticalPadding)
            .background(Capsule().fill(onImage
                ? AnyShapeStyle(.black.opacity(PerglassesTokens.placeBadgeDarkFillOpacity))
                : AnyShapeStyle(.quaternary)))
    }
}

/// Subtle provenance pill on whole-Mac Spotlight (`MDQuery`) hits outside Perglasses's indexed folders.
struct SpotlightProvenanceBadge: View {
    let selected: Bool

    var body: some View {
        Text(L10n.tr("Mac"))
            .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
            .foregroundStyle(selected
                ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                    .opacity(PerglassesTokens.panelSelectionDetailOpacity))
                : AnyShapeStyle(.secondary))
            .padding(.horizontal, PerglassesTokens.placeBadgeHorizontalPadding)
            .padding(.vertical, PerglassesTokens.placeBadgeVerticalPadding)
            .background(Capsule().fill(selected
                ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)
                    .opacity(PerglassesTokens.clipboardShortcutBadgeSelectedOpacity))
                : AnyShapeStyle(.quaternary)))
            .fixedSize()
            .help(L10n.tr("Found across this Mac via Spotlight metadata"))
    }
}

/// Where a moment sits in a recording: a track with the matched stretch lit.
struct MomentBar: View {
    let start: Double
    let end: Double
    let duration: Double
    /// Drawn over a picture: white on a dark track.
    var onImage = false
    /// Where playback is, while it plays.
    var playhead: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let from = max(0, min(1, start / duration)), to = max(from, min(1, end / duration))
            ZStack(alignment: .leading) {
                Capsule().fill(onImage
                    ? Color.white.opacity(PerglassesTokens.momentBarTrackOpacityOnImage)
                    : Color.primary.opacity(PerglassesTokens.momentBarTrackOpacity))
                Capsule()
                    .fill(onImage ? Color.white : Color.accentColor)
                    .frame(width: max(PerglassesTokens.momentBarMinWidth, width * (to - from)))
                    .offset(x: width * from)
                if let playhead {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: PerglassesTokens.momentBarPlayheadSize, height: PerglassesTokens.momentBarPlayheadSize)
                        .offset(x: width * max(0, min(1, playhead / duration)) - PerglassesTokens.momentBarPlayheadOffset)
                }
            }
        }
        .frame(height: PerglassesTokens.momentBarHeight)
        .ltrPinned()
        .accessibilityLabel(L10n.fmt("At %@ of %@", ResultRow.clock(start), ResultRow.clock(duration)))
    }
}

/// What a folder holds, compactly: 🖼 240  📄 25 … (the full wording in the tooltip).
struct KindCounts: View {
    let counts: [FileKind: Int]

    private var grouped: [(kind: ResultGroupKind, count: Int)] {
        ResultGroupKind.allCases.compactMap { group in
            let total = group.kinds.reduce(0) { $0 + (counts[$1] ?? 0) }
            return total > 0 ? (group, total) : nil
        }
    }

    var body: some View {
        HStack(spacing: PerglassesTokens.kindCountsSpacing) {
            ForEach(grouped, id: \.kind) { entry in
                Label(entry.count.formatted(), systemImage: entry.kind.symbol)
                    .labelStyle(CompactLabel())
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: PerglassesTokens.fontCaption).monospacedDigit())
        .foregroundStyle(.secondary)
        .help(description)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
    }

    /// "240 images, 25 documents"
    var description: String {
        grouped.map { $0.kind.counted($0.count) }.joined(separator: ", ")
    }
}

private struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: PerglassesTokens.compactLabelSpacing) {
            configuration.icon.font(.system(size: PerglassesTokens.fontMicro))
            configuration.title
        }
    }
}

extension ResultGroupKind {
    /// "1 image", "25 documents", "6 audio files"
    func counted(_ count: Int) -> String {
        let one = count == 1
        let num = count.formatted()
        return switch self {
        case .images: one ? L10n.fmt("%@ image", num) : L10n.fmt("%@ images", num)
        case .documents: one ? L10n.fmt("%@ document", num) : L10n.fmt("%@ documents", num)
        case .audio: one ? L10n.fmt("%@ audio file", num) : L10n.fmt("%@ audio files", num)
        case .video: one ? L10n.fmt("%@ video", num) : L10n.fmt("%@ videos", num)
        case .code: one ? L10n.fmt("%@ code file", num) : L10n.fmt("%@ code files", num)
        }
    }
}

/// System Settings → Privacy & Security → Files and Folders, where a folder denied in macOS's prompt can be allowed.
func openFolderPrivacySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
        NSWorkspace.shared.open(url)
    }
}

/// Matched words, which FTS marks with « », in bold.
func highlighted(_ text: String, size: CGFloat) -> AttributedString {
    var result = AttributedString()
    var bold = false
    var piece = ""
    func flush() {
        guard !piece.isEmpty else { return }
        var run = AttributedString(piece)
        if bold {
            run.font = .system(size: size, weight: .bold)
        }
        result += run
        piece = ""
    }
    for character in text {
        switch character {
        case "«": flush(); bold = true
        case "»": flush(); bold = false
        default: piece.append(character)
        }
    }
    flush()
    return result
}

/// Click, then press the new shortcut; Esc cancels. While it listens, the global hotkey steps aside (`listening`) so
/// that pressing the current one lands here instead of opening the panel.
struct ShortcutRecorder: View {
    let combo: KeyCombo?
    /// Tries a combination: nil when it's set, else why it can't be used.
    let apply: (KeyCombo) -> String?
    let listening: (Bool) -> Void
    var onClear: (() -> Void)?
    var alignment: HorizontalAlignment = .center
    @State private var recording = !AppController.offscreen && UserDefaults.standard.bool(forKey: "debugShortcutRecording")
    @State private var problem: String?
    @FocusState private var isButtonFocused: Bool

    var body: some View {
        VStack(alignment: alignment, spacing: PerglassesTokens.shortcutSpacing) {
            Group {
                if recording {
                    HStack(spacing: PerglassesTokens.shortcutSpacing) {
                        Button {
                            setRecording(false, restoreFocus: true)
                        } label: {
                            Text(L10n.tr("Press shortcut…"))
                                .font(.body)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel(L10n.tr("Recording a new shortcut, press keys or Escape to cancel"))

                        Button {
                            setRecording(false, restoreFocus: true)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(L10n.tr("Cancel recording (Esc)"))
                        .accessibilityLabel(L10n.tr("Cancel recording shortcut"))
                    }
                } else {
                    HStack(spacing: PerglassesTokens.shortcutSpacing) {
                        Button {
                            setRecording(true)
                        } label: {
                            Group {
                                if let display = combo?.display {
                                    Text(verbatim: display)
                                        .ltrPinned()
                                } else {
                                    Text(L10n.tr("Record Shortcut"))
                                }
                            }
                            .font(.body.monospacedDigit())
                        }
                        .buttonStyle(.bordered)
                        .focused($isButtonFocused)
                        .help(L10n.tr("Click to record a new shortcut"))
                        .accessibilityLabel(L10n.fmt("Shortcut %@, click to change", combo?.display ?? L10n.tr("none")))

                        if combo != nil, let onClear {
                            Button {
                                onClear()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help(L10n.tr("Clear shortcut"))
                            .accessibilityLabel(L10n.tr("Clear shortcut"))
                        }
                    }
                }
            }
            .background(KeyCatcher(active: recording, onKey: handle, onResign: { setRecording(false) }))
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .center)
            }
        }
        .onAppear {
            if recording { listening(true) }
        }
        .onDisappear { if recording { listening(false) } }
    }

    private func setRecording(_ on: Bool, restoreFocus: Bool = false) {
        guard on != recording else { return }
        recording = on
        if !on { problem = nil }
        listening(on)
        if !on, restoreFocus {
            DispatchQueue.main.async { isButtonFocused = true }
        }
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function,
                                                                                               .numericPad])
        if Int(event.keyCode) == kVK_Escape, flags.isEmpty { return setRecording(false, restoreFocus: true) }
        guard let combo = KeyCombo(keyCode: event.keyCode, flags: flags) else {
            problem = L10n.tr("Use ⌘, ⌥ or ⌃ with a key")
            return
        }
        if let why = apply(combo) {
            problem = why
        } else {
            setRecording(false, restoreFocus: true)
        }
    }
}

/// Takes key presses (⌘-combinations too, before any menu sees them) while `active`. `onResign`: the window or the
/// view lost the keyboard, so listening must stop (the global hotkey is off meanwhile).
private struct KeyCatcher: NSViewRepresentable {
    let active: Bool
    let onKey: (NSEvent) -> Void
    let onResign: () -> Void

    func makeNSView(context: Context) -> KeyCatcherView { KeyCatcherView() }

    func updateNSView(_ view: KeyCatcherView, context: Context) {
        view.onKey = onKey
        view.onResign = onResign
        guard view.active != active else { return }
        view.active = active
        DispatchQueue.main.async {
            if active {
                view.window?.makeFirstResponder(view)
            } else if view.window?.firstResponder === view {
                view.window?.makeFirstResponder(nil)
            }
        }
    }
}

private final class KeyCatcherView: NSView {
    var active = false
    var onKey: (NSEvent) -> Void = { _ in }
    var onResign: () -> Void = {}
    private var resignObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { active }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard let window else { return }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.onResign()
            }
        }
    }

    override func resignFirstResponder() -> Bool {
        if active { DispatchQueue.main.async { [weak self] in self?.onResign() } }
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if active { onKey(event) } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard active, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        onKey(event)
        return true
    }
}
