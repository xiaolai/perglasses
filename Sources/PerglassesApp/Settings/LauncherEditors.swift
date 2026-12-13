import AppKit
import PerglassesLauncher
import SwiftUI

/// Modal sheet for creating or editing a synced `SnippetItem` (human-only).
struct SnippetEditorSheet: View {
    let existing: SnippetItem?
    let onValidateHotkey: (KeyCombo) -> String?
    let onListening: (Bool) -> Void
    let onSave: (SnippetItem) -> String?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var keyword: String
    @State private var category: String
    @State private var content: String
    @State private var hotkeySpec: String?
    @State private var autoPaste: Bool
    @State private var saveError: String?

    init(
        existing: SnippetItem?,
        onValidateHotkey: @escaping (KeyCombo) -> String? = { _ in nil },
        onListening: @escaping (Bool) -> Void,
        onSave: @escaping (SnippetItem) -> String?
    ) {
        self.existing = existing
        self.onValidateHotkey = onValidateHotkey
        self.onListening = onListening
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _keyword = State(initialValue: existing?.keyword ?? "")
        _category = State(initialValue: existing?.category ?? "General")
        _content = State(initialValue: existing?.content ?? "")
        _hotkeySpec = State(initialValue: existing?.hotkey)
        _autoPaste = State(initialValue: existing?.autoPaste ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text(existing == nil ? L10n.tr("New Snippet") : L10n.tr("Edit Snippet"))
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField(L10n.tr("Name"), text: $name, prompt: Text(verbatim: L10n.tr("e.g. Signoff")))
                TextField(L10n.tr("Keyword"), text: $keyword, prompt: Text(verbatim: L10n.tr("e.g. ;br")))
                TextField(L10n.tr("Category"), text: $category, prompt: Text(verbatim: L10n.tr("General")))
                LabeledContent(L10n.tr("Global Hotkey")) {
                    ShortcutRecorder(
                        combo: hotkeySpec.flatMap(KeyCombo.init),
                        apply: { combo in
                            if let err = onValidateHotkey(combo) { return err }
                            hotkeySpec = combo.spec
                            return nil
                        },
                        listening: onListening,
                        onClear: { hotkeySpec = nil },
                        alignment: .trailing
                    )
                }
                Toggle(L10n.tr("Auto-paste on trigger"), isOn: $autoPaste)
                VStack(alignment: .leading, spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                    Text(L10n.tr("Content"))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $content)
                        .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                        .frame(minHeight: PerglassesTokens.launcherEditorContentHeight)
                        .accessibilityLabel(L10n.tr("Snippet content"))
                }
            }
            .formStyle(.grouped)

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let item = SnippetItem(
                        id: existing?.id ?? UUID().uuidString,
                        name: trimmedName.isEmpty ? L10n.tr("Untitled Snippet") : trimmedName,
                        keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
                        content: content,
                        category: category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "General" : category,
                        hotkey: hotkeySpec,
                        autoPaste: autoPaste
                    )
                    if let err = onSave(item) {
                        saveError = err
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(content.isEmpty)
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.launcherEditorMinWidth,
            idealWidth: PerglassesTokens.launcherEditorIdealWidth,
            minHeight: PerglassesTokens.launcherEditorMinHeight,
            idealHeight: PerglassesTokens.launcherEditorIdealHeight
        )
    }
}

/// Modal sheet for creating or editing a declarative `LauncherAction` (`actions.json`, strictly human-only).
struct ActionEditorSheet: View {
    let existing: LauncherAction?
    let onValidateHotkey: (KeyCombo) -> String?
    let onListening: (Bool) -> Void
    let onSave: (LauncherAction) -> String?
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var enabled: Bool
    @State private var hotkeySpec: String?
    @State private var keyword: String
    @State private var input: ActionInputKind
    @State private var actionKind: ActionKind
    @State private var target: String
    @State private var autoPaste: Bool
    @State private var saveError: String?

    init(
        existing: LauncherAction?,
        onValidateHotkey: @escaping (KeyCombo) -> String? = { _ in nil },
        onListening: @escaping (Bool) -> Void,
        onSave: @escaping (LauncherAction) -> String?
    ) {
        self.existing = existing
        self.onValidateHotkey = onValidateHotkey
        self.onListening = onListening
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _enabled = State(initialValue: existing?.enabled ?? true)
        _hotkeySpec = State(initialValue: existing?.hotkey)
        _keyword = State(initialValue: existing?.keyword ?? "")
        _input = State(initialValue: existing?.input ?? .none)
        _actionKind = State(initialValue: existing?.action ?? .pasteSnippet)
        _target = State(initialValue: existing?.target ?? "")
        _autoPaste = State(initialValue: existing?.autoPaste ?? true)
    }

    private var targetPrompt: String {
        switch actionKind {
        case .pasteSnippet: L10n.tr("Text to copy or paste")
        case .openPathOrApp: L10n.tr("/Applications/Notes.app or ~/Documents")
        case .openURL: "https://example.com/?q={query}"
        case .runScript: "echo \"Hello $1\""
        case .dictionaryLookup: L10n.tr("Word or {query}")
        case .openPicker: L10n.tr("clipboard, snippets, or symbols")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text(existing == nil ? L10n.tr("New Hotkey Action") : L10n.tr("Edit Hotkey Action"))
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField(L10n.tr("Title"), text: $title, prompt: Text(verbatim: L10n.tr("e.g. Open Notes")))
                Toggle(L10n.tr("Enabled"), isOn: $enabled)
                Picker(L10n.tr("Action"), selection: $actionKind) {
                    ForEach(ActionKind.allCases, id: \.self) { kind in
                        Text(kind.localizedTitle).tag(kind)
                    }
                }
                Picker(L10n.tr("Input"), selection: $input) {
                    ForEach(ActionInputKind.allCases, id: \.self) { kind in
                        Text(kind.localizedTitle).tag(kind)
                    }
                }
                TextField(L10n.tr("Keyword"), text: $keyword, prompt: Text(verbatim: L10n.tr("Optional search keyword")))
                LabeledContent(L10n.tr("Global Hotkey")) {
                    ShortcutRecorder(
                        combo: hotkeySpec.flatMap(KeyCombo.init),
                        apply: { combo in
                            if let err = onValidateHotkey(combo) { return err }
                            hotkeySpec = combo.spec
                            return nil
                        },
                        listening: onListening,
                        onClear: { hotkeySpec = nil },
                        alignment: .trailing
                    )
                }
                TextField(L10n.tr("Target"), text: $target, prompt: Text(verbatim: targetPrompt))
                if actionKind == .pasteSnippet {
                    Toggle(L10n.tr("Auto-paste on trigger"), isOn: $autoPaste)
                }
            }
            .formStyle(.grouped)

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let item = LauncherAction(
                        id: existing?.id ?? UUID().uuidString,
                        title: trimmedTitle.isEmpty ? actionKind.title : trimmedTitle,
                        enabled: enabled,
                        hotkey: hotkeySpec,
                        keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
                        input: input,
                        action: actionKind,
                        target: target,
                        autoPaste: autoPaste
                    )
                    if let err = onSave(item) {
                        saveError = err
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.launcherEditorMinWidth,
            idealWidth: PerglassesTokens.launcherEditorIdealWidth,
            minHeight: PerglassesTokens.launcherEditorMinHeight,
            idealHeight: PerglassesTokens.launcherEditorIdealHeight
        )
    }
}

/// Modal CRUD editor for a `WebSearchTemplate` (`websearches.json`), strictly human-only.
struct WebSearchEditorSheet: View {
    let existing: WebSearchTemplate?
    let onSave: (WebSearchTemplate) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var keyword: String
    @State private var urlTemplate: String
    @State private var isFallback: Bool
    @State private var saveError: String?

    init(existing: WebSearchTemplate?, onSave: @escaping (WebSearchTemplate) -> String?) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _keyword = State(initialValue: existing?.keyword ?? "")
        _urlTemplate = State(initialValue: existing?.urlTemplate ?? "https://www.google.com/search?q={query}")
        _isFallback = State(initialValue: existing?.isFallback ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text(existing == nil ? L10n.tr("New Web Search") : L10n.tr("Edit Web Search"))
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField(L10n.tr("Name"), text: $name, prompt: Text(verbatim: L10n.tr("e.g. Google AI Mode")))
                TextField(L10n.tr("Keyword"), text: $keyword, prompt: Text(verbatim: L10n.tr("e.g. ai")))
                TextField(L10n.tr("URL Template"), text: $urlTemplate, prompt: Text(verbatim: "https://www.google.com/search?q={query}&udm=50"))
                    .ltrPinned()
                Toggle(L10n.tr("Show as fallback in Quick Search"), isOn: $isFallback)
            }
            .formStyle(.grouped)

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanKw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let item = WebSearchTemplate(
                        id: existing?.id ?? UUID().uuidString,
                        name: cleanName.isEmpty ? cleanKw : cleanName,
                        keyword: cleanKw,
                        aliases: existing?.aliases ?? [],
                        urlTemplate: cleanURL,
                        isFallback: isFallback
                    ) else {
                        saveError = L10n.tr("URL template must use http:// or https:// with a valid host.")
                        return
                    }
                    if let err = onSave(item) {
                        saveError = err
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(
                    keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(PerglassesTokens.launcherEditorPadding)
        .frame(
            minWidth: PerglassesTokens.launcherEditorMinWidth,
            idealWidth: PerglassesTokens.launcherEditorIdealWidth,
            minHeight: PerglassesTokens.launcherEditorMinHeight,
            idealHeight: PerglassesTokens.launcherEditorIdealHeight
        )
    }
}
