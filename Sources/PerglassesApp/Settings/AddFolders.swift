import AppKit
import PerglassesCore
import PerglassesLauncher
import PerglassesControl
import SwiftUI

/// Settings → Folders → Add Folders…: a sheet like onboarding's folder step. It lists the usual folders that aren't
/// searched yet and any other folder you choose, each with what's in it, how long its first pass takes and its
/// subfolders; nothing changes until Add. With nothing left to suggest, it starts from the open panel.
///
/// With `code`, Settings → Code's: folders for code search, each opening to its repos, with how long reading them
/// takes and how much room their index needs.
final class AddFoldersController {
    private unowned let app: AppController
    private(set) var choices: FolderChoices?
    private var sheet: NSWindow?
    let code: Bool
    /// The folders changed (Settings refreshes its list).
    var onAdded: () -> Void = {}

    init(app: AppController, code: Bool = false) {
        self.app = app
        self.code = code
    }

    var isOpen: Bool { choices != nil }

    func begin(on window: NSWindow?) {
        guard choices == nil else { return }
        let settings = app.model.settings
        let selection = code
            ? FolderSelection(skipped: settings.codeExcluded.map(\.path), kept: settings.codeRoots.map(\.path))
            : FolderSelection(skipped: settings.excludedFolders.map(\.path), kept: settings.roots.map(\.path))
        let suggestions = (code ? CodeFolders.candidates(searched: settings.roots) : OnboardingState.candidates())
            .filter { !selection.isSearched($0.path) }
        let choices = FolderChoices(rows: suggestions, selection: selection, types: code ? [] : settings.excludedTypes,
                                    code: code)
        self.choices = choices
        // Snapshot runs never put an open panel on screen (-debugChoices picks folders instead).
        guard suggestions.isEmpty, !AppController.offscreen else { return present(choices, on: window) }
        let pickMessage = code
            ? L10n.tr("Choose code folders for Perglasses to search.")
            : L10n.tr("Choose folders for Perglasses to search.")
        app.pickFolders(for: window, message: pickMessage) { [weak self] picked in
            guard let self else { return }
            guard !picked.isEmpty else {
                self.choices = nil
                return
            }
            choices.add(picked)
            present(choices, on: window)
        }
    }

    private func present(_ choices: FolderChoices, on window: NSWindow?) {
        let view = AddFoldersView(choices: choices,
                                  pick: { [weak self] in self?.pick() },
                                  cancel: { [weak self] in self?.end() },
                                  add: { [weak self] in self?.add() })
        let host = NSHostingController(rootView: view.appLayoutDirection())
        host.view.userInterfaceLayoutDirection = L10n.appKitLayoutDirection
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled]
        sheet.title = code ? L10n.tr("Code Folders") : L10n.tr("Add Folders")
        self.sheet = sheet
        choices.startEstimates()
        log("add folders: \(choices.rows.count) to choose from")
        guard !AppController.offscreen else { return }   // snapshot runs draw it without showing it
        if let window, window.isVisible { window.beginSheet(sheet) } else { app.present(sheet) }
    }

    private func pick() {
        let pickMessage = code
            ? L10n.tr("Choose code folders for Perglasses to search.")
            : L10n.tr("Choose folders for Perglasses to search.")
        app.pickFolders(for: sheet, message: pickMessage) { [weak self] picked in
            guard !picked.isEmpty else { return }
            self?.choices?.add(picked)
        }
    }

    func add() {
        guard let choices else { return }
        log("add \(code ? "code " : "")folders: \(choices.roots.map { tildePath($0.path) })"
            + (choices.skipped.isEmpty ? "" : " minus \(choices.skipped.map { tildePath($0.path) })"))
        if code {
            app.applyCodeFolders(choices.roots, excluded: choices.skipped)
        } else {
            app.applyFolders(choices.roots, excluded: choices.skipped)
        }
        end()
        onAdded()
    }

    func end() {
        if let sheet {
            if let parent = sheet.sheetParent { parent.endSheet(sheet) } else { sheet.close() }
        }
        sheet = nil
        choices = nil
    }

    func snapshot(to url: URL) throws {
        try Snapshot.write(sheet, to: url)
    }
}

private struct AddFoldersView: View {
    let choices: FolderChoices
    let pick: () -> Void
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: PerglassesTokens.addFoldersContentSpacing) {
                if choices.code {
                    StepTitle(title: L10n.tr("Search your code"),
                              subtitle: L10n.tr("Pick the folders that hold your projects; open one to pick among its repos. Perglasses reads each once, then what changes. Code is searched on its own: type code: in the search panel."))
                } else {
                    StepTitle(title: L10n.tr("Add folders to search"),
                              subtitle: L10n.tr("Perglasses reads a new folder once, then keeps up with what changes in it. Open a folder to pick some of its subfolders."))
                }
                ScrollView {
                    FolderList(choices: choices, addTitle: L10n.tr("Choose Another Folder…"), add: pick)
                    if choices.code { CodeFolderNote().padding(.top, PerglassesTokens.addFoldersNoteTopPadding) }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, PerglassesTokens.addFoldersHorizontalPadding)
            .padding(.top, PerglassesTokens.addFoldersTopPadding)
            .padding(.bottom, PerglassesTokens.addFoldersBottomPadding)
            Divider()
            HStack(spacing: PerglassesTokens.addFoldersFooterSpacing) {
                Text(summary)
                    .font(.system(size: PerglassesTokens.fontSubhead))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: PerglassesTokens.addFoldersFooterTrailingSpacer)
                Button(L10n.tr("Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Add"), action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!choices.changesSomething)
            }
            .controlSize(.large)
            .padding(.horizontal, PerglassesTokens.addFoldersFooterHorizontalPadding)
            .frame(height: PerglassesTokens.addFoldersFooterHeight)
        }
        .frame(width: PerglassesTokens.addFoldersSheetWidth, height: PerglassesTokens.addFoldersSheetHeight)
    }

    private var summary: String {
        guard choices.changesSomething else { return L10n.tr("Check the folders to add") }
        guard choices.estimatesDone else { return L10n.tr("Looking at the folders…") }
        let time = choices.totalSeconds < 1 ? L10n.tr("under a second") : L10n.fmt("about %@", roughDuration(choices.totalSeconds))
        if choices.code {
            return L10n.fmt("Adds %@ of indexing and %@", time, roughBytes(choices.totalBytes))
        }
        let later = choices.totalLaterSeconds
        if later >= 30 {
            return L10n.fmt("Adds %@ of indexing, and %@ more for long files", time, roughDuration(later))
        }
        return L10n.fmt("Adds %@ of indexing", time)
    }
}

/// What code search leaves out, under a list of code folders.
struct CodeFolderNote: View {
    var body: some View {
        Label {
            Text(L10n.tr("Code search reads source files, notebooks and a repo's own docs. It skips what git ignores, vendored and generated code, data files, and anything that looks like a key or a password."))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.system(size: PerglassesTokens.fontCaption))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PerglassesTokens.folderNoteHorizontalPadding)
    }
}
