import Foundation

/// Pure-Swift locale-aware formatters shared across launcher, preview cards, and Settings UI.
/// Every formatter respects `Locale` (defaulting to `Locale.current`) for decimal separators,
/// grouping separators, units, byte sizes, dates, and relative timestamps.
public nonisolated enum LocaleFormatters {
    /// Formats a byte count using `ByteCountFormatter` respecting the active locale.
    public static func byteCount(
        _ bytes: Int64,
        countStyle: ByteCountFormatter.CountStyle = .file,
        allowedUnits: ByteCountFormatter.Units = .useAll
    ) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = countStyle
        formatter.allowedUnits = allowedUnits
        return formatter.string(fromByteCount: max(0, bytes))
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
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Formats a floating-point number with locale-appropriate decimal & grouping separators.
    public static func decimal(
        _ value: Double,
        minFractionDigits: Int = 0,
        maxFractionDigits: Int = 2,
        locale: Locale = .current
    ) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = minFractionDigits
        formatter.maximumFractionDigits = maxFractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.\(maxFractionDigits)f", value)
    }

    /// Formats a percentage (0…100) using `NumberFormatter` respecting `locale`.
    public static func percent(_ fraction: Double, locale: Locale = .current) -> String {
        let clamped = max(0, min(1, fraction))
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .percent
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: clamped)) ?? "\(Int((clamped * 100).rounded(.down)))%"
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

    /// Formats a relative timestamp (e.g. "2 min. ago", "2分钟前", "قبل دقيقتين") using `RelativeDateTimeFormatter`.
    public static func relativeDate(
        _ date: Date,
        relativeTo reference: Date = Date(),
        locale: Locale = .current,
        unitsStyle: RelativeDateTimeFormatter.UnitsStyle = .abbreviated
    ) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = unitsStyle
        return formatter.localizedString(for: date, relativeTo: reference)
    }

    /// Formats a rough duration using locale-aware `MeasurementFormatter` (seconds / minutes / hours).
    public static func roughDuration(_ seconds: Double, locale: Locale = .current) -> String {
        let clamped = max(0, seconds)
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitOptions = .providedUnit
        formatter.unitStyle = .short
        let numFmt = NumberFormatter()
        numFmt.locale = locale
        numFmt.numberStyle = .decimal
        if clamped < 90 {
            numFmt.maximumFractionDigits = 0
            formatter.numberFormatter = numFmt
            return formatter.string(from: Measurement(value: clamped.rounded(), unit: UnitDuration.seconds))
        } else if clamped < 5400 {
            numFmt.maximumFractionDigits = 0
            formatter.numberFormatter = numFmt
            return formatter.string(from: Measurement(value: (clamped / 60).rounded(), unit: UnitDuration.minutes))
        } else {
            numFmt.minimumFractionDigits = 1
            numFmt.maximumFractionDigits = 1
            formatter.numberFormatter = numFmt
            return formatter.string(from: Measurement(value: clamped / 3600, unit: UnitDuration.hours))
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
