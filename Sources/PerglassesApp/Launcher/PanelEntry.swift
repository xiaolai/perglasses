import AppKit
import PerglassesCore
import PerglassesLauncher
import Foundation

/// Fixed native Swift system commands for human launcher use only (NEVER callable by MCP).
enum SystemCommandKind: String, CaseIterable, Identifiable, Sendable {
    case lockScreen
    case sleep
    case toggleDarkMode
    case emptyTrash
    case trashDownloads
    case openInTerminal
    case characterViewer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lockScreen: "Lock Screen"
        case .sleep: "Sleep Mac"
        case .toggleDarkMode: "Toggle Dark Mode"
        case .emptyTrash: "Empty Trash"
        case .trashDownloads: "Move Downloads to Trash"
        case .openInTerminal: "Open in Terminal"
        case .characterViewer: "Emoji & Symbols Viewer"
        }
    }

    var subtitle: String {
        switch self {
        case .lockScreen: "Lock this Mac immediately"
        case .sleep: "Put this Mac to sleep"
        case .toggleDarkMode: "Switch between Light and Dark appearance"
        case .emptyTrash: "Permanently delete items in Trash (requires confirmation)"
        case .trashDownloads: "Move files in ~/Downloads to Trash"
        case .openInTerminal: "Open a new Terminal window"
        case .characterViewer: "Open macOS Character Viewer"
        }
    }

    var symbol: String {
        switch self {
        case .lockScreen: "lock.fill"
        case .sleep: "moon.zzz.fill"
        case .toggleDarkMode: "circle.lefthalf.filled"
        case .emptyTrash: "trash.fill"
        case .trashDownloads: "arrow.down.circle"
        case .openInTerminal: "terminal.fill"
        case .characterViewer: "face.smiling"
        }
    }

    var keywords: [String] {
        switch self {
        case .lockScreen: ["lock", "screen", "suoping"]
        case .sleep: ["sleep", "suspend"]
        case .toggleDarkMode: ["dark", "light", "appearance", "theme", "mode"]
        case .emptyTrash: ["empty", "trash", "bin", "delete"]
        case .trashDownloads: ["downloads", "clean", "trash"]
        case .openInTerminal: ["terminal", "shell", "cli"]
        case .characterViewer: ["emoji", "character", "symbols", "viewer"]
        }
    }

    var requiresDoubleConfirm: Bool {
        self == .emptyTrash || self == .trashDownloads
    }
}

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

/// An action inside the `⌘K` Action Palette for a selected file, folder, or app.
struct PanelAction: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case open
        case reveal
        case copyPath
        case copyFile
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
    case command(SystemCommandKind)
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
        case let .command(cmd): return "cmd:\(cmd.rawValue)"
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
        case .calculation: "Calculator"
        case .conversion: "Converter"
        case let .app(item, _): item.isSystemSetting ? "System Settings" : "Applications"
        case .menuCommand: "Menu Commands"
        case .shortcut: "Shortcuts"
        case .allSnippets: "Clipboard & Snippets"
        case .clipboard: "Clipboard History"
        case .snippet: "Snippets"
        case .recipe: "Reflex Recipes"
        case .symbol: "Symbols & IPA"
        case .action: "Actions"
        case .windowAction: "Window Management"
        case .command: "Commands"
        case .webSearch: "Web Search"
        case .dictionary: "Dictionary"
        case .contact: "Contacts"
        case .calendarEvent: "Calendar"
        case .reminder, .createReminder: "Reminders"
        case .browserTab: "Open Tabs"
        case .browserBookmark: "Bookmarks"
        case .path: "Path"
        case .textTransform: "Transform"
        case .scriptResult: "Scripts"
        case let .file(row): ResultGroupKind(row.kind).title
        }
    }

    var title: String {
        switch self {
        case let .app(item, _): item.name
        case let .menuCommand(cmd): cmd.title
        case let .shortcut(match): match.item.name
        case let .calculation(res): res.formattedValue
        case let .conversion(res): res.formattedValue
        case .allSnippets: "All Snippets"
        case let .clipboard(item): item.previewTitle
        case let .snippet(item): item.name
        case let .recipe(item, _, _): item.name
        case let .symbol(item): "\(item.glyph)  \(item.name)"
        case let .action(item, arg): arg.isEmpty ? item.title : "\(item.title): \(arg)"
        case let .windowAction(act): act.title
        case let .command(cmd): cmd.title
        case let .webSearch(match):
            match.isDirectURL
                ? "Open \(match.argument)"
                : (match.template.isGoogleAIMode
                   ? "Ask \(match.template.name): “\(match.argument)”"
                   : "Search \(match.template.name) for “\(match.argument)”")
        case let .dictionary(entry): entry.headword
        case let .contact(person): person.displayName
        case let .calendarEvent(ev): ev.title
        case let .reminder(rem): rem.title
        case let .createReminder(cmd): "Add Reminder: “\(cmd.title)”"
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
            if item.isSystemSetting { return "System Settings" }
            return running ? "Application · Running" : "Application"
        case let .menuCommand(cmd):
            return cmd.rowSubtitle
        case let .shortcut(match):
            var parts: [String] = []
            if let folder = match.item.folder, !folder.isEmpty {
                parts.append(folder)
            } else {
                parts.append("Apple Shortcut")
            }
            if !match.argument.isEmpty {
                parts.append("Input: \(match.argument)")
            }
            return parts.joined(separator: " · ")
        case let .calculation(res): return res.expression
        case let .conversion(res): return res.subtitle
        case let .allSnippets(count):
            return count == 1 ? "Browse 1 saved snippet ↩" : "Browse \(count) saved snippets ↩"
        case let .clipboard(item):
            let app = item.sourceApp ?? "Clipboard"
            let date = Date(timeIntervalSince1970: item.createdAt)
            return "\(app) · \(date.formatted(date: .omitted, time: .shortened))"
        case let .snippet(item):
            let base = item.keyword.isEmpty ? item.category : "\(item.keyword) · \(item.category)"
            if let hk = item.hotkey, let combo = KeyCombo(hk) {
                return "\(base) · \(combo.display)"
            }
            return base
        case let .recipe(item, arg, _):
            var parts = ["Workflow", "\(item.steps.count) step\(item.steps.count == 1 ? "" : "s")"]
            if !arg.isEmpty { parts.append("Input: \(arg)") }
            if let kw = item.keyword, !kw.isEmpty { parts.append(kw) }
            if let hk = item.hotkey, let combo = KeyCombo(hk) { parts.append(combo.display) }
            return parts.joined(separator: " · ")
        case let .symbol(item): return "\(item.category) · \(item.keywords.prefix(3).joined(separator: ", "))"
        case let .action(item, _):
            var parts = [item.action.title]
            if let kw = item.keyword, !kw.isEmpty { parts.append(kw) }
            if let hk = item.hotkey, let combo = KeyCombo(hk) { parts.append(combo.display) }
            return parts.joined(separator: " · ")
        case let .windowAction(act): return "Window · \(act.title)"
        case let .command(cmd): return cmd.subtitle
        case let .webSearch(match):
            let host = match.url.host ?? match.url.absoluteString
            if match.isDirectURL { return "Open URL · \(match.url.absoluteString)" }
            if match.isFallback {
                if match.template.isGoogleAIMode { return "\(host) · ⌥↩" }
                if match.template.id == "google" || match.template.keyword.lowercased() == "g" {
                    return "\(host) · ⌃↩"
                }
            }
            return host
        case let .dictionary(entry): return entry.summary
        case let .contact(person): return person.primarySubtitle
        case let .calendarEvent(ev): return ev.rowSubtitle()
        case let .reminder(rem): return rem.rowSubtitle()
        case let .createReminder(cmd):
            if let due = cmd.dueDate {
                return "Create reminder · Due \(due.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Create reminder in default Reminders list"
        case let .browserTab(tab): return tab.rowSubtitle
        case let .browserBookmark(bm): return bm.rowSubtitle
        case let .path(entry):
            let parent = entry.url.deletingLastPathComponent().lastPathComponent
            return parent.isEmpty || parent == "/" ? "Macintosh HD" : parent
        case let .textTransform(res): return res.title
        case let .scriptResult(entry): return "Workflow · \(entry.manifest.keyword)"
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
        case let .command(cmd): cmd.symbol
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
            if let qk = match.matchedQuickKey { return "Quick Key: \(qk)" }
            return nil
        case let .recipe(_, _, quickKey):
            if let qk = quickKey, !qk.isEmpty { return "Quick Key: \(qk)" }
            return nil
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
        case let .app(item, _): item.isSystemSetting ? nil : item.url
        case let .path(entry): entry.url
        case let .file(row): row.url
        case let .clipboard(item): item.filePaths.first.map { URL(fileURLWithPath: $0) }
        default: nil
        }
    }

    var resultRow: ResultRow? {
        if case let .file(row) = self { return row }
        return nil
    }

    /// Context actions shown when pressing `⌘K`.
    var paletteActions: [PanelAction] {
        switch self {
        case let .app(item, isRunning):
            var actions = [
                PanelAction(kind: .open, title: "Open \(item.name)", subtitle: "Launch or bring to front",
                            symbol: "arrow.up.forward.app", shortcutHint: "↩", requiresConfirm: false),
            ]
            if !item.isSystemSetting {
                actions.append(PanelAction(kind: .reveal, title: "Show in Finder", subtitle: tildePath(item.url.path),
                                           symbol: "folder", shortcutHint: "⌘↩", requiresConfirm: false))
                actions.append(PanelAction(kind: .copyPath, title: "Copy Path", subtitle: item.url.path,
                                           symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false))
            }
            if isRunning {
                actions.append(PanelAction(kind: .quitApp, title: "Quit \(item.name)", subtitle: "Terminate running application",
                                           symbol: "power", shortcutHint: "⌘Q", requiresConfirm: false))
            }
            return actions
        case let .file(row):
            return [
                PanelAction(kind: .open, title: row.openTitle, subtitle: row.name,
                            symbol: "arrow.up.forward.square", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .reveal, title: "Show in Finder", subtitle: row.folder,
                            symbol: "folder", shortcutHint: "⌘↩", requiresConfirm: false),
                PanelAction(kind: .copyFile, title: "Copy File", subtitle: "Copy file reference to clipboard",
                            symbol: "doc.on.clipboard", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .copyPath, title: "Copy Path", subtitle: row.url.path,
                            symbol: "link", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .openInTerminal, title: "Open Folder in Terminal", subtitle: row.folder,
                            symbol: "terminal", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .quickLook, title: "Quick Look", subtitle: "Preview without opening",
                            symbol: "eye", shortcutHint: "␣", requiresConfirm: false),
                PanelAction(kind: .moveToTrash, title: "Move to Trash", subtitle: "Requires confirmation",
                            symbol: "trash", shortcutHint: nil, requiresConfirm: true),
            ]
        case let .path(entry):
            return [
                PanelAction(kind: .open, title: "Open \(entry.name)", subtitle: tildePath(entry.url.path),
                            symbol: "arrow.up.forward.square", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .reveal, title: "Show in Finder", subtitle: tildePath(entry.url.deletingLastPathComponent().path),
                            symbol: "folder", shortcutHint: "⌘↩", requiresConfirm: false),
                PanelAction(kind: .copyPath, title: "Copy Path", subtitle: entry.url.path,
                            symbol: "link", shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .openInTerminal, title: "Open in Terminal", subtitle: tildePath(entry.url.path),
                            symbol: "terminal", shortcutHint: nil, requiresConfirm: false),
                PanelAction(kind: .moveToTrash, title: "Move to Trash", subtitle: "Requires confirmation",
                            symbol: "trash", shortcutHint: nil, requiresConfirm: true),
            ]
        case let .dictionary(entry):
            let dictURL = entry.dictionaryAppURL ?? NativeDictionary.dictionaryAppURL(for: entry.word)
            return [
                PanelAction(kind: .openInDictionary, title: "Open in Dictionary.app",
                            subtitle: dictURL?.absoluteString ?? "dict://\(entry.word)",
                            symbol: "book.closed.fill", shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyDefinition, title: "Copy Definition",
                            subtitle: entry.summary,
                            symbol: "doc.on.doc", shortcutHint: "⌘C", requiresConfirm: false),
            ]
        case let .contact(person):
            var actions: [PanelAction] = []
            if let email = person.primaryEmail {
                actions.append(PanelAction(kind: .copyContactEmail, title: "Copy Email",
                                           subtitle: email, symbol: "doc.on.doc",
                                           shortcutHint: "⌘C", requiresConfirm: false))
                actions.append(PanelAction(kind: .composeMail, title: "Compose Mail",
                                           subtitle: "mailto:\(email)", symbol: "envelope.fill",
                                           shortcutHint: nil, requiresConfirm: false))
            }
            if let phone = person.primaryPhone {
                actions.append(PanelAction(kind: .copyContactPhone, title: "Copy Phone",
                                           subtitle: phone, symbol: "phone.fill",
                                           shortcutHint: nil, requiresConfirm: false))
            }
            if person.faceTimeURL != nil {
                actions.append(PanelAction(kind: .startFaceTime, title: "FaceTime",
                                           subtitle: person.primaryPhone ?? person.primaryEmail ?? person.displayName,
                                           symbol: "video.fill", shortcutHint: nil, requiresConfirm: false))
            }
            if person.messagesURL != nil {
                actions.append(PanelAction(kind: .sendMessage, title: "Send Message",
                                           subtitle: person.primaryPhone ?? person.primaryEmail ?? person.displayName,
                                           symbol: "message.fill", shortcutHint: nil, requiresConfirm: false))
            }
            actions.append(PanelAction(kind: .openContact, title: "Open in Contacts",
                                       subtitle: person.displayName, symbol: "person.crop.circle",
                                       shortcutHint: "↩", requiresConfirm: false))
            return actions
        case let .calendarEvent(ev):
            var actions: [PanelAction] = []
            if let meeting = ev.meetingLink {
                actions.append(PanelAction(kind: .joinMeeting, title: "Join \(meeting.providerName)",
                                           subtitle: meeting.url.absoluteString, symbol: "video.fill",
                                           shortcutHint: "↩", requiresConfirm: false))
                actions.append(PanelAction(kind: .copyMeetingLink, title: "Copy Meeting Link",
                                           subtitle: meeting.url.absoluteString, symbol: "link",
                                           shortcutHint: "⌘C", requiresConfirm: false))
            }
            actions.append(PanelAction(kind: .openInCalendar, title: "Open in Calendar",
                                       subtitle: ev.calendarTitle, symbol: "calendar",
                                       shortcutHint: ev.meetingLink == nil ? "↩" : nil, requiresConfirm: false))
            return actions
        case let .reminder(rem):
            return [
                PanelAction(kind: .toggleReminder,
                            title: rem.isCompleted ? "Mark Incomplete" : "Mark Complete",
                            subtitle: rem.title,
                            symbol: rem.isCompleted ? "circle" : "checkmark.circle.fill",
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .openInReminders, title: "Open in Reminders",
                            subtitle: rem.listTitle, symbol: "checklist",
                            shortcutHint: nil, requiresConfirm: false),
            ]
        case let .browserTab(tab):
            return [
                PanelAction(kind: .switchToTab, title: "Switch to Tab in \(tab.browser.displayName)",
                            subtitle: tab.domain, symbol: tab.browser.symbolName,
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyURL, title: "Copy URL",
                            subtitle: tab.url.absoluteString, symbol: "link",
                            shortcutHint: "⌘C", requiresConfirm: false),
                PanelAction(kind: .openURL, title: "Open in Default Browser",
                            subtitle: tab.url.absoluteString, symbol: "arrow.up.forward.square",
                            shortcutHint: nil, requiresConfirm: false),
            ]
        case let .browserBookmark(bm):
            return [
                PanelAction(kind: .openURL, title: "Open Bookmark",
                            subtitle: bm.url.absoluteString, symbol: "arrow.up.forward.square",
                            shortcutHint: "↩", requiresConfirm: false),
                PanelAction(kind: .copyURL, title: "Copy URL",
                            subtitle: bm.url.absoluteString, symbol: "link",
                            shortcutHint: "⌘C", requiresConfirm: false),
            ]
        default:
            return []
        }
    }
}
