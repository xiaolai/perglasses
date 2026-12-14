import AppKit

/// Memory-cached macOS system & installed application icon loader (`<1 ms` dictionary hit).
/// Provides authentic macOS app icons for every entry backed by a system or installed app,
/// returning `nil` cleanly so callers can fall back to an SF Symbol if an app is absent.
@MainActor
enum SystemAppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String?, fallbackAppPath: String? = nil) -> NSImage? {
        let key = (bundleID?.isEmpty == false ? bundleID! : nil) ?? fallbackAppPath ?? ""
        guard !key.isEmpty else { return nil }
        if let cached = cache[key] { return cached }

        var resolvedPath: String?
        if let bundleID, !bundleID.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolvedPath = url.path
        } else if let fallbackAppPath, FileManager.default.fileExists(atPath: fallbackAppPath) {
            resolvedPath = fallbackAppPath
        }

        guard let path = resolvedPath else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[key] = image
        return image
    }

    static var dictionary: NSImage? {
        icon(for: "com.apple.Dictionary", fallbackAppPath: "/System/Applications/Dictionary.app")
    }

    static var calculator: NSImage? {
        icon(for: "com.apple.calculator", fallbackAppPath: "/System/Applications/Calculator.app")
    }

    static var contacts: NSImage? {
        icon(for: "com.apple.AddressBook", fallbackAppPath: "/System/Applications/Contacts.app")
    }

    static var calendar: NSImage? {
        icon(for: "com.apple.iCal", fallbackAppPath: "/System/Applications/Calendar.app")
    }

    static var reminders: NSImage? {
        icon(for: "com.apple.reminders", fallbackAppPath: "/System/Applications/Reminders.app")
    }

    static var shortcuts: NSImage? {
        icon(for: "com.apple.shortcuts", fallbackAppPath: "/System/Applications/Shortcuts.app")
    }

    static var systemSettings: NSImage? {
        icon(for: "com.apple.systempreferences", fallbackAppPath: "/System/Applications/System Settings.app")
    }
}
