import AppKit
import PerglassesCore
import PerglassesLauncher
import Foundation

struct WebSearchMatch: Equatable, Sendable {
    let template: WebSearchTemplate
    let argument: String
    let url: URL
    let isFallback: Bool
    let isDirectURL: Bool

    init(
        template: WebSearchTemplate,
        argument: String,
        url: URL,
        isFallback: Bool = false,
        isDirectURL: Bool = false
    ) {
        self.template = template
        self.argument = argument
        self.url = url
        self.isFallback = isFallback
        self.isDirectURL = isDirectURL
    }
}

struct ScriptExecutionEntry: Equatable, Sendable {
    let manifest: ScriptManifestEntry
    let argument: String
}

/// An action inside the `⌘K` / `Tab` Action Palette for a selected entry.
struct PanelAction: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case open
        case reveal
        case copyPath
        case copyFile
        case copyValue
        case copyLink
        case largeType
        case openInTerminal
        case quickLook
        case moveToTrash
        case quitApp
        case openInDictionary
        case copyDefinition
        case copyContactEmail
        case copyContactPhone
        case composeMail
        case startFaceTime
        case sendMessage
        case openContact
        case joinMeeting
        case copyMeetingLink
        case openInCalendar
        case toggleReminder
        case openInReminders
        case switchToTab
        case copyURL
        case openURL
        case talkInGravitas
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let symbol: String
    let shortcutHint: String?
    let requiresConfirm: Bool

    var id: String { "action:\(kind.rawValue)" }
}

/// Unified entry model for the sub-15ms Spotlight + Alfred panel.
enum PanelEntry: Identifiable, Equatable {
    case app(AppItem, isRunning: Bool)
    case menuCommand(MenuBarCommand)
    case shortcut(ShortcutMatch)
    case calculation(CalculationResult)
    case conversion(ConversionResult)
    case allSnippets(count: Int)
    case clipboard(ClipboardItem)
    case snippet(SnippetItem)
    case recipe(RecipeIR, argument: String = "", quickKey: String? = nil)
    case symbol(SymbolItem)
    case action(LauncherAction, argument: String)
    case windowAction(WindowAction)
    case openWindow(OpenWindowItem)
    case audioOutput(AudioOutputDevice)
    case command(SystemCommandInvocation)
    case webSearch(WebSearchMatch)
    case dictionary(DictionaryEntry)
    case contact(ContactRecord)
    case calendarEvent(CalendarEventRecord)
    case reminder(ReminderRecord)
    case createReminder(QuickReminderCommand)
    case browserTab(BrowserTab)
    case browserBookmark(BrowserBookmark)
    case path(PathEntry)
    case textTransform(TextTransformResult)
    case scriptResult(ScriptExecutionEntry)
    case file(ResultRow)

    var id: String {
        switch self {
        case let .app(item, _): return "app:\(item.id)"
        case let .menuCommand(cmd): return cmd.id
        case let .shortcut(match): return "shortcut:\(match.item.name):\(match.argument)"
        case let .calculation(res): return "calc:\(res.expression)"
        case let .conversion(res): return "conv:\(res.category.rawValue):\(res.inputExpression)"
        case .allSnippets: return "all-snippets"
        case let .clipboard(item): return "clip:\(item.id)"
        case let .snippet(item): return "snip:\(item.id)"
        case let .recipe(item, arg, _): return arg.isEmpty ? "recipe:\(item.id)" : "recipe:\(item.id):\(arg)"
        case let .symbol(item): return "sym:\(item.id)"
        case let .action(item, arg): return "act:\(item.id):\(arg)"
        case let .windowAction(act): return "win:\(act.rawValue)"
        case let .openWindow(win): return win.id
        case let .audioOutput(dev): return "audio:\(dev.uid)"
        case let .command(cmd): return cmd.id
        case let .webSearch(match): return "web:\(match.template.id):\(match.argument)"
        case let .dictionary(entry): return "dict:\(entry.word)"
        case let .contact(person): return "contact:\(person.id)"
        case let .calendarEvent(ev): return "cal:\(ev.id)"
        case let .reminder(rem): return "rem:\(rem.id)"
        case let .createReminder(cmd): return "rem-new:\(cmd.title)"
        case let .browserTab(tab): return tab.id
        case let .browserBookmark(bm): return "bm:\(bm.id)"
        case let .path(entry): return "path:\(entry.id)"
        case let .textTransform(res): return "xform:\(res.title):\(res.input)"
        case let .scriptResult(entry): return "script:\(entry.manifest.id):\(entry.argument)"
        case let .file(row): return row.id
        }
    }

    var groupTitle: String {
        switch self {
        case .calculation: L10n.tr("Calculator")
        case .conversion: L10n.tr("Converter")
        case let .app(item, _): item.isSystemSetting ? L10n.tr("System Settings") : L10n.tr("Applications")
        case .menuCommand: L10n.tr("Menu Commands")
        case .shortcut: L10n.tr("Shortcuts")
        case .allSnippets: L10n.tr("Clipboard & Snippets")
        case .clipboard: L10n.tr("Clipboard History")
        case .snippet: L10n.tr("Snippets")
        case .recipe: L10n.tr("Reflex Recipes")
        case .symbol: L10n.tr("Symbols & IPA")
        case .action: L10n.tr("Actions")
        case .windowAction: L10n.tr("Window Management")
        case .openWindow: L10n.tr("Open Windows")
        case .audioOutput: L10n.tr("Audio Output")
        case .command: L10n.tr("Commands")
        case .webSearch: L10n.tr("Web Search")
        case .dictionary: L10n.tr("Dictionary")
        case .contact: L10n.tr("Contacts")
        case .calendarEvent: L10n.tr("Calendar")
        case .reminder, .createReminder: L10n.tr("Reminders")
        case .browserTab: L10n.tr("Open Tabs")
        case .browserBookmark: L10n.tr("Bookmarks")
        case .path: L10n.tr("Path")
        case .textTransform: L10n.tr("Transform")
        case .scriptResult: L10n.tr("Scripts")
        case let .file(row): ResultGroupKind(row.kind).localizedTitle
        }
    }

    var title: String {
        switch self {
        case let .app(item, _): item.name
        case let .menuCommand(cmd): cmd.title
        case let .shortcut(match): match.item.name
        case let .calculation(res): res.formattedValue
        case let .conversion(res): res.formattedValue
        case .allSnippets: L10n.tr("All Snippets")
        case let .clipboard(item): item.previewTitle
        case let .snippet(item): item.name
        case let .recipe(item, _, _): item.name
        case let .symbol(item): "\(item.glyph)  \(item.name)"
        case let .action(item, arg): arg.isEmpty ? item.title : "\(item.title): \(arg)"
        case let .windowAction(act): act.localizedTitle
        case let .openWindow(win): win.title
        case let .audioOutput(dev): dev.name
        case let .command(cmd): cmd.title
        case let .webSearch(match):
            match.isDirectURL
                ? L10n.fmt("Open %@", match.argument)
                : (match.template.isGoogleAIMode
                   ? L10n.fmt("Ask %@: “%@”", match.template.name, match.argument)
                   : L10n.fmt("Search %@ for “%@”", match.template.name, match.argument))
        case let .dictionary(entry): entry.headword
        case let .contact(person): person.displayName
        case let .calendarEvent(ev): ev.title
        case let .reminder(rem): rem.title
        case let .createReminder(cmd): L10n.fmt("Add Reminder: “%@”", cmd.title)
        case let .browserTab(tab): tab.title
        case let .browserBookmark(bm): bm.title
        case let .path(entry): entry.name
        case let .textTransform(res): res.output
        case let .scriptResult(entry): entry.argument.isEmpty ? entry.manifest.title : "\(entry.manifest.title): \(entry.argument)"
        case let .file(row): row.title
        }
    }

    var subtitle: String {
        switch self {
        case let .app(item, running):
            if item.isSystemSetting { return L10n.tr("System Settings") }
            return running ? L10n.tr("Application · Running") : L10n.tr("Application")
        case let .menuCommand(cmd):
            return cmd.rowSubtitle
        case let .shortcut(match):
            var parts: [String] = []
            if let folder = match.item.folder, !folder.isEmpty {
                parts.append(folder)
            } else {
                parts.append(L10n.tr("Apple Shortcut"))
            }
            if !match.argument.isEmpty {
                parts.append(L10n.fmt("Input: %@", match.argument))
            }
            return parts.joined(separator: " · ")
        case let .calculation(res): return res.expression
        case let .conversion(res): return res.subtitle
        case let .allSnippets(count):
            return count == 1
                ? L10n.tr("Browse 1 saved snippet ↩")
                : L10n.fmt("Browse %@ saved snippets ↩", count.formatted())
        case let .clipboard(item):
            let app = item.sourceApp ?? L10n.tr("Clipboard")
            let date = Date(timeIntervalSince1970: item.createdAt)
            return "\(app) · \(LocaleFormatters.shortTime(date, locale: L10n.activeLocale))"
        case let .snippet(item):
            let base = item.keyword.isEmpty ? item.category : "\(item.keyword) · \(item.category)"
            if let hk = item.hotkey, let combo = KeyCombo(hk) {
                return "\(base) · \(L10n.ltr(combo.display))"
            }
            return base
        case let .recipe(item, arg, _):
            let stepCount = item.steps.count == 1
                ? L10n.tr("1 step")
                : L10n.fmt("%@ steps", item.steps.count.formatted())
            var parts = [L10n.tr("Workflow"), stepCount]
            if !arg.isEmpty { parts.append(L10n.fmt("Input: %@", arg)) }
            if let kw = item.keyword, !kw.isEmpty { parts.append(kw) }
            if let hk = item.hotkey, let combo = KeyCombo(hk) { parts.append(L10n.ltr(combo.display)) }
            return parts.joined(separator: " · ")
        case let .symbol(item): return "\(item.category) · \(item.keywords.prefix(3).joined(separator: ", "))"
        case let .action(item, _):
            var parts = [item.action.localizedTitle]
            if let kw = item.keyword, !kw.isEmpty { parts.append(kw) }
            if let hk = item.hotkey, let combo = KeyCombo(hk) { parts.append(L10n.ltr(combo.display)) }
            return parts.joined(separator: " · ")
        case let .windowAction(act): return L10n.fmt("Window · %@", act.localizedTitle)
        case let .openWindow(win): return win.subtitle
        case let .audioOutput(dev): return dev.subtitle
        case let .command(cmd): return cmd.subtitle
        case let .webSearch(match):
            let host = match.url.host ?? match.url.absoluteString
            if match.isDirectURL { return L10n.fmt("Open URL · %@", L10n.ltr(match.url.absoluteString)) }
            if match.isFallback {
                if match.template.isGoogleAIMode { return "\(L10n.ltr(host)) · \(L10n.ltr("⌥↩"))" }
                if match.template.id == "google" || match.template.keyword.lowercased() == "g" {
                    return "\(L10n.ltr(host)) · \(L10n.ltr("⌃↩"))"
                }
            }
            return host
        case let .dictionary(entry): return entry.summary
        case let .contact(person): return person.primarySubtitle
        case let .calendarEvent(ev): return ev.rowSubtitle()
        case let .reminder(rem): return rem.rowSubtitle()
        case let .createReminder(cmd):
            if let due = cmd.dueDate {
                return L10n.fmt("Create reminder · Due %@", LocaleFormatters.abbreviatedDateTime(due, locale: L10n.activeLocale))
            }
            return L10n.tr("Create reminder in default Reminders list")
        case let .browserTab(tab): return tab.rowSubtitle
        case let .browserBookmark(bm): return bm.rowSubtitle
        case let .path(entry):
            let parent = entry.url.deletingLastPathComponent().lastPathComponent
            return parent.isEmpty || parent == "/" ? L10n.tr("Macintosh HD") : parent
        case let .textTransform(res): return res.title
        case let .scriptResult(entry): return L10n.fmt("Workflow · %@", entry.manifest.keyword)
        case let .file(row): return row.parentFolderName
        }
    }

    var symbolName: String {
        switch self {
        case let .app(item, _): item.isSystemSetting ? (item.symbolName ?? "gearshape.fill") : "app.fill"
        case .menuCommand: "menubar.rectangle"
        case .shortcut: "square.2.layers.3d.top.filled"
        case .calculation: "equal.circle.fill"
        case let .conversion(res): res.category.symbolName
        case .allSnippets: "text.badge.plus"
        case let .clipboard(item):
            switch item.kind {
            case .text: "doc.on.clipboard"
            case .fileURL: "doc.on.doc"
            case .image: "photo.on.rectangle"
            }
        case .snippet: "text.badge.plus"
        case let .recipe(item, _, _): item.usesAI ? "sparkles" : "bolt.fill"
        case .symbol: "character.book.closed"
        case let .action(item, _): item.action.symbol
        case let .windowAction(act): act.symbol
        case .openWindow: "macwindow"
        case let .audioOutput(dev): dev.symbolName
        case let .command(cmd): cmd.kind.symbol
        case let .webSearch(match):
            match.isDirectURL ? "safari" : (match.template.isGoogleAIMode ? "sparkles" : "globe")
        case .dictionary: "book.closed.fill"
        case .contact: "person.crop.circle.fill"
        case let .calendarEvent(ev): ev.meetingLink != nil ? "video.fill" : "calendar"
        case let .reminder(rem): rem.isCompleted ? "checkmark.circle.fill" : "circle"
        case .createReminder: "plus.circle.fill"
        case let .browserTab(tab): tab.browser.symbolName
        case let .browserBookmark(bm): bm.browser.symbolName
        case let .path(entry): entry.isDirectory ? "folder.fill" : "doc.fill"
        case .textTransform: "wand.and.stars"
        case .scriptResult: "terminal"
        case let .file(row): row.kind.symbol
        }
    }

    /// Quick Key pill badge displayed when an entry is promoted by an exact 2–4 char Quick Key (e.g. `"Quick Key: em"`).
    var quickKeyPillText: String? {
        switch self {
        case let .shortcut(match):
            if let qk = match.matchedQuickKey { return L10n.fmt("Quick Key: %@", L10n.ltr(qk)) }
            return nil
        case let .recipe(_, _, quickKey):
            if let qk = quickKey, !qk.isEmpty { return L10n.fmt("Quick Key: %@", L10n.ltr(qk)) }
            return nil
        default:
            return nil
        }
    }

    /// Active status checkmark badge for CoreAudio active default output or active Keep Mac Awake assertion.
    var activeStatusBadge: String? {
        switch self {
        case let .audioOutput(dev):
            return dev.isDefault ? L10n.tr("✓ Active") : nil
        case let .command(cmd):
            return cmd.isActive ? L10n.tr("✓ Active") : nil
        default:
            return nil
        }
    }

    /// Right-aligned native shortcut pill (e.g. `"⇧⌘E"` on active-app menu commands).
    var menuShortcutBadge: String? {
        if case let .menuCommand(cmd) = self { return cmd.shortcutDisplay }
        return nil
    }

    var fileURL: URL? {
        switch self {
        case let .app(item, _): return item.isSystemSetting ? nil : item.url
        case let .path(entry): return entry.url
        case let .file(row): return row.url
        case let .clipboard(item):
            if let first = item.filePaths.first {
                return URL(fileURLWithPath: first)
            }
            if item.kind == .image, let blob = item.blobPath {
                return URL(fileURLWithPath: blob)
            }
            return nil
        default: return nil
        }
    }

    /// All file URLs eligible for native Finder/Mail/Chat drag-out (`G11`).
    var dragFileURLs: [URL] {
        switch self {
        case let .file(row):
            return [row.url]
        case let .path(entry):
            return [entry.url]
        case let .app(item, _):
            return item.isSystemSetting ? [] : [item.url]
        case let .clipboard(item):
            switch item.kind {
            case .fileURL:
                return item.filePaths.map { URL(fileURLWithPath: $0) }
            case .image:
                if let blob = item.blobPath, FileManager.default.fileExists(atPath: blob) {
                    return [URL(fileURLWithPath: blob)]
                }
                return []
            case .text:
                return []
            }
        default:
            return []
        }
    }

    /// Human-readable tilde path (+ size & modified date when available) shown in the footer while holding `⌘`.
    var commandPathFooterText: String? {
        let locale = L10n.activeLocale
        switch self {
        case let .file(row):
            let modTS = row.modified.timeIntervalSince1970
            return CommandPathFooterFormatter.format(
                path: row.url.path,
                fileSizeBytes: row.size > 0 ? row.size : nil,
                modifiedTimestamp: modTS > 0 ? modTS : nil,
                isDirectory: false,
                locale: locale
            )
        case let .path(entry):
            return CommandPathFooterFormatter.format(
                path: entry.url.path,
                fileSizeBytes: entry.isDirectory ? nil : entry.fileSizeBytes,
                modifiedTimestamp: entry.modifiedTimestamp,
                isDirectory: entry.isDirectory,
                locale: locale
            )
        case let .app(item, _) where !item.isSystemSetting:
            return CommandPathFooterFormatter.format(path: item.url.path, isDirectory: true, locale: locale)
        case let .clipboard(item):
            if let first = item.filePaths.first {
                return CommandPathFooterFormatter.format(path: first, isDirectory: false, locale: locale)
            }
            if item.kind == .image, let blob = item.blobPath {
                return CommandPathFooterFormatter.format(
                    path: blob,
                    fileSizeBytes: Int64(item.byteSize),
                    modifiedTimestamp: item.createdAt,
                    isDirectory: false,
                    locale: locale
                )
            }
            return nil
        default:
            return nil
        }
    }

    /// URL eligible for `⌘L` Copy Link.
    var copyLinkURL: URL? {
        switch self {
        case let .webSearch(match):
            return match.url
        case let .clipboard(item):
            if item.kind == .text, let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = WebSearchTemplate.directURL(from: text) {
                return url
            }
            return nil
        default:
            return nil
        }
    }

    /// Text payload displayed in `⌘L` Large Type overlay when no link applies.
    var largeTypePayload: (title: String, body: String)? {
        switch self {
        case let .calculation(res):
            return (res.expression, res.formattedValue)
        case let .conversion(res):
            return (res.inputExpression, res.formattedValue)
        case let .dictionary(dict):
            return (dict.headword, dict.summary)
        case let .clipboard(item):
            if let text = item.text, !text.isEmpty {
                return (item.sourceApp ?? L10n.tr("Clipboard"), text)
            }
            return (item.previewTitle, item.filePaths.joined(separator: "\n"))
        case let .snippet(item):
            return (item.name, item.content)
        case let .symbol(item):
            return (item.name, item.glyph)
        case let .textTransform(res):
            return (res.title, res.output)
        case let .file(row):
            return (row.title, tildePath(row.url.path))
        case let .path(entry):
            return (entry.name, tildePath(entry.url.path))
        case let .app(item, _):
            return (item.name, item.isSystemSetting ? item.url.absoluteString : tildePath(item.url.path))
        case let .openWindow(win):
            return (win.appName, win.title)
        case let .audioOutput(dev):
            return (dev.subtitle, dev.name)
        case let .command(cmd):
            return (cmd.title, cmd.subtitle)
        default:
            return nil
        }
    }

    var resultRow: ResultRow? {
        if case let .file(row) = self { return row }
        return nil
    }

    /// Context actions shown when pressing `⌘K` or `Tab`.
    var paletteActions: [PanelAction] {
        switch self {
        case let .app(item, isRunning):
            var actions = [
                PanelAction(kind: .open, title: L10n.fmt("Open %@", item.name), subtitle: L10n.tr("Launch or bring to front"),
                            symbol: "arrow.up.forward.app", shortcutHint: "↩", requiresConfirm: false),
            ]
            if !item.isSystemSetting {
                actions.append(PanelAction(kind: .reveal, title: L10n.tr("Show in Finder"), subtitle: tildePath(item.url.path),
                                           symbol: "folder", shortcutHint: "⌘R", requiresConfirm: false))
                actions.append(PanelAction(kind: .copyPath, title: L10n.tr("Copy Path"), subtitle: item.url.path,
                                           symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false))
            }
            if isRunning {
                actions.append(PanelAction(kind: .quitApp, title: L10n.fmt("Quit %@", item.name), subtitle: L10n.tr("Terminate running application"),
                                           symbol: "power", shortcutHint: "⌘Q", requiresConfirm: false))
            }
            return actions
        case let .file(row):
            return [
                PanelAction(kind: .open, title: row.openTitle, subtitle: row.name,
                            symbol: "arrow.up.forward.square", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .talkInGravitas, title: L10n.tr("Talk to Result in Gravitas"), subtitle: L10n.tr("Hand off grounded file context via MCP"),
                            symbol: "bubble.left.and.text.bubble.right", shortcutHint: "⌘T", requiresConfirm: false),
                PanelAction(kind: .reveal, title: L10n.tr("Show in Finder"), subtitle: row.folder,
                            symbol: "folder", shortcutHint: "⌘R", requiresConfirm: false),
                PanelAction(kind: .copyFile, title: L10n.tr("Copy File"), subtitle: L10n.tr("Copy file reference to clipboard"),
                            symbol: "doc.on.clipboard", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .copyPath, title: L10n.tr("Copy Path"), subtitle: row.url.path,
                            symbol: "link", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .openInTerminal, title: L10n.tr("Open Folder in Terminal"), subtitle: row.folder,
                            symbol: "terminal", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .quickLook, title: L10n.tr("Quick Look"), subtitle: L10n.tr("Preview without opening"),
                            symbol: "eye", shortcutHint: "␣", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: row.title,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
                PanelAction(kind: .moveToTrash, title: L10n.tr("Move to Trash"), subtitle: L10n.tr("Requires confirmation"),
                            symbol: "trash", shortcutHint: nil, requiresConfirm: true),
            ]
        case let .path(entry):
            return [
                PanelAction(kind: .open, title: L10n.fmt("Open %@", entry.name), subtitle: tildePath(entry.url.path),
                            symbol: "arrow.up.forward.square", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .reveal, title: L10n.tr("Show in Finder"), subtitle: tildePath(entry.url.deletingLastPathComponent().path),
                            symbol: "folder", shortcutHint: "⌘R", requiresConfirm: false),
                PanelAction(kind: .copyPath, title: L10n.tr("Copy Path"), subtitle: entry.url.path,
                            symbol: "link", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .openInTerminal, title: L10n.tr("Open in Terminal"), subtitle: tildePath(entry.url.path),
                            symbol: "terminal", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .moveToTrash, title: L10n.tr("Move to Trash"), subtitle: L10n.tr("Requires confirmation"),
                            symbol: "trash", shortcutHint: nil, requiresConfirm: true),
            ]
        case let .dictionary(entry):
            let dictURL = entry.dictionaryAppURL ?? NativeDictionary.dictionaryAppURL(for: entry.word)
            return [
                PanelAction(kind: .openInDictionary, title: L10n.tr("Open in Dictionary.app"),
                            subtitle: dictURL?.absoluteString ?? "dict://\(entry.word)",
                            symbol: "book.closed.fill", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyDefinition, title: L10n.tr("Copy Definition"),
                            subtitle: entry.summary,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"),
                            subtitle: entry.headword,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .audioOutput(dev):
            return [
                PanelAction(kind: .open, title: dev.isDefault ? L10n.fmt("Keep %@ Active", dev.name) : L10n.fmt("Switch Output to %@", dev.name),
                            subtitle: dev.subtitle, symbol: dev.symbolName, shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyValue, title: L10n.tr("Copy Device Name"), subtitle: dev.name,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
            ]
        case let .openWindow(win):
            return [
                PanelAction(kind: .open, title: L10n.tr("Focus Window"), subtitle: "\(win.appName) — \(win.title)",
                            symbol: "macwindow", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyValue, title: L10n.tr("Copy Window Title"), subtitle: win.title,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: win.title,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .command(cmd):
            return [
                PanelAction(kind: .open, title: L10n.fmt("Run %@", cmd.title), subtitle: cmd.subtitle,
                            symbol: cmd.kind.symbol, shortcutHint: "↩", requiresConfirm: cmd.kind.requiresDoubleConfirm),
                PanelAction(kind: .copyValue, title: L10n.tr("Copy Command Name"), subtitle: cmd.title,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
            ]
        case let .webSearch(match):
            return [
                PanelAction(kind: .open, title: L10n.tr("Open in Browser"), subtitle: match.url.absoluteString,
                            symbol: "safari", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyLink, title: L10n.tr("Copy Link"), subtitle: match.url.absoluteString,
                            symbol: "link", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .calculation(res):
            return [
                PanelAction(kind: .copyValue, title: L10n.fmt("Copy %@", res.formattedValue), subtitle: res.expression,
                            symbol: "doc.on.doc", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: res.formattedValue,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .conversion(res):
            return [
                PanelAction(kind: .copyValue, title: L10n.fmt("Copy %@", res.formattedValue), subtitle: res.inputExpression,
                            symbol: "doc.on.doc", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: res.formattedValue,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .clipboard(item):
            var actions = [
                PanelAction(kind: .open, title: L10n.tr("Paste Item"), subtitle: item.previewTitle,
                            symbol: "doc.on.clipboard", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyValue, title: L10n.tr("Copy to Clipboard"), subtitle: item.sourceApp ?? L10n.tr("Clipboard"),
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
            ]
            if fileURL != nil {
                actions.append(PanelAction(kind: .reveal, title: L10n.tr("Show in Finder"), subtitle: tildePath(fileURL!.path),
                                           symbol: "folder", shortcutHint: "⌘R", requiresConfirm: false))
            }
            if copyLinkURL != nil {
                actions.append(PanelAction(kind: .copyLink, title: L10n.tr("Copy Link"), subtitle: copyLinkURL!.absoluteString,
                                           symbol: "link", shortcutHint: "⌘L", requiresConfirm: false))
            } else {
                actions.append(PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: item.previewTitle,
                                           symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false))
            }
            return actions
        case let .snippet(item):
            return [
                PanelAction(kind: .open, title: L10n.tr("Paste Snippet"), subtitle: item.name,
                            symbol: "text.badge.plus", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyValue, title: L10n.tr("Copy Content"), subtitle: item.content,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .largeType, title: L10n.tr("Show Large Type"), subtitle: item.name,
                            symbol: "textformat.size.larger", shortcutHint: "⌘L", requiresConfirm: false),
            ]
        case let .contact(person):
            var actions: [PanelAction] = []
            if let email = person.primaryEmail {
                actions.append(PanelAction(kind: .copyContactEmail, title: L10n.tr("Copy Email"),
                                           subtitle: email, symbol: "doc.on.doc",
                                           shortcutHint: "⌘C", requiresConfirm: false))
                actions.append(PanelAction(kind: .composeMail, title: L10n.tr("Compose Mail"),
                                           subtitle: "mailto:\(email)", symbol: "envelope.fill",
                                           shortcutHint: nil, requiresConfirm: false))
            }
            if let phone = person.primaryPhone {
                actions.append(PanelAction(kind: .copyContactPhone, title: L10n.tr("Copy Phone"),
                                           subtitle: phone, symbol: "phone.fill",
                                           shortcutHint: nil, requiresConfirm: false))
            }
            if person.faceTimeURL != nil {
                actions.append(PanelAction(kind: .startFaceTime, title: L10n.tr("FaceTime"),
                                           subtitle: person.primaryPhone ?? person.primaryEmail ?? person.displayName,
                                           symbol: "video.fill", shortcutHint: nil, requiresConfirm: false))
            }
            if person.messagesURL != nil {
                actions.append(PanelAction(kind: .sendMessage, title: L10n.tr("Send Message"),
                                           subtitle: person.primaryPhone ?? person.primaryEmail ?? person.displayName,
                                           symbol: "message.fill", shortcutHint: nil, requiresConfirm: false))
            }
            actions.append(PanelAction(kind: .openContact, title: L10n.tr("Open in Contacts"),
                                       subtitle: person.displayName, symbol: "person.crop.circle",
                                       shortcutHint: "↩", requiresConfirm: false))
            return actions
        case let .calendarEvent(ev):
            var actions: [PanelAction] = []
            if let meeting = ev.meetingLink {
                actions.append(PanelAction(kind: .joinMeeting, title: L10n.fmt("Join %@", meeting.providerName),
                                           subtitle: meeting.url.absoluteString, symbol: "video.fill",
                                           shortcutHint: "↩", requiresConfirm: false))
                actions.append(PanelAction(kind: .copyMeetingLink, title: L10n.tr("Copy Meeting Link"),
                                           subtitle: meeting.url.absoluteString, symbol: "link",
                                           shortcutHint: "⌘C", requiresConfirm: false))
            }
            actions.append(PanelAction(kind: .openInCalendar, title: L10n.tr("Open in Calendar"),
                                       subtitle: ev.calendarTitle, symbol: "calendar",
                                       shortcutHint: ev.meetingLink == nil ? "↩" : nil, requiresConfirm: false))
            return actions
        case let .reminder(rem):
            return [
                PanelAction(kind: .toggleReminder,
                            title: rem.isCompleted ? L10n.tr("Mark Incomplete") : L10n.tr("Mark Complete"),
                            subtitle: rem.title,
                            symbol: rem.isCompleted ? "circle" : "checkmark.circle.fill",
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .openInReminders, title: L10n.tr("Open in Reminders"),
                            subtitle: rem.listTitle, symbol: "checklist",
                            shortcutHint: nil, requiresConfirm: false),
            ]
        case let .browserTab(tab):
            return [
                PanelAction(kind: .switchToTab, title: L10n.fmt("Switch to Tab in %@", tab.browser.displayName),
                            subtitle: tab.domain, symbol: tab.browser.symbolName,
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyURL, title: L10n.tr("Copy URL"),
                            subtitle: tab.url.absoluteString, symbol: "link",
                            shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .openURL, title: L10n.tr("Open in Default Browser"),
                            subtitle: tab.url.absoluteString, symbol: "arrow.up.forward.square",
                            shortcutHint: nil, requiresConfirm: false),
            ]
        case let .browserBookmark(bm):
            return [
                PanelAction(kind: .openURL, title: L10n.tr("Open Bookmark"),
                            subtitle: bm.url.absoluteString, symbol: "arrow.up.forward.square",
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyURL, title: L10n.tr("Copy URL"),
                            subtitle: bm.url.absoluteString, symbol: "link",
                            shortcutHint: "⌘C", requiresConfirm: false),
            ]
        default:
            return []
        }
    }
}
