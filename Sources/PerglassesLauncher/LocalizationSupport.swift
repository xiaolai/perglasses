import Foundation
import os

/// Thread-safe localization bridge allowing `PerglassesLauncher` models & formatters to resolve
/// translated UI strings from `PerglassesApp`'s active `Localizable.xcstrings` bundle at runtime,
/// while staying pure/identity in headless `swift test` runs.
public nonisolated enum LauncherL10n {
    private struct Handlers: @unchecked Sendable {
        var translate: @Sendable (String) -> String = { $0 }
        var locale: @Sendable () -> Locale = { .current }
    }

    private static let state = OSAllocatedUnfairLock(initialState: Handlers())

    public static func configure(
        translate: @escaping @Sendable (String) -> String,
        locale: @escaping @Sendable () -> Locale
    ) {
        state.withLock {
            $0.translate = translate
            $0.locale = locale
        }
    }

    public static func tr(_ key: String) -> String {
        let fn = state.withLock { $0.translate }
        return fn(key)
    }

    public static func fmt(_ key: String, _ args: any CVarArg...) -> String {
        let (fn, locFn) = state.withLock { ($0.translate, $0.locale) }
        return String(format: fn(key), locale: locFn(), arguments: args)
    }

    public static var activeLocale: Locale {
        let fn = state.withLock { $0.locale }
        return fn()
    }
}

/// Thread-safe cache of expensive ICU-backed `Foundation` formatters (`DateFormatter`, `NumberFormatter`,
/// `ISO8601DateFormatter`, `ByteCountFormatter`, `RelativeDateTimeFormatter`, `MeasurementFormatter`).
/// Eliminates per-call formatter allocations on keystrokes and list rendering.
public nonisolated enum CachedFormatters {
    private static let maxEntriesPerBucket = 64

    private struct Storage: @unchecked Sendable {
        var dateFormatters: [String: DateFormatter] = [:]
        var iso8601Formatters: [Bool: ISO8601DateFormatter] = [:]
        var numberFormatters: [String: NumberFormatter] = [:]
        var byteCountFormatters: [String: ByteCountFormatter] = [:]
        var relativeFormatters: [String: RelativeDateTimeFormatter] = [:]
        var measurementFormatters: [String: MeasurementFormatter] = [:]
    }

    private static let storage = OSAllocatedUnfairLock(initialState: Storage())

    public static func formatDate(
        _ date: Date,
        format: String,
        locale: Locale = Locale(identifier: "en_US_POSIX"),
        timeZone: TimeZone = .current,
        gregorian: Bool = true
    ) -> String {
        let key = "fmt|\(format)|\(locale.identifier)|\(timeZone.identifier)|\(gregorian)"
        return storage.withLock { s in
            if s.dateFormatters.count > maxEntriesPerBucket { s.dateFormatters.removeAll(keepingCapacity: true) }
            let f = s.dateFormatters[key] ?? {
                let df = DateFormatter()
                if gregorian { df.calendar = Calendar(identifier: .gregorian) }
                df.locale = locale
                df.timeZone = timeZone
                df.dateFormat = format
                s.dateFormatters[key] = df
                return df
            }()
            return f.string(from: date)
        }
    }

    public static func formatDate(
        _ date: Date,
        template: String,
        locale: Locale = LauncherL10n.activeLocale,
        timeZone: TimeZone = .current
    ) -> String {
        let key = "tpl|\(template)|\(locale.identifier)|\(timeZone.identifier)"
        return storage.withLock { s in
            if s.dateFormatters.count > maxEntriesPerBucket { s.dateFormatters.removeAll(keepingCapacity: true) }
            let f = s.dateFormatters[key] ?? {
                let df = DateFormatter()
                df.locale = locale
                df.timeZone = timeZone
                df.setLocalizedDateFormatFromTemplate(template)
                s.dateFormatters[key] = df
                return df
            }()
            return f.string(from: date)
        }
    }

    public static func formatDate(
        _ date: Date,
        dateStyle: DateFormatter.Style,
        timeStyle: DateFormatter.Style,
        locale: Locale = LauncherL10n.activeLocale,
        timeZone: TimeZone = .current
    ) -> String {
        let key = "sty|\(dateStyle.rawValue)|\(timeStyle.rawValue)|\(locale.identifier)|\(timeZone.identifier)"
        return storage.withLock { s in
            if s.dateFormatters.count > maxEntriesPerBucket { s.dateFormatters.removeAll(keepingCapacity: true) }
            let f = s.dateFormatters[key] ?? {
                let df = DateFormatter()
                df.locale = locale
                df.timeZone = timeZone
                df.dateStyle = dateStyle
                df.timeStyle = timeStyle
                s.dateFormatters[key] = df
                return df
            }()
            return f.string(from: date)
        }
    }

    public static func formatISO8601UTC(_ date: Date, includeMillis: Bool = false) -> String {
        storage.withLock { s in
            let f = s.iso8601Formatters[includeMillis] ?? {
                let iso = ISO8601DateFormatter()
                iso.timeZone = TimeZone(secondsFromGMT: 0)
                iso.formatOptions = includeMillis
                    ? [.withInternetDateTime, .withFractionalSeconds]
                    : [.withInternetDateTime]
                s.iso8601Formatters[includeMillis] = iso
                return iso
            }()
            return f.string(from: date)
        }
    }

    public static func formatNumber(
        _ number: NSNumber,
        style: NumberFormatter.Style = .decimal,
        minFractionDigits: Int = 0,
        maxFractionDigits: Int = 2,
        usesGroupingSeparator: Bool = true,
        locale: Locale = .current
    ) -> String? {
        let key = "\(style.rawValue)|\(minFractionDigits)|\(maxFractionDigits)|\(usesGroupingSeparator)|\(locale.identifier)"
        return storage.withLock { s in
            if s.numberFormatters.count > maxEntriesPerBucket { s.numberFormatters.removeAll(keepingCapacity: true) }
            let f = s.numberFormatters[key] ?? {
                let nf = NumberFormatter()
                nf.locale = locale
                nf.numberStyle = style
                nf.usesGroupingSeparator = usesGroupingSeparator
                nf.minimumFractionDigits = minFractionDigits
                nf.maximumFractionDigits = maxFractionDigits
                s.numberFormatters[key] = nf
                return nf
            }()
            return f.string(from: number)
        }
    }

    public static func formatByteCount(
        _ bytes: Int64,
        countStyle: ByteCountFormatter.CountStyle = .file,
        allowedUnits: ByteCountFormatter.Units = .useAll
    ) -> String {
        let key = "\(countStyle.rawValue)|\(allowedUnits.rawValue)"
        return storage.withLock { s in
            if s.byteCountFormatters.count > maxEntriesPerBucket { s.byteCountFormatters.removeAll(keepingCapacity: true) }
            let f = s.byteCountFormatters[key] ?? {
                let bcf = ByteCountFormatter()
                bcf.countStyle = countStyle
                bcf.allowedUnits = allowedUnits
                s.byteCountFormatters[key] = bcf
                return bcf
            }()
            return f.string(fromByteCount: max(0, bytes))
        }
    }

    public static func formatRelativeDate(
        _ date: Date,
        relativeTo reference: Date,
        locale: Locale,
        unitsStyle: RelativeDateTimeFormatter.UnitsStyle
    ) -> String {
        let key = "\(locale.identifier)|\(unitsStyle.rawValue)"
        return storage.withLock { s in
            if s.relativeFormatters.count > maxEntriesPerBucket { s.relativeFormatters.removeAll(keepingCapacity: true) }
            let f = s.relativeFormatters[key] ?? {
                let rdt = RelativeDateTimeFormatter()
                rdt.locale = locale
                rdt.unitsStyle = unitsStyle
                s.relativeFormatters[key] = rdt
                return rdt
            }()
            return f.localizedString(for: date, relativeTo: reference)
        }
    }

    public static func formatDuration(
        value: Double,
        unit: UnitDuration,
        minFractionDigits: Int,
        maxFractionDigits: Int,
        locale: Locale
    ) -> String {
        let key = "\(locale.identifier)|\(minFractionDigits)|\(maxFractionDigits)"
        return storage.withLock { s in
            if s.measurementFormatters.count > maxEntriesPerBucket { s.measurementFormatters.removeAll(keepingCapacity: true) }
            let f = s.measurementFormatters[key] ?? {
                let mf = MeasurementFormatter()
                mf.locale = locale
                mf.unitOptions = .providedUnit
                mf.unitStyle = .short
                let nf = NumberFormatter()
                nf.locale = locale
                nf.numberStyle = .decimal
                nf.minimumFractionDigits = minFractionDigits
                nf.maximumFractionDigits = maxFractionDigits
                mf.numberFormatter = nf
                s.measurementFormatters[key] = mf
                return mf
            }()
            return f.string(from: Measurement(value: value, unit: unit))
        }
    }
}

/// Pure-Swift locale-aware formatters shared across launcher, preview cards, and Settings UI.
/// Every formatter respects `Locale` (defaulting to `Locale.current`) for decimal separators,
/// grouping separators, units, byte sizes, dates, and relative timestamps.
public nonisolated enum LocaleFormatters {
    /// Formats a byte count using a cached `ByteCountFormatter` respecting the active locale.
    public static func byteCount(
        _ bytes: Int64,
        countStyle: ByteCountFormatter.CountStyle = .file,
        allowedUnits: ByteCountFormatter.Units = .useAll
    ) -> String {
        CachedFormatters.formatByteCount(bytes, countStyle: countStyle, allowedUnits: allowedUnits)
    }

    /// Formats a rough index size estimate (rounded cleanly to KB/MB/GB) respecting the active locale.
    public static func roughByteCount(_ bytes: Double) -> String {
        let clamped = max(0, bytes)
        let allowed: ByteCountFormatter.Units =
            clamped < 1_000_000 ? [.useKB]
            : clamped < 1_000_000_000 ? [.useMB]
            : [.useGB]
        let rounded = clamped < 10_000_000
            ? Int64(clamped)
            : Int64((clamped / 1_000_000).rounded() * 1_000_000)
        return byteCount(rounded, countStyle: .file, allowedUnits: allowed)
    }

    /// Formats an integer with locale-appropriate grouping separators.
    public static func integer(_ value: Int, locale: Locale = .current) -> String {
        CachedFormatters.formatNumber(
            NSNumber(value: value),
            style: .decimal,
            minFractionDigits: 0,
            maxFractionDigits: 0,
            usesGroupingSeparator: true,
            locale: locale
        ) ?? "\(value)"
    }

    /// Formats a floating-point number with locale-appropriate decimal & grouping separators.
    public static func decimal(
        _ value: Double,
        minFractionDigits: Int = 0,
        maxFractionDigits: Int = 2,
        locale: Locale = .current
    ) -> String {
        CachedFormatters.formatNumber(
            NSNumber(value: value),
            style: .decimal,
            minFractionDigits: minFractionDigits,
            maxFractionDigits: maxFractionDigits,
            usesGroupingSeparator: true,
            locale: locale
        ) ?? String(format: "%.\(maxFractionDigits)f", value)
    }

    /// Formats a percentage (0…100) using a cached `NumberFormatter` respecting `locale`.
    public static func percent(_ fraction: Double, locale: Locale = .current) -> String {
        let clamped = max(0, min(1, fraction))
        return CachedFormatters.formatNumber(
            NSNumber(value: clamped),
            style: .percent,
            minFractionDigits: 0,
            maxFractionDigits: 0,
            usesGroupingSeparator: true,
            locale: locale
        ) ?? "\(Int((clamped * 100).rounded(.down)))%"
    }

    /// Formats a date using `Date.FormatStyle` with abbreviated date and omitted time.
    public static func abbreviatedDate(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
    }

    /// Formats a time of day using `Date.FormatStyle` with shortened time.
    public static func shortTime(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    /// Formats a date and time using `Date.FormatStyle`.
    public static func abbreviatedDateTime(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    /// Formats a relative timestamp (e.g. "2 min. ago", "2分钟前", "قبل دقيقتين") using a cached `RelativeDateTimeFormatter`.
    public static func relativeDate(
        _ date: Date,
        relativeTo reference: Date = Date(),
        locale: Locale = .current,
        unitsStyle: RelativeDateTimeFormatter.UnitsStyle = .abbreviated
    ) -> String {
        CachedFormatters.formatRelativeDate(date, relativeTo: reference, locale: locale, unitsStyle: unitsStyle)
    }

    /// Formats a rough duration using a cached locale-aware `MeasurementFormatter` (seconds / minutes / hours).
    public static func roughDuration(_ seconds: Double, locale: Locale = .current) -> String {
        let clamped = max(0, seconds)
        if clamped < 90 {
            return CachedFormatters.formatDuration(
                value: clamped.rounded(),
                unit: .seconds,
                minFractionDigits: 0,
                maxFractionDigits: 0,
                locale: locale
            )
        } else if clamped < 5400 {
            return CachedFormatters.formatDuration(
                value: (clamped / 60).rounded(),
                unit: .minutes,
                minFractionDigits: 0,
                maxFractionDigits: 0,
                locale: locale
            )
        } else {
            return CachedFormatters.formatDuration(
                value: clamped / 3600,
                unit: .hours,
                minFractionDigits: 1,
                maxFractionDigits: 1,
                locale: locale
            )
        }
    }

    /// Formats a converter numeric output using `locale` while preserving clean raw values separately.
    public static func converterValue(_ value: Double, unitSymbol: String? = nil, locale: Locale = .current) -> String {
        let absVal = abs(value)
        let maxFrac: Int = absVal >= 1000 ? 2 : (absVal >= 1 ? 4 : 6)
        let formatted = decimal(value, minFractionDigits: 0, maxFractionDigits: maxFrac, locale: locale)
        guard let unitSymbol, !unitSymbol.isEmpty else { return formatted }
        return "\(formatted) \(unitSymbol)"
    }
}

/// Bidirectional / RTL layout and text-isolation helpers for Arabic, Hebrew, Persian, and Urdu locales.
public nonisolated enum RTLTextSupport {
    /// Canonical tier-1 UI locales bundled in Perglasses's `Localizable.xcstrings`.
    public static let tier1Locales: [String] = [
        "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es", "ar",
    ]

    /// Right-to-left ISO 639 language codes.
    public static let rtlLanguageCodes: Set<String> = ["ar", "he", "iw", "fa", "ur", "ps", "sd", "yi"]

    /// Unicode Left-to-Right Isolate (`U+2066`) and Pop Directional Isolate (`U+2069`).
    public static let lri = "\u{2066}"
    public static let pdi = "\u{2069}"

    /// Returns `true` when `locale` uses right-to-left interface direction.
    public static func isRightToLeft(_ locale: Locale = .current) -> Bool {
        if let lang = locale.language.languageCode?.identifier.lowercased(),
           rtlLanguageCodes.contains(lang) {
            return true
        }
        let id = locale.identifier.lowercased()
        let prefix = id.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? id
        return rtlLanguageCodes.contains(prefix)
    }

    /// Wraps technical content (POSIX paths, URLs, shortcut strings, versions, equations) in Unicode LRI…PDI
    /// so embedding it inside RTL prose never reorders slashes, colons, or modifier glyphs.
    public static func isolateLTR(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if text.hasPrefix(lri), text.hasSuffix(pdi) { return text }
        return "\(lri)\(text)\(pdi)"
    }

    /// Returns `true` if `text` contains any Arabic or Hebrew script scalar.
    public static func containsRTLScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFEFC).contains(scalar.value)
        }
    }

    /// Heuristic determining whether a technical string (path, URL, shortcut, bundle ID, version) must be pinned LTR.
    public static func shouldPinLTR(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") { return true }
        if trimmed.contains("://") || trimmed.hasPrefix("mailto:") || trimmed.hasPrefix("dict://") { return true }
        if trimmed.contains("⌘") || trimmed.contains("⌥") || trimmed.contains("⌃") || trimmed.contains("⇧") {
            return true
        }
        return false
    }
}

/// Format-specifier extractor used to verify translation parity across `Localizable.xcstrings`.
public nonisolated enum LocalizationCatalogValidator {
    /// Extracts ordered printf-style format specifiers (`%@`, `%lld`, `%d`, `%f`, `%.1f`, `%1$@`, etc.),
    /// ignoring escaped `%%`.
    public static func formatSpecifiers(in string: String) -> [String] {
        var specs: [String] = []
        let chars = Array(string)
        var i = 0
        while i < chars.count {
            if chars[i] == "%" {
                if i + 1 < chars.count, chars[i + 1] == "%" {
                    i += 2
                    continue
                }
                var j = i + 1
                var spec = "%"
                // Optional positional index e.g. 1$
                var digits = ""
                var k = j
                while k < chars.count, chars[k].isASCII, chars[k].isNumber {
                    digits.append(chars[k])
                    k += 1
                }
                if !digits.isEmpty, k < chars.count, chars[k] == "$" {
                    // Normalize positional specifiers by tracking type separately in canonical comparison
                    j = k + 1
                }
                // Flags
                while j < chars.count, "+- #0".contains(chars[j]) {
                    spec.append(chars[j])
                    j += 1
                }
                // Width & precision
                while j < chars.count, (chars[j].isASCII && chars[j].isNumber) || chars[j] == "." {
                    spec.append(chars[j])
                    j += 1
                }
                // Length modifiers (l, ll, h, hh, z, j, t)
                while j < chars.count, "lhjzt".contains(chars[j]) {
                    spec.append(chars[j])
                    j += 1
                }
                // Conversion specifier
                if j < chars.count, "@diuoxXfFeEgGaAcsp".contains(chars[j]) {
                    spec.append(chars[j])
                    specs.append(spec)
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return specs
    }

    /// Canonical multiset of format specifiers (order-independent when translators use positional `%2$@ %1$@`).
    public static func canonicalSpecifierSignature(in string: String) -> [String] {
        formatSpecifiers(in: string).sorted()
    }
}
