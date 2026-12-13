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
            Text(existing == nil ? "New Snippet" : "Edit Snippet")
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField("Name", text: $name, prompt: Text(verbatim: "e.g. Signoff"))
                TextField("Keyword", text: $keyword, prompt: Text(verbatim: "e.g. ;br"))
                TextField("Category", text: $category, prompt: Text(verbatim: "General"))
                LabeledContent("Global Hotkey") {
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
                Toggle("Auto-paste on trigger", isOn: $autoPaste)
                VStack(alignment: .leading, spacing: PerglassesTokens.launcherSettingsCompactSpacing) {
                    Text("Content")
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $content)
                        .font(.system(size: PerglassesTokens.fontBody, design: .monospaced))
                        .frame(minHeight: PerglassesTokens.launcherEditorContentHeight)
                        .accessibilityLabel("Snippet content")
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
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let item = SnippetItem(
                        id: existing?.id ?? UUID().uuidString,
                        name: trimmedName.isEmpty ? "Untitled Snippet" : trimmedName,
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
        case .pasteSnippet: "Text to copy or paste"
        case .openPathOrApp: "/Applications/Notes.app or ~/Documents"
        case .openURL: "https://example.com/?q={query}"
        case .runScript: "echo \"Hello $1\""
        case .dictionaryLookup: "Word or {query}"
        case .openPicker: "clipboard, snippets, or symbols"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.launcherEditorSpacing) {
            Text(existing == nil ? "New Hotkey Action" : "Edit Hotkey Action")
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField("Title", text: $title, prompt: Text(verbatim: "e.g. Open Notes"))
                Toggle("Enabled", isOn: $enabled)
                Picker("Action", selection: $actionKind) {
                    ForEach(ActionKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                Picker("Input", selection: $input) {
                    ForEach(ActionInputKind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                TextField("Keyword", text: $keyword, prompt: Text(verbatim: "Optional search keyword"))
                LabeledContent("Global Hotkey") {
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
                TextField("Target", text: $target, prompt: Text(verbatim: targetPrompt))
                if actionKind == .pasteSnippet {
                    Toggle("Auto-paste on trigger", isOn: $autoPaste)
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
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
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
            Text(existing == nil ? "New Web Search" : "Edit Web Search")
                .font(.system(size: PerglassesTokens.fontTitle2, weight: .semibold))

            Form {
                TextField("Name", text: $name, prompt: Text(verbatim: "e.g. Google AI Mode"))
                TextField("Keyword", text: $keyword, prompt: Text(verbatim: "e.g. ai"))
                TextField("URL Template", text: $urlTemplate, prompt: Text(verbatim: "https://www.google.com/search?q={query}&udm=50"))
                Toggle("Show as fallback in Quick Search", isOn: $isFallback)
            }
            .formStyle(.grouped)

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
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
                        saveError = "URL template must use http:// or https:// with a valid host."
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
