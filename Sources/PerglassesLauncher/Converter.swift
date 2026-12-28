import Foundation

/// Category of an instant Spotlight-style conversion.
public enum ConversionCategory: String, Equatable, Sendable, CaseIterable {
    case unit
    case currency
    case timezone
    case date
    case unixEpoch

    public var categoryLabel: String {
        switch self {
        case .unit: LauncherL10n.tr("Unit Conversion")
        case .currency: LauncherL10n.tr("Currency")
        case .timezone: LauncherL10n.tr("World Clock")
        case .date: LauncherL10n.tr("Date Math")
        case .unixEpoch: LauncherL10n.tr("Unix Timestamp")
        }
    }

    public var symbolName: String {
        switch self {
        case .unit: "arrow.left.arrow.right"
        case .currency: "banknote.fill"
        case .timezone: "clock.fill"
        case .date: "calendar"
        case .unixEpoch: "clock.arrow.circlepath"
        }
    }
}

/// Secondary label/value row rendered in the right-hand conversion hero card.
public struct ConversionDetail: Equatable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Pure-Swift deterministic conversion result for units, currencies, timezones, dates, and Unix epochs.
public struct ConversionResult: Equatable, Sendable {
    public let category: ConversionCategory
    public let inputExpression: String
    public let formattedValue: String
    public let rawValue: String
    public let subtitle: String
    public let rateOrMetaNote: String?
    public let details: [ConversionDetail]

    public init(
        category: ConversionCategory,
        inputExpression: String,
        formattedValue: String,
        rawValue: String,
        subtitle: String,
        rateOrMetaNote: String? = nil,
        details: [ConversionDetail] = []
    ) {
        self.category = category
        self.inputExpression = inputExpression
        self.formattedValue = formattedValue
        self.rawValue = rawValue
        self.subtitle = subtitle
        self.rateOrMetaNote = rateOrMetaNote
        self.details = details
    }
}

/// Immutable snapshot of USD-based currency exchange rates.
public struct CurrencyRateSnapshot: Codable, Equatable, Sendable {
    /// Units of currency per 1.0 USD (e.g. `"CNY": 7.24`, `"EUR": 0.92`, `"USD": 1.0`).
    public let ratesPerUSD: [String: Double]
    /// ISO date string (`YYYY-MM-DD`) of the rate table.
    public let dateString: String
    /// Unix timestamp when this snapshot was fetched over the network, or `nil` for bundled offline rates.
    public let fetchedAt: TimeInterval?
    /// `true` when loaded from a live daily refresh cache; `false` for bundled offline reference rates.
    public let isLive: Bool

    public init(ratesPerUSD: [String: Double], dateString: String, fetchedAt: TimeInterval?, isLive: Bool) {
        self.ratesPerUSD = ratesPerUSD
        self.dateString = dateString
        self.fetchedAt = fetchedAt
        self.isLive = isLive
    }

    public var attributionText: String {
        isLive ? LauncherL10n.fmt("Rates as of %@", dateString) : LauncherL10n.tr("Offline reference rate")
    }
}

/// Thread-safe currency rate cache backed by bundled offline rates plus optional lazy 24h background refresh.
///
/// `snapshot` reads are strictly in-memory (<1 microsecond) and NEVER trigger network I/O on keystrokes.
public final class CurrencyRateStore: @unchecked Sendable {
    public static let refreshIntervalSeconds: TimeInterval = 24 * 60 * 60
    public static let bundledReferenceDate = "2026-12-01"

    /// Bundled offline USD-based reference rates covering 35+ world currencies + major crypto.
    public static let bundledRatesPerUSD: [String: Double] = [
        "USD": 1.0,
        "CNY": 7.24,
        "EUR": 0.92,
        "GBP": 0.79,
        "JPY": 152.0,
        "KRW": 1380.0,
        "HKD": 7.78,
        "TWD": 32.3,
        "SGD": 1.34,
        "AUD": 1.54,
        "CAD": 1.39,
        "CHF": 0.88,
        "INR": 84.4,
        "THB": 34.5,
        "VND": 25350.0,
        "RUB": 98.0,
        "BRL": 5.80,
        "MXN": 20.1,
        "SEK": 10.75,
        "NOK": 11.05,
        "DKK": 6.86,
        "PLN": 4.02,
        "TRY": 34.6,
        "AED": 3.6725,
        "SAR": 3.75,
        "ILS": 3.72,
        "IDR": 15850.0,
        "MYR": 4.42,
        "PHP": 58.6,
        "NZD": 1.68,
        "ZAR": 18.1,
        "CZK": 23.4,
        "HUF": 378.0,
        "RON": 4.58,
        "BGN": 1.80,
        "ISK": 138.0,
        "BTC": 0.0000105,
        "ETH": 0.00031,
    ]

    public static let bundledSnapshot = CurrencyRateSnapshot(
        ratesPerUSD: bundledRatesPerUSD,
        dateString: bundledReferenceDate,
        fetchedAt: nil,
        isLive: false
    )

    /// Ordered major currencies suitable for Settings pickers.
    public static let pickerCurrencies: [String] = [
        "USD", "CNY", "EUR", "GBP", "JPY", "HKD", "TWD", "SGD", "KRW",
        "AUD", "CAD", "CHF", "INR", "THB", "MYR", "NZD", "SEK", "NOK",
        "DKK", "PLN", "BRL", "MXN", "AED", "SAR", "ILS", "TRY", "IDR",
        "PHP", "VND", "RUB",
    ]

    private let lock = NSLock()
    private let cacheURL: URL?
    private var _snapshot: CurrencyRateSnapshot
    private var isRefreshing = false

    public init(cacheURL: URL? = nil, initialSnapshot: CurrencyRateSnapshot? = nil) {
        self.cacheURL = cacheURL
        if let initialSnapshot {
            self._snapshot = initialSnapshot
        } else if let cacheURL, let loaded = Self.loadCache(from: cacheURL) {
            self._snapshot = loaded
        } else {
            self._snapshot = Self.bundledSnapshot
        }
    }

    public var snapshot: CurrencyRateSnapshot {
        lock.withLock { _snapshot }
    }

    /// Updates in-memory rates and writes to disk cache when configured.
    public func update(ratesPerUSD: [String: Double], dateString: String, fetchedAt: TimeInterval = Date().timeIntervalSince1970) {
        var merged = Self.bundledRatesPerUSD
        for (code, value) in ratesPerUSD where value.isFinite && value > 0 {
            merged[code.uppercased()] = value
        }
        merged["USD"] = 1.0
        let next = CurrencyRateSnapshot(
            ratesPerUSD: merged,
            dateString: dateString,
            fetchedAt: fetchedAt,
            isLive: true
        )
        lock.withLock { _snapshot = next }
        if let cacheURL {
            Self.saveCache(next, to: cacheURL)
        }
    }

    /// Lazily refreshes FX rates in the background at most once per 24 hours.
    /// Never blocks the caller or runs on keystrokes.
    public func refreshIfNeeded(enabled: Bool, now: Date = Date()) {
        guard enabled else { return }
        let shouldStart: Bool = lock.withLock {
            if isRefreshing { return false }
            if let fetchedAt = _snapshot.fetchedAt,
               now.timeIntervalSince1970 - fetchedAt < Self.refreshIntervalSeconds {
                return false
            }
            isRefreshing = true
            return true
        }
        guard shouldStart else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock { self.isRefreshing = false }
            }
            if let fetched = await Self.fetchFrankfurterRates() {
                self.update(ratesPerUSD: fetched.rates, dateString: fetched.date, fetchedAt: now.timeIntervalSince1970)
            }
        }
    }

    /// Parses Frankfurter API JSON (`{"base":"USD","date":"YYYY-MM-DD","rates":{"EUR":0.92,...}}`).
    public static func parseFrankfurterJSON(_ data: Data) -> (date: String, rates: [String: Double])? {
        struct Payload: Decodable {
            let date: String
            let rates: [String: Double]
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              !payload.date.isEmpty,
              !payload.rates.isEmpty else {
            return nil
        }
        return (payload.date, payload.rates)
    }

    private static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private static func fetchFrankfurterRates() async -> (date: String, rates: [String: Double])? {
        guard let url = URL(string: "https://api.frankfurter.dev/v1/latest?base=USD") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Perglasses/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await ephemeralSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return parseFrankfurterJSON(data)
    }

    private static func loadCache(from url: URL) -> CurrencyRateSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CurrencyRateSnapshot.self, from: data),
              !decoded.ratesPerUSD.isEmpty else {
            return nil
        }
        var merged = bundledRatesPerUSD
        for (k, v) in decoded.ratesPerUSD where v.isFinite && v > 0 {
            merged[k.uppercased()] = v
        }
        merged["USD"] = 1.0
        return CurrencyRateSnapshot(
            ratesPerUSD: merged,
            dateString: decoded.dateString,
            fetchedAt: decoded.fetchedAt,
            isLive: decoded.isLive
        )
    }

    private static func saveCache(_ snapshot: CurrencyRateSnapshot, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Pure-Swift sub-millisecond inline converter for units, currencies, world timezones, date math, and Unix epochs.
public nonisolated enum Converter {

    /// Resolves the default target currency from a preference string or `Locale.current`.
    public static func resolvedDefaultCurrency(_ preferred: String?) -> String {
        if let preferred {
            let up = preferred.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if CurrencyRateStore.bundledRatesPerUSD[up] != nil {
                return up
            }
        }
        if let localeCode = Locale.current.currency?.identifier.uppercased(),
           CurrencyRateStore.bundledRatesPerUSD[localeCode] != nil {
            return localeCode
        }
        return "USD"
    }

    /// Evaluates a user query synchronously in <1ms with zero network I/O.
    public static func evaluate(
        _ raw: String,
        now: Date = Date(),
        localTimeZone: TimeZone = .current,
        defaultCurrency: String = "USD",
        rateStore: CurrencyRateStore? = nil
    ) -> ConversionResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 160 else { return nil }

        let snapshot = rateStore?.snapshot ?? CurrencyRateStore.bundledSnapshot
        let fallbackCurrency = resolvedDefaultCurrency(defaultCurrency)

        // 1. Unix Epoch (explicit `epoch ...` / `unix now` or bare 10-/13-digit epoch)
        if let epoch = evaluateUnixEpoch(trimmed, now: now, localTimeZone: localTimeZone) {
            return epoch
        }

        // 2. Date Math (`days until ...`, `100 days from now`, `today + 45 days`, `week number`)
        if let dateRes = evaluateDateMath(trimmed, now: now, localTimeZone: localTimeZone) {
            return dateRes
        }

        // 3. Timezone & World Clock (`3pm pst in beijing`, `time in tokyo`, `beijing time`, `北京时间`)
        if let tzRes = evaluateTimezone(trimmed, now: now, localTimeZone: localTimeZone) {
            return tzRes
        }

        // 4. Currency (`100 usd to cny`, `$50 in jpy`, `100 usd * 1.08 to cny`, `$50`)
        if let fxRes = evaluateCurrency(trimmed, defaultCurrency: fallbackCurrency, snapshot: snapshot) {
            return fxRes
        }

        // 5. Physical & Digital Units (`72f to c`, `100 km in mi`, `2.5 gb to mb`, `72f`, `100km`, `50 公斤 转 磅`)
        if let unitRes = evaluateUnit(trimmed) {
            return unitRes
        }

        return nil
    }

    // MARK: - 1. Unix Epoch Converter

    private static func evaluateUnixEpoch(_ input: String, now: Date, localTimeZone: TimeZone) -> ConversionResult? {
        let lower = input.lowercased()

        // Current Unix timestamp queries
        if lower == "unix now" || lower == "now unix" || lower == "epoch now" || lower == "now epoch"
            || lower == "current epoch" || lower == "current unix" || lower == "timestamp now"
            || lower == "now timestamp" || lower == "unix timestamp" || lower == "unix time"
            || lower == "当前时间戳" || lower == "时间戳" {
            let secs = Int64(now.timeIntervalSince1970)
            let millis = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
            let utcISO = formatISO8601UTC(now)
            let localStr = formatFullDateTime(now, timeZone: localTimeZone)
            return ConversionResult(
                category: .unixEpoch,
                inputExpression: "Current Unix Epoch",
                formattedValue: "\(secs)",
                rawValue: "\(secs)",
                subtitle: "Unix seconds · \(utcISO)",
                rateOrMetaNote: "UTC \(utcISO)",
                details: [
                    ConversionDetail(label: LauncherL10n.tr("Seconds"), value: "\(secs)"),
                    ConversionDetail(label: LauncherL10n.tr("Milliseconds"), value: "\(millis)"),
                    ConversionDetail(label: LauncherL10n.tr("UTC (ISO-8601)"), value: utcISO),
                    ConversionDetail(label: LauncherL10n.fmt("Local (%@)", timeZoneShortLabel(localTimeZone, at: now)), value: localStr),
                ]
            )
        }

        // Explicit prefix: `epoch <num>`, `unix <num>`, `timestamp <num>`, `ts <num>`
        let explicitPrefixes = ["epoch ", "unix ", "timestamp ", "ts ", "时间戳 "]
        for prefix in explicitPrefixes where lower.hasPrefix(prefix) {
            let rest = String(input.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let num = parseSignedInteger(rest) {
                return makeEpochResult(rawDigits: rest, value: num, now: now, localTimeZone: localTimeZone, explicit: true)
            }
        }

        // Bare 10-digit seconds (2001..2050: 1_000_000_000...2_524_608_000) or 13-digit milliseconds
        let digitsOnly = input.replacingOccurrences(of: "_", with: "")
        if digitsOnly.allSatisfy(\.isASCII) && digitsOnly.allSatisfy(\.isNumber) {
            if digitsOnly.count == 10, let secs = Int64(digitsOnly), (1_000_000_000...2_524_608_000).contains(secs) {
                return makeEpochResult(rawDigits: digitsOnly, value: secs, now: now, localTimeZone: localTimeZone, explicit: false)
            }
            if digitsOnly.count == 13, let ms = Int64(digitsOnly), (1_000_000_000_000...2_524_608_000_000).contains(ms) {
                return makeEpochResult(rawDigits: digitsOnly, value: ms, now: now, localTimeZone: localTimeZone, explicit: false)
            }
        }

        return nil
    }

    private static func makeEpochResult(
        rawDigits: String,
        value: Int64,
        now: Date,
        localTimeZone: TimeZone,
        explicit: Bool
    ) -> ConversionResult? {
        let absVal = value == Int64.min ? Int64.max : abs(value)
        let isMillis = absVal >= 100_000_000_000 // 12+ digits treated as milliseconds
        let seconds: Double = isMillis ? Double(value) / 1000.0 : Double(value)
        // Guard against absurd dates outside year 0001..9999
        guard seconds >= -62_135_596_800 && seconds <= 253_402_300_799 else { return nil }
        if !explicit && absVal < 1_000_000_000 { return nil }

        let date = Date(timeIntervalSince1970: seconds)
        let utcISO = formatISO8601UTC(date, includeMillis: isMillis)
        let localStr = formatFullDateTime(date, timeZone: localTimeZone)
        let tzLabel = timeZoneShortLabel(localTimeZone, at: date)
        let rel = formatRelativeDelta(from: now, to: date)
        let unitLabel = isMillis ? "Unix ms" : "Unix s"

        return ConversionResult(
            category: .unixEpoch,
            inputExpression: "\(unitLabel) \(rawDigits)",
            formattedValue: localStr,
            rawValue: utcISO,
            subtitle: "\(utcISO) · \(rel)",
            rateOrMetaNote: "\(unitLabel) · \(tzLabel)",
            details: [
                ConversionDetail(label: LauncherL10n.fmt("Local (%@)", tzLabel), value: localStr),
                ConversionDetail(label: LauncherL10n.tr("UTC (ISO-8601)"), value: utcISO),
                ConversionDetail(label: LauncherL10n.tr("Relative"), value: rel),
                ConversionDetail(label: LauncherL10n.tr("Unix Seconds"), value: "\(Int64(seconds.rounded(.towardZero)))"),
            ]
        )
    }

    // MARK: - 2. Date Math Converter

    private static func evaluateDateMath(_ input: String, now: Date, localTimeZone: TimeZone) -> ConversionResult? {
        let lower = input.lowercased()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = localTimeZone
        cal.firstWeekday = 2 // ISO week starts Monday
        cal.minimumDaysInFirstWeek = 4

        // Week number queries
        if lower == "week number" || lower == "current week" || lower == "what week is it"
            || lower == "week of year" || lower == "iso week" || lower == "第几周" || lower == "当前周数" {
            let week = cal.component(.weekOfYear, from: now)
            let yearForWeek = cal.component(.yearForWeekOfYear, from: now)
            let dayOfYear = cal.ordinality(of: .day, in: .year, for: now) ?? 1
            let isoDate = formatISODate(now, timeZone: localTimeZone)
            let prettyDate = formatMediumDate(now, timeZone: localTimeZone)
            return ConversionResult(
                category: .date,
                inputExpression: "ISO Week Number",
                formattedValue: "Week \(week)",
                rawValue: "\(week)",
                subtitle: "\(yearForWeek)-W\(String(format: "%02d", week)) · \(prettyDate)",
                rateOrMetaNote: "Day \(dayOfYear) of \(yearForWeek)",
                details: [
                    ConversionDetail(label: LauncherL10n.tr("ISO Week"), value: "\(yearForWeek)-W\(String(format: "%02d", week))"),
                    ConversionDetail(label: LauncherL10n.tr("Today"), value: prettyDate),
                    ConversionDetail(label: LauncherL10n.tr("ISO Date"), value: isoDate),
                    ConversionDetail(label: LauncherL10n.tr("Day of Year"), value: "\(dayOfYear)"),
                ]
            )
        }

        // ISO now
        if lower == "iso now" || lower == "now iso" || lower == "utc now" || lower == "now utc" {
            let iso = formatISO8601UTC(now)
            let localStr = formatFullDateTime(now, timeZone: localTimeZone)
            return ConversionResult(
                category: .date,
                inputExpression: "Current UTC (ISO-8601)",
                formattedValue: iso,
                rawValue: iso,
                subtitle: "Local: \(localStr)",
                rateOrMetaNote: "UTC+0",
                details: [
                    ConversionDetail(label: LauncherL10n.tr("ISO-8601"), value: iso),
                    ConversionDetail(label: LauncherL10n.tr("Local"), value: localStr),
                    ConversionDetail(label: LauncherL10n.tr("Unix Epoch"), value: "\(Int64(now.timeIntervalSince1970))"),
                ]
            )
        }

        // `days until <date>` / `days to <date>` / `days since <date>`
        let untilPrefixes = ["days until ", "days to ", "how many days until ", "days left until "]
        for prefix in untilPrefixes where lower.hasPrefix(prefix) {
            let targetRaw = String(input.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetDate = parseCalendarDate(targetRaw, relativeTo: now, preferFuture: true, calendar: cal) {
                return makeDayDiffResult(from: now, to: targetDate, label: "Days until \(formatMediumDate(targetDate, timeZone: localTimeZone))", calendar: cal, timeZone: localTimeZone)
            }
        }
        let sincePrefixes = ["days since ", "how many days since "]
        for prefix in sincePrefixes where lower.hasPrefix(prefix) {
            let targetRaw = String(input.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetDate = parseCalendarDate(targetRaw, relativeTo: now, preferFuture: false, calendar: cal) {
                return makeDayDiffResult(from: targetDate, to: now, label: "Days since \(formatMediumDate(targetDate, timeZone: localTimeZone))", calendar: cal, timeZone: localTimeZone)
            }
        }

        // `days between <date1> and <date2>`
        if let afterPrefix = hasASCIICaseInsensitivePrefix("days between ", in: input),
           let andRange = asciiCaseInsensitiveRange(of: Array(" and ".utf8), in: input, from: afterPrefix) {
            let firstRaw = String(input[afterPrefix..<andRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let secondRaw = String(input[andRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let d1 = parseCalendarDate(firstRaw, relativeTo: now, preferFuture: false, calendar: cal),
               let d2 = parseCalendarDate(secondRaw, relativeTo: now, preferFuture: true, calendar: cal) {
                return makeDayDiffResult(
                    from: d1,
                    to: d2,
                    label: "\(formatISODate(d1, timeZone: localTimeZone)) → \(formatISODate(d2, timeZone: localTimeZone))",
                    calendar: cal,
                    timeZone: localTimeZone
                )
            }
        }

        // CJK: `距离 2027-01-01 还有几天` or `距离2027-01-01`
        if input.hasPrefix("距离") {
            let body = input
                .replacingOccurrences(of: "距离", with: "")
                .replacingOccurrences(of: "还有几天", with: "")
                .replacingOccurrences(of: "还有多少天", with: "")
                .replacingOccurrences(of: "几天", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let targetDate = parseCalendarDate(body, relativeTo: now, preferFuture: true, calendar: cal) {
                return makeDayDiffResult(from: now, to: targetDate, label: "Days until \(formatMediumDate(targetDate, timeZone: localTimeZone))", calendar: cal, timeZone: localTimeZone)
            }
        }

        // Relative date: `100 days from now`, `45 days ago`, `3 weeks from today`, `2 months ago`, `100天后`, `30天前`
        if let relRes = evaluateRelativeDate(input, now: now, calendar: cal, timeZone: localTimeZone) {
            return relRes
        }

        // Date arithmetic: `today + 45 days`, `today - 30 days`, `now + 2 weeks`, `2026-12-13 + 30 days`
        if let arithRes = evaluateDateArithmetic(input, now: now, calendar: cal, timeZone: localTimeZone) {
            return arithRes
        }

        return nil
    }

    private static func makeDayDiffResult(
        from startDate: Date,
        to endDate: Date,
        label: String,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> ConversionResult {
        let startDay = calendar.startOfDay(for: startDate)
        let endDay = calendar.startOfDay(for: endDate)
        let days = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        let absDays = abs(days)
        let weeks = absDays / 7
        let remDays = absDays % 7
        let breakdown: String
        if weeks > 0 && remDays > 0 {
            breakdown = "\(weeks) wk \(remDays) d"
        } else if weeks > 0 {
            breakdown = "\(weeks) week\(weeks == 1 ? "" : "s")"
        } else {
            breakdown = "\(absDays) day\(absDays == 1 ? "" : "s")"
        }
        let formatted = "\(days) day\(abs(days) == 1 ? "" : "s")"
        return ConversionResult(
            category: .date,
            inputExpression: label,
            formattedValue: formatted,
            rawValue: "\(days)",
            subtitle: "\(label) · \(breakdown)",
            rateOrMetaNote: breakdown,
            details: [
                ConversionDetail(label: LauncherL10n.tr("From"), value: formatMediumDate(startDay, timeZone: timeZone)),
                ConversionDetail(label: LauncherL10n.tr("To"), value: formatMediumDate(endDay, timeZone: timeZone)),
                ConversionDetail(label: LauncherL10n.tr("Weeks"), value: breakdown),
                ConversionDetail(label: LauncherL10n.tr("Hours"), value: "\(days * 24) hr"),
            ]
        )
    }

    private static func evaluateRelativeDate(
        _ input: String,
        now: Date,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> ConversionResult? {
        let lower = input.lowercased()

        // CJK shorthand: `100天后`, `30天前`, `3周后`, `2个月后`
        let cjkPatterns: [(suffix: String, sign: Int, component: Calendar.Component, label: String)] = [
            ("天后", 1, .day, "days from now"),
            ("天前", -1, .day, "days ago"),
            ("周后", 1, .weekOfYear, "weeks from now"),
            ("周前", -1, .weekOfYear, "weeks ago"),
            ("个月后", 1, .month, "months from now"),
            ("个月前", -1, .month, "months ago"),
            ("年后", 1, .year, "years from now"),
            ("年前", -1, .year, "years ago"),
        ]
        for pat in cjkPatterns where input.hasSuffix(pat.suffix) {
            let numStr = String(input.dropLast(pat.suffix.count)).trimmingCharacters(in: .whitespaces)
            if let amount = Int(numStr), abs(amount) <= 100_000 {
                return buildOffsetDateResult(
                    base: now,
                    amount: amount * pat.sign,
                    component: pat.component,
                    expr: "\(amount) \(pat.label)",
                    calendar: calendar,
                    timeZone: timeZone
                )
            }
        }

        // English: `<N> <unit> from now|today` or `<N> <unit> ago`
        let suffixes: [(String, Int)] = [
            (" from now", 1),
            (" from today", 1),
            (" ago", -1),
        ]
        for (suffix, sign) in suffixes where lower.hasSuffix(suffix) {
            let prefix = String(lower.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            let parts = prefix.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 2,
                  let amount = Int(parts[0]),
                  abs(amount) <= 100_000,
                  let component = parseDateComponent(parts[1]) else {
                continue
            }
            return buildOffsetDateResult(
                base: now,
                amount: amount * sign,
                component: component,
                expr: input,
                calendar: calendar,
                timeZone: timeZone
            )
        }
        return nil
    }

    private static func evaluateDateArithmetic(
        _ input: String,
        now: Date,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> ConversionResult? {
        // Match `<base> + <N> <unit>` or `<base> - <N> <unit>`
        let op: (String, Int)?
        if let r = input.range(of: " + ") {
            let lhs = String(input[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(input[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            op = ("\(lhs)|\(rhs)", 1)
        } else if let r = input.range(of: " - ") {
            let lhs = String(input[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(input[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            op = ("\(lhs)|\(rhs)", -1)
        } else {
            op = nil
        }
        guard let (joined, sign) = op else { return nil }
        let halves = joined.split(separator: "|", maxSplits: 1).map(String.init)
        guard halves.count == 2 else { return nil }
        let lhs = halves[0]
        let rhs = halves[1].lowercased()

        let baseDate: Date?
        let lhsLower = lhs.lowercased()
        if lhsLower == "today" || lhsLower == "now" || lhsLower == "今天" {
            baseDate = now
        } else if lhsLower == "tomorrow" || lhsLower == "明天" {
            baseDate = calendar.date(byAdding: .day, value: 1, to: now)
        } else if lhsLower == "yesterday" || lhsLower == "昨天" {
            baseDate = calendar.date(byAdding: .day, value: -1, to: now)
        } else {
            baseDate = parseCalendarDate(lhs, relativeTo: now, preferFuture: false, calendar: calendar)
        }
        guard let base = baseDate else { return nil }

        let rhsParts = rhs.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let amount: Int
        let component: Calendar.Component
        if rhsParts.count == 2, let n = Int(rhsParts[0]), let c = parseDateComponent(rhsParts[1]) {
            amount = n
            component = c
        } else if rhsParts.count == 1, let split = splitLeadingNumberAndLetters(rhsParts[0]),
                  let n = Int(split.number), let c = parseDateComponent(split.letters) {
            amount = n
            component = c
        } else {
            return nil
        }
        guard abs(amount) <= 100_000 else { return nil }
        return buildOffsetDateResult(
            base: base,
            amount: amount * sign,
            component: component,
            expr: input,
            calendar: calendar,
            timeZone: timeZone
        )
    }

    private static func buildOffsetDateResult(
        base: Date,
        amount: Int,
        component: Calendar.Component,
        expr: String,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> ConversionResult? {
        guard let target = calendar.date(byAdding: component, value: amount, to: base) else { return nil }
        let pretty = formatMediumDateWithWeekday(target, timeZone: timeZone)
        let iso = formatISODate(target, timeZone: timeZone)
        let week = calendar.component(.weekOfYear, from: target)
        let yearForWeek = calendar.component(.yearForWeekOfYear, from: target)
        let dayDiff = calendar.dateComponents([.day], from: calendar.startOfDay(for: base), to: calendar.startOfDay(for: target)).day ?? 0
        return ConversionResult(
            category: .date,
            inputExpression: expr,
            formattedValue: pretty,
            rawValue: iso,
            subtitle: "\(iso) · \(yearForWeek)-W\(String(format: "%02d", week))",
            rateOrMetaNote: "\(dayDiff >= 0 ? "+" : "")\(dayDiff) days",
            details: [
                ConversionDetail(label: LauncherL10n.tr("Date"), value: pretty),
                ConversionDetail(label: LauncherL10n.tr("ISO-8601"), value: iso),
                ConversionDetail(label: LauncherL10n.tr("ISO Week"), value: "\(yearForWeek)-W\(String(format: "%02d", week))"),
                ConversionDetail(label: LauncherL10n.tr("Day Offset"), value: "\(dayDiff >= 0 ? "+" : "")\(dayDiff) days"),
            ]
        )
    }

    private static func parseDateComponent(_ raw: String) -> Calendar.Component? {
        switch raw.lowercased() {
        case "d", "day", "days": .day
        case "w", "wk", "wks", "week", "weeks": .weekOfYear
        case "m", "mo", "mos", "month", "months": .month
        case "y", "yr", "yrs", "year", "years": .year
        default: nil
        }
    }

    private static func parseCalendarDate(
        _ raw: String,
        relativeTo now: Date,
        preferFuture: Bool,
        calendar: Calendar
    ) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let currentYear = calendar.component(.year, from: now)

        // Named holiday shortcuts
        if lower == "christmas" || lower == "xmas" || lower == "圣诞节" {
            return resolveMonthDay(month: 12, day: 25, baseYear: currentYear, now: now, preferFuture: preferFuture, calendar: calendar)
        }
        if lower == "new year" || lower == "new years" || lower == "new year's" || lower == "元旦" {
            return resolveMonthDay(month: 1, day: 1, baseYear: currentYear, now: now, preferFuture: preferFuture, calendar: calendar)
        }

        // ISO `YYYY-MM-DD` or `YYYY/MM/DD`
        let isoParts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "/" }).map(String.init)
        if isoParts.count == 3,
           let y = Int(isoParts[0]), (1900...2200).contains(y),
           let m = Int(isoParts[1]), (1...12).contains(m),
           let d = Int(isoParts[2]), (1...31).contains(d) {
            return calendar.date(from: DateComponents(year: y, month: m, day: d))
        }

        // English month-day (`Dec 31`, `Dec 31 2027`, `December 31, 2027`, `31 Dec`)
        let cleaned = trimmed.replacingOccurrences(of: ",", with: " ")
        let tokens = cleaned.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if tokens.count == 2 || tokens.count == 3 {
            if let month = parseEnglishMonth(tokens[0]), let day = Int(tokens[1]), (1...31).contains(day) {
                if tokens.count == 3, let year = Int(tokens[2]), (1900...2200).contains(year) {
                    return calendar.date(from: DateComponents(year: year, month: month, day: day))
                }
                return resolveMonthDay(month: month, day: day, baseYear: currentYear, now: now, preferFuture: preferFuture, calendar: calendar)
            }
            if let day = Int(tokens[0]), (1...31).contains(day), let month = parseEnglishMonth(tokens[1]) {
                if tokens.count == 3, let year = Int(tokens[2]), (1900...2200).contains(year) {
                    return calendar.date(from: DateComponents(year: year, month: month, day: day))
                }
                return resolveMonthDay(month: month, day: day, baseYear: currentYear, now: now, preferFuture: preferFuture, calendar: calendar)
            }
        }
        return nil
    }

    private static func resolveMonthDay(
        month: Int,
        day: Int,
        baseYear: Int,
        now: Date,
        preferFuture: Bool,
        calendar: Calendar
    ) -> Date? {
        guard let candidate = calendar.date(from: DateComponents(year: baseYear, month: month, day: day)) else {
            return nil
        }
        let todayStart = calendar.startOfDay(for: now)
        if preferFuture && candidate < todayStart {
            return calendar.date(from: DateComponents(year: baseYear + 1, month: month, day: day))
        }
        if !preferFuture && candidate > todayStart {
            return calendar.date(from: DateComponents(year: baseYear - 1, month: month, day: day))
        }
        return candidate
    }

    private static func parseEnglishMonth(_ token: String) -> Int? {
        switch token.lowercased() {
        case "jan", "january": 1
        case "feb", "february": 2
        case "mar", "march": 3
        case "apr", "april": 4
        case "may": 5
        case "jun", "june": 6
        case "jul", "july": 7
        case "aug", "august": 8
        case "sep", "sept", "september": 9
        case "oct", "october": 10
        case "nov", "november": 11
        case "dec", "december": 12
        default: nil
        }
    }

    // MARK: - 3. Timezone & World Clock Converter

    private struct ZoneSpec {
        let displayName: String
        let timeZone: TimeZone
        let explicitAbbrev: String?
    }

    private static func evaluateTimezone(_ input: String, now: Date, localTimeZone: TimeZone) -> ConversionResult? {
        let lower = input.lowercased()

        // Pattern A: Current time in a city/zone
        // English: `time in tokyo`, `now in london`, `current time in nyc`, `what time is it in sydney`
        let currentPrefixes = ["time in ", "now in ", "current time in ", "what time is it in ", "clock in ", "time at "]
        for prefix in currentPrefixes where lower.hasPrefix(prefix) {
            let zoneRaw = String(input.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let zone = resolveTimeZone(zoneRaw) {
                return buildWorldClockResult(target: zone, referenceDate: now, localTimeZone: localTimeZone)
            }
        }
        // Suffix: `beijing time`, `tokyo time`, `london time`, `北京时间`, `东京时间`, `东京现在几点`
        if lower.hasSuffix(" time") {
            let zoneRaw = String(input.dropLast(" time".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !zoneRaw.isEmpty, let zone = resolveTimeZone(zoneRaw) {
                return buildWorldClockResult(target: zone, referenceDate: now, localTimeZone: localTimeZone)
            }
        }
        for cjkSuffix in ["现在几点", "时间", "几点"] where input.hasSuffix(cjkSuffix) {
            let zoneRaw = String(input.dropLast(cjkSuffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !zoneRaw.isEmpty, let zone = resolveTimeZone(zoneRaw) {
                return buildWorldClockResult(target: zone, referenceDate: now, localTimeZone: localTimeZone)
            }
        }

        // Pattern B: Time conversion `<time> <fromZone> to|in|-> <toZone>` or `now <fromZone> to <toZone>`
        for (lhs, rhs) in splitConversionCandidates(input) {
            guard let targetZone = resolveTimeZone(rhs) else { continue }
            if let parsed = parseTimeAndSourceZone(lhs, now: now, fallbackTimeZone: localTimeZone) {
                return buildTimeConversionResult(
                    hour: parsed.hour,
                    minute: parsed.minute,
                    sourceZone: parsed.sourceZone,
                    targetZone: targetZone,
                    referenceDate: now
                )
            }
        }

        return nil
    }

    private static func buildWorldClockResult(
        target: ZoneSpec,
        referenceDate: Date,
        localTimeZone: TimeZone
    ) -> ConversionResult {
        let timeStr = formatClockTime(referenceDate, timeZone: target.timeZone)
        let dateStr = formatWeekdayMonthDay(referenceDate, timeZone: target.timeZone)
        let abbrev = target.explicitAbbrev ?? timeZoneShortLabel(target.timeZone, at: referenceDate)
        let utcOffset = formatUTCOffset(target.timeZone.secondsFromGMT(for: referenceDate))
        let deltaHours = Double(target.timeZone.secondsFromGMT(for: referenceDate) - localTimeZone.secondsFromGMT(for: referenceDate)) / 3600.0
        let deltaLabel = formatHourDelta(deltaHours)
        let localClock = formatClockTime(referenceDate, timeZone: localTimeZone)
        let localAbbrev = timeZoneShortLabel(localTimeZone, at: referenceDate)

        return ConversionResult(
            category: .timezone,
            inputExpression: "Time in \(target.displayName)",
            formattedValue: "\(timeStr) \(abbrev)",
            rawValue: "\(timeStr) \(abbrev)",
            subtitle: "\(target.displayName) · \(dateStr) · \(utcOffset) (\(deltaLabel) from local)",
            rateOrMetaNote: "\(abbrev) (\(utcOffset)) · \(deltaLabel) from \(localAbbrev)",
            details: [
                ConversionDetail(label: target.displayName, value: "\(timeStr) · \(dateStr)"),
                ConversionDetail(label: LauncherL10n.tr("Offset"), value: "\(abbrev) (\(utcOffset))"),
                ConversionDetail(label: LauncherL10n.tr("Difference"), value: "\(deltaLabel) from \(localAbbrev) (\(localClock))"),
                ConversionDetail(label: LauncherL10n.tr("IANA Zone"), value: target.timeZone.identifier),
            ]
        )
    }

    private static func buildTimeConversionResult(
        hour: Int,
        minute: Int,
        sourceZone: ZoneSpec,
        targetZone: ZoneSpec,
        referenceDate: Date
    ) -> ConversionResult? {
        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = sourceZone.timeZone
        var comps = srcCal.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        guard let moment = srcCal.date(from: comps) else { return nil }

        let srcTime = formatClockTime(moment, timeZone: sourceZone.timeZone)
        let dstTime = formatClockTime(moment, timeZone: targetZone.timeZone)
        let srcAbbrev = sourceZone.explicitAbbrev ?? timeZoneShortLabel(sourceZone.timeZone, at: moment)
        let dstAbbrev = targetZone.explicitAbbrev ?? timeZoneShortLabel(targetZone.timeZone, at: moment)

        var dstCal = Calendar(identifier: .gregorian)
        dstCal.timeZone = targetZone.timeZone
        let srcDay = srcCal.dateComponents([.year, .month, .day], from: moment)
        let dstDay = dstCal.dateComponents([.year, .month, .day], from: moment)
        let dayDiff: Int
        if let d1 = Calendar(identifier: .gregorian).date(from: srcDay),
           let d2 = Calendar(identifier: .gregorian).date(from: dstDay) {
            dayDiff = Calendar(identifier: .gregorian).dateComponents([.day], from: d1, to: d2).day ?? 0
        } else {
            dayDiff = 0
        }
        let daySuffix: String = dayDiff == 0 ? "" : (dayDiff > 0 ? " (+\(dayDiff)d)" : " (\(dayDiff)d)")
        let srcOffset = formatUTCOffset(sourceZone.timeZone.secondsFromGMT(for: moment))
        let dstOffset = formatUTCOffset(targetZone.timeZone.secondsFromGMT(for: moment))
        let deltaHours = Double(targetZone.timeZone.secondsFromGMT(for: moment) - sourceZone.timeZone.secondsFromGMT(for: moment)) / 3600.0
        let deltaLabel = formatHourDelta(deltaHours)
        let dstDateStr = formatWeekdayMonthDay(moment, timeZone: targetZone.timeZone)

        let srcLabel = sourceZone.explicitAbbrev ?? sourceZone.displayName
        let dstLabel = targetZone.explicitAbbrev ?? targetZone.displayName

        return ConversionResult(
            category: .timezone,
            inputExpression: "\(srcTime) \(srcLabel) → \(targetZone.displayName)",
            formattedValue: "\(dstTime) \(dstAbbrev)\(daySuffix)",
            rawValue: dstTime,
            subtitle: "\(srcTime) \(srcAbbrev) → \(targetZone.displayName) · \(dstOffset) (\(deltaLabel))",
            rateOrMetaNote: "\(srcAbbrev) (\(srcOffset)) → \(dstAbbrev) (\(dstOffset)) · \(deltaLabel)",
            details: [
                ConversionDetail(label: srcLabel, value: "\(srcTime) \(srcAbbrev) (\(srcOffset))"),
                ConversionDetail(label: dstLabel, value: "\(dstTime) \(dstAbbrev) · \(dstDateStr)"),
                ConversionDetail(label: LauncherL10n.tr("Offset Delta"), value: "\(deltaLabel)\(dayDiff == 0 ? "" : (dayDiff > 0 ? " · Next day" : " · Previous day"))"),
                ConversionDetail(label: LauncherL10n.tr("UTC (ISO-8601)"), value: formatISO8601UTC(moment)),
            ]
        )
    }

    private static func parseTimeAndSourceZone(
        _ lhs: String,
        now: Date,
        fallbackTimeZone: TimeZone
    ) -> (hour: Int, minute: Int, sourceZone: ZoneSpec)? {
        let trimmed = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // `now` or `now <zone>`
        if lower == "now" || lower == "现在" {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = fallbackTimeZone
            let comps = cal.dateComponents([.hour, .minute], from: now)
            let localSpec = ZoneSpec(displayName: "Local", timeZone: fallbackTimeZone, explicitAbbrev: nil)
            return (comps.hour ?? 0, comps.minute ?? 0, localSpec)
        }
        if lower.hasPrefix("now ") {
            let zonePart = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if let zone = resolveTimeZone(zonePart) {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = zone.timeZone
                let comps = cal.dateComponents([.hour, .minute], from: now)
                return (comps.hour ?? 0, comps.minute ?? 0, zone)
            }
        }

        // Tokenize: support `<time> <zone>` (e.g. `3pm pst`, `3:30 pm pst`, `14:30 utc`)
        // AND `<zone> <time>` (e.g. `北京 15:00`, `东京 9点`, `london 14:30`)
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return nil }

        // Check `<time>` followed by optional `am`/`pm` followed by `<zone>`
        if parts.count >= 2 {
            // Case 1: `3:30 pm pst` (2 tokens for time)
            if parts.count >= 3, (parts[1].lowercased() == "am" || parts[1].lowercased() == "pm"),
               let hm = parseClockToken(parts[0] + parts[1]) {
                let zoneStr = parts.dropFirst(2).joined(separator: " ")
                if let zone = resolveTimeZone(zoneStr) {
                    return (hm.hour, hm.minute, zone)
                }
            }
            // Case 2: `3pm pst` or `14:30 utc` or `15:00 new york` (1 token for time)
            if let hm = parseClockToken(parts[0]) {
                let zoneStr = parts.dropFirst(1).joined(separator: " ")
                if let zone = resolveTimeZone(zoneStr) {
                    return (hm.hour, hm.minute, zone)
                }
            }
            // Case 3: `<zone> <time>` (e.g. `北京 15:00`, `new york 3pm`, `东京 9点`)
            if let hm = parseClockToken(parts.last!) {
                let zoneStr = parts.dropLast(1).joined(separator: " ")
                if let zone = resolveTimeZone(zoneStr) {
                    return (hm.hour, hm.minute, zone)
                }
            }
            if parts.count >= 3, (parts.last!.lowercased() == "am" || parts.last!.lowercased() == "pm"),
               let hm = parseClockToken(parts[parts.count - 2] + parts[parts.count - 1]) {
                let zoneStr = parts.dropLast(2).joined(separator: " ")
                if let zone = resolveTimeZone(zoneStr) {
                    return (hm.hour, hm.minute, zone)
                }
            }
        } else if parts.count == 1, let hm = parseClockToken(parts[0]) {
            // Bare time -> assume local timezone (`3pm to tokyo`, `14:30 in london`)
            let localSpec = ZoneSpec(displayName: "Local", timeZone: fallbackTimeZone, explicitAbbrev: nil)
            return (hm.hour, hm.minute, localSpec)
        }

        return nil
    }

    private static func parseClockToken(_ raw: String) -> (hour: Int, minute: Int)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Support CJK `9点`, `15点30`, `15点30分`
        if s.contains("点") {
            s = s.replacingOccurrences(of: "分", with: "")
            let pieces = s.split(separator: "点", omittingEmptySubsequences: false).map(String.init)
            guard !pieces.isEmpty, let h = Int(pieces[0]), (0...23).contains(h) else { return nil }
            let m = (pieces.count > 1 && !pieces[1].isEmpty) ? (Int(pieces[1]) ?? -1) : 0
            guard (0...59).contains(m) else { return nil }
            return (h, m)
        }

        var meridiem: String?
        if s.hasSuffix("am") {
            meridiem = "am"
            s = String(s.dropLast(2))
        } else if s.hasSuffix("pm") {
            meridiem = "pm"
            s = String(s.dropLast(2))
        }

        let hour: Int
        let minute: Int
        if s.contains(":") {
            let comps = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard comps.count == 2, let h = Int(comps[0]), let m = Int(comps[1]), (0...59).contains(m) else {
                return nil
            }
            hour = h
            minute = m
        } else if meridiem != nil, let h = Int(s) {
            hour = h
            minute = 0
        } else {
            return nil
        }

        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            let h24: Int
            if meridiem == "am" {
                h24 = (hour == 12) ? 0 : hour
            } else {
                h24 = (hour == 12) ? 12 : hour + 12
            }
            return (h24, minute)
        } else {
            guard (0...23).contains(hour) else { return nil }
            return (hour, minute)
        }
    }

    private static func resolveTimeZone(_ raw: String) -> ZoneSpec? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }

        // Fixed standard/daylight abbreviations (explicit offsets for unambiguous DST math)
        let fixedOffsets: [String: (name: String, abbrev: String, seconds: Int)] = [
            "utc": ("UTC", "UTC", 0),
            "gmt": ("GMT", "GMT", 0),
            "z": ("UTC", "UTC", 0),
            "pst": ("Pacific Standard Time", "PST", -8 * 3600),
            "pdt": ("Pacific Daylight Time", "PDT", -7 * 3600),
            "mst": ("Mountain Standard Time", "MST", -7 * 3600),
            "mdt": ("Mountain Daylight Time", "MDT", -6 * 3600),
            "cst": ("Central Standard Time", "CST", -6 * 3600),
            "cdt": ("Central Daylight Time", "CDT", -5 * 3600),
            "est": ("Eastern Standard Time", "EST", -5 * 3600),
            "edt": ("Eastern Daylight Time", "EDT", -4 * 3600),
            "bst": ("British Summer Time", "BST", 1 * 3600),
            "cet": ("Central European Time", "CET", 1 * 3600),
            "cest": ("Central European Summer Time", "CEST", 2 * 3600),
            "eet": ("Eastern European Time", "EET", 2 * 3600),
            "eest": ("Eastern European Summer Time", "EEST", 3 * 3600),
            "ist": ("India Standard Time", "IST", 5 * 3600 + 1800),
            "sgt": ("Singapore Time", "SGT", 8 * 3600),
            "hkt": ("Hong Kong Time", "HKT", 8 * 3600),
            "jst": ("Japan Standard Time", "JST", 9 * 3600),
            "kst": ("Korea Standard Time", "KST", 9 * 3600),
            "aest": ("Australian Eastern Standard Time", "AEST", 10 * 3600),
            "aedt": ("Australian Eastern Daylight Time", "AEDT", 11 * 3600),
            "nzst": ("New Zealand Standard Time", "NZST", 12 * 3600),
            "nzdt": ("New Zealand Daylight Time", "NZDT", 13 * 3600),
        ]
        if let fixed = fixedOffsets[key], let tz = TimeZone(secondsFromGMT: fixed.seconds) {
            return ZoneSpec(displayName: fixed.name, timeZone: tz, explicitAbbrev: fixed.abbrev)
        }

        // UTC+N / UTC-N / GMT+N offsets
        if key.hasPrefix("utc+") || key.hasPrefix("utc-") || key.hasPrefix("gmt+") || key.hasPrefix("gmt-") {
            let sign = key.hasPrefix("utc-") || key.hasPrefix("gmt-") ? -1 : 1
            let offsetPart = String(key.dropFirst(4))
            let pieces = offsetPart.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if !pieces.isEmpty, pieces.count <= 2, let h = Int(pieces[0]), (0...14).contains(h) {
                let m: Int
                if pieces.count == 2 {
                    guard let parsedMin = Int(pieces[1]), (0...59).contains(parsedMin) else { return nil }
                    m = parsedMin
                } else {
                    m = 0
                }
                if (0...59).contains(m), let tz = TimeZone(secondsFromGMT: sign * (h * 3600 + m * 60)) {
                    let label = formatUTCOffset(sign * (h * 3600 + m * 60))
                    return ZoneSpec(displayName: label, timeZone: tz, explicitAbbrev: label)
                }
            }
        }

        // Major world cities, DST-aware regional names & CJK/multilingual aliases -> Foundation IANA TimeZone
        let cityMap: [String: (name: String, iana: String)] = [
            // China / East Asia
            "beijing": ("Beijing", "Asia/Shanghai"),
            "shanghai": ("Shanghai", "Asia/Shanghai"),
            "shenzhen": ("Shenzhen", "Asia/Shanghai"),
            "guangzhou": ("Guangzhou", "Asia/Shanghai"),
            "hangzhou": ("Hangzhou", "Asia/Shanghai"),
            "chengdu": ("Chengdu", "Asia/Shanghai"),
            "china": ("Beijing", "Asia/Shanghai"),
            "北京": ("Beijing", "Asia/Shanghai"),
            "上海": ("Shanghai", "Asia/Shanghai"),
            "深圳": ("Shenzhen", "Asia/Shanghai"),
            "广州": ("Guangzhou", "Asia/Shanghai"),
            "中国": ("Beijing", "Asia/Shanghai"),
            "hong kong": ("Hong Kong", "Asia/Hong_Kong"),
            "hk": ("Hong Kong", "Asia/Hong_Kong"),
            "香港": ("Hong Kong", "Asia/Hong_Kong"),
            "taipei": ("Taipei", "Asia/Taipei"),
            "台北": ("Taipei", "Asia/Taipei"),
            "臺北": ("Taipei", "Asia/Taipei"),
            "tokyo": ("Tokyo", "Asia/Tokyo"),
            "osaka": ("Osaka", "Asia/Tokyo"),
            "japan": ("Tokyo", "Asia/Tokyo"),
            "东京": ("Tokyo", "Asia/Tokyo"),
            "東京": ("Tokyo", "Asia/Tokyo"),
            "日本": ("Tokyo", "Asia/Tokyo"),
            "seoul": ("Seoul", "Asia/Seoul"),
            "korea": ("Seoul", "Asia/Seoul"),
            "首尔": ("Seoul", "Asia/Seoul"),
            "서울": ("Seoul", "Asia/Seoul"),
            // Southeast & South Asia / Middle East
            "singapore": ("Singapore", "Asia/Singapore"),
            "sg": ("Singapore", "Asia/Singapore"),
            "新加坡": ("Singapore", "Asia/Singapore"),
            "bangkok": ("Bangkok", "Asia/Bangkok"),
            "曼谷": ("Bangkok", "Asia/Bangkok"),
            "jakarta": ("Jakarta", "Asia/Jakarta"),
            "kuala lumpur": ("Kuala Lumpur", "Asia/Kuala_Lumpur"),
            "manila": ("Manila", "Asia/Manila"),
            "ho chi minh": ("Ho Chi Minh City", "Asia/Ho_Chi_Minh"),
            "hanoi": ("Hanoi", "Asia/Ho_Chi_Minh"),
            "mumbai": ("Mumbai", "Asia/Kolkata"),
            "delhi": ("New Delhi", "Asia/Kolkata"),
            "bangalore": ("Bengaluru", "Asia/Kolkata"),
            "bengaluru": ("Bengaluru", "Asia/Kolkata"),
            "india": ("India", "Asia/Kolkata"),
            "dubai": ("Dubai", "Asia/Dubai"),
            "迪拜": ("Dubai", "Asia/Dubai"),
            "riyadh": ("Riyadh", "Asia/Riyadh"),
            "tel aviv": ("Tel Aviv", "Asia/Jerusalem"),
            "jerusalem": ("Jerusalem", "Asia/Jerusalem"),
            // Oceania
            "sydney": ("Sydney", "Australia/Sydney"),
            "melbourne": ("Melbourne", "Australia/Melbourne"),
            "悉尼": ("Sydney", "Australia/Sydney"),
            "墨尔本": ("Melbourne", "Australia/Melbourne"),
            "auckland": ("Auckland", "Pacific/Auckland"),
            // Europe
            "london": ("London", "Europe/London"),
            "uk": ("London", "Europe/London"),
            "伦敦": ("London", "Europe/London"),
            "倫敦": ("London", "Europe/London"),
            "paris": ("Paris", "Europe/Paris"),
            "巴黎": ("Paris", "Europe/Paris"),
            "berlin": ("Berlin", "Europe/Berlin"),
            "frankfurt": ("Frankfurt", "Europe/Berlin"),
            "munich": ("Munich", "Europe/Berlin"),
            "柏林": ("Berlin", "Europe/Berlin"),
            "zurich": ("Zurich", "Europe/Zurich"),
            "amsterdam": ("Amsterdam", "Europe/Amsterdam"),
            "madrid": ("Madrid", "Europe/Madrid"),
            "rome": ("Rome", "Europe/Rome"),
            "stockholm": ("Stockholm", "Europe/Stockholm"),
            "warsaw": ("Warsaw", "Europe/Warsaw"),
            "dublin": ("Dublin", "Europe/Dublin"),
            "lisbon": ("Lisbon", "Europe/Lisbon"),
            "istanbul": ("Istanbul", "Europe/Istanbul"),
            "moscow": ("Moscow", "Europe/Moscow"),
            "莫斯科": ("Moscow", "Europe/Moscow"),
            // Americas (DST-aware IANA zones)
            "pt": ("Pacific Time", "America/Los_Angeles"),
            "pacific": ("Pacific Time", "America/Los_Angeles"),
            "san francisco": ("San Francisco", "America/Los_Angeles"),
            "sf": ("San Francisco", "America/Los_Angeles"),
            "los angeles": ("Los Angeles", "America/Los_Angeles"),
            "la": ("Los Angeles", "America/Los_Angeles"),
            "seattle": ("Seattle", "America/Los_Angeles"),
            "vancouver": ("Vancouver", "America/Vancouver"),
            "旧金山": ("San Francisco", "America/Los_Angeles"),
            "洛杉矶": ("Los Angeles", "America/Los_Angeles"),
            "西雅图": ("Seattle", "America/Los_Angeles"),
            "mt": ("Mountain Time", "America/Denver"),
            "denver": ("Denver", "America/Denver"),
            "ct": ("Central Time", "America/Chicago"),
            "chicago": ("Chicago", "America/Chicago"),
            "austin": ("Austin", "America/Chicago"),
            "dallas": ("Dallas", "America/Chicago"),
            "mexico city": ("Mexico City", "America/Mexico_City"),
            "芝加哥": ("Chicago", "America/Chicago"),
            "et": ("Eastern Time", "America/New_York"),
            "eastern": ("Eastern Time", "America/New_York"),
            "new york": ("New York", "America/New_York"),
            "nyc": ("New York", "America/New_York"),
            "boston": ("Boston", "America/New_York"),
            "washington": ("Washington, D.C.", "America/New_York"),
            "miami": ("Miami", "America/New_York"),
            "toronto": ("Toronto", "America/Toronto"),
            "纽约": ("New York", "America/New_York"),
            "紐約": ("New York", "America/New_York"),
            "多伦多": ("Toronto", "America/Toronto"),
            "sao paulo": ("São Paulo", "America/Sao_Paulo"),
            "honolulu": ("Honolulu", "Pacific/Honolulu"),
        ]
        if let hit = cityMap[key], let tz = TimeZone(identifier: hit.iana) {
            return ZoneSpec(displayName: hit.name, timeZone: tz, explicitAbbrev: nil)
        }

        // Direct IANA identifier (e.g. `America/New_York`, `Asia/Tokyo`)
        if raw.contains("/"), let tz = TimeZone(identifier: raw) {
            let name = raw.split(separator: "/").last.map { String($0).replacingOccurrences(of: "_", with: " ") } ?? raw
            return ZoneSpec(displayName: name, timeZone: tz, explicitAbbrev: nil)
        }

        return nil
    }

    // MARK: - 4. Currency Converter

    private struct CurrencyInfo {
        let code: String
        let symbol: String
        let decimals: Int
    }

    private static let currencyInfos: [String: CurrencyInfo] = [
        "USD": CurrencyInfo(code: "USD", symbol: "$", decimals: 2),
        "CNY": CurrencyInfo(code: "CNY", symbol: "¥", decimals: 2),
        "EUR": CurrencyInfo(code: "EUR", symbol: "€", decimals: 2),
        "GBP": CurrencyInfo(code: "GBP", symbol: "£", decimals: 2),
        "JPY": CurrencyInfo(code: "JPY", symbol: "¥", decimals: 0),
        "KRW": CurrencyInfo(code: "KRW", symbol: "₩", decimals: 0),
        "HKD": CurrencyInfo(code: "HKD", symbol: "HK$", decimals: 2),
        "TWD": CurrencyInfo(code: "TWD", symbol: "NT$", decimals: 2),
        "SGD": CurrencyInfo(code: "SGD", symbol: "S$", decimals: 2),
        "AUD": CurrencyInfo(code: "AUD", symbol: "A$", decimals: 2),
        "CAD": CurrencyInfo(code: "CAD", symbol: "C$", decimals: 2),
        "CHF": CurrencyInfo(code: "CHF", symbol: "CHF ", decimals: 2),
        "INR": CurrencyInfo(code: "INR", symbol: "₹", decimals: 2),
        "THB": CurrencyInfo(code: "THB", symbol: "฿", decimals: 2),
        "VND": CurrencyInfo(code: "VND", symbol: "₫", decimals: 0),
        "RUB": CurrencyInfo(code: "RUB", symbol: "₽", decimals: 2),
        "BRL": CurrencyInfo(code: "BRL", symbol: "R$", decimals: 2),
        "MXN": CurrencyInfo(code: "MXN", symbol: "MX$", decimals: 2),
        "SEK": CurrencyInfo(code: "SEK", symbol: "kr ", decimals: 2),
        "NOK": CurrencyInfo(code: "NOK", symbol: "kr ", decimals: 2),
        "DKK": CurrencyInfo(code: "DKK", symbol: "kr ", decimals: 2),
        "PLN": CurrencyInfo(code: "PLN", symbol: "zł ", decimals: 2),
        "TRY": CurrencyInfo(code: "TRY", symbol: "₺", decimals: 2),
        "AED": CurrencyInfo(code: "AED", symbol: "AED ", decimals: 2),
        "SAR": CurrencyInfo(code: "SAR", symbol: "SAR ", decimals: 2),
        "ILS": CurrencyInfo(code: "ILS", symbol: "₪", decimals: 2),
        "IDR": CurrencyInfo(code: "IDR", symbol: "Rp ", decimals: 0),
        "MYR": CurrencyInfo(code: "MYR", symbol: "RM ", decimals: 2),
        "PHP": CurrencyInfo(code: "PHP", symbol: "₱", decimals: 2),
        "NZD": CurrencyInfo(code: "NZD", symbol: "NZ$", decimals: 2),
        "ZAR": CurrencyInfo(code: "ZAR", symbol: "R ", decimals: 2),
        "CZK": CurrencyInfo(code: "CZK", symbol: "Kč ", decimals: 2),
        "HUF": CurrencyInfo(code: "HUF", symbol: "Ft ", decimals: 0),
        "RON": CurrencyInfo(code: "RON", symbol: "lei ", decimals: 2),
        "BGN": CurrencyInfo(code: "BGN", symbol: "лв ", decimals: 2),
        "ISK": CurrencyInfo(code: "ISK", symbol: "kr ", decimals: 0),
        "BTC": CurrencyInfo(code: "BTC", symbol: "₿", decimals: 6),
        "ETH": CurrencyInfo(code: "ETH", symbol: "Ξ", decimals: 5),
    ]

    private static let currencyAliases: [String: String] = [
        "usd": "USD", "us$": "USD", "$": "USD", "dollar": "USD", "dollars": "USD", "美元": "USD", "美金": "USD", "美刀": "USD", "ドル": "USD", "달러": "USD",
        "cny": "CNY", "rmb": "CNY", "cn¥": "CNY", "yuan": "CNY", "人民币": "CNY", "元": "CNY", "块": "CNY", "人民元": "CNY", "위안": "CNY",
        "eur": "EUR", "€": "EUR", "euro": "EUR", "euros": "EUR", "欧元": "EUR", "ユーロ": "EUR", "유로": "EUR",
        "gbp": "GBP", "£": "GBP", "pound": "GBP", "pounds": "GBP", "sterling": "GBP", "英镑": "GBP", "ポンド": "GBP", "파운드": "GBP",
        "jpy": "JPY", "jp¥": "JPY", "¥": "JPY", "yen": "JPY", "日元": "JPY", "日圆": "JPY", "円": "JPY", "엔": "JPY",
        "krw": "KRW", "₩": "KRW", "won": "KRW", "韩元": "KRW", "韩币": "KRW", "원": "KRW",
        "hkd": "HKD", "hk$": "HKD", "港币": "HKD", "港元": "HKD",
        "twd": "TWD", "nt$": "TWD", "新台币": "TWD", "台币": "TWD",
        "sgd": "SGD", "s$": "SGD", "新币": "SGD", "新加坡元": "SGD",
        "aud": "AUD", "a$": "AUD", "澳元": "AUD", "澳币": "AUD",
        "cad": "CAD", "c$": "CAD", "加元": "CAD", "加币": "CAD",
        "chf": "CHF", "franc": "CHF", "francs": "CHF", "瑞郎": "CHF", "瑞士法郎": "CHF",
        "inr": "INR", "₹": "INR", "rupee": "INR", "rupees": "INR", "卢比": "INR", "印度卢比": "INR",
        "thb": "THB", "฿": "THB", "baht": "THB", "泰铢": "THB",
        "vnd": "VND", "₫": "VND", "dong": "VND", "越南盾": "VND",
        "rub": "RUB", "₽": "RUB", "ruble": "RUB", "rubles": "RUB", "卢布": "RUB",
        "brl": "BRL", "r$": "BRL", "real": "BRL", "雷亚尔": "BRL",
        "mxn": "MXN", "mx$": "MXN", "peso": "MXN", "pesos": "MXN", "墨西哥比索": "MXN",
        "sek": "SEK", "瑞典克朗": "SEK",
        "nok": "NOK", "挪威克朗": "NOK",
        "dkk": "DKK", "丹麦克朗": "DKK",
        "pln": "PLN", "zloty": "PLN", "兹罗提": "PLN",
        "try": "TRY", "₺": "TRY", "lira": "TRY", "土耳其里拉": "TRY",
        "aed": "AED", "dirham": "AED", "迪拉姆": "AED",
        "sar": "SAR", "riyal": "SAR", "沙特里亚尔": "SAR",
        "ils": "ILS", "₪": "ILS", "shekel": "ILS", "谢克尔": "ILS",
        "idr": "IDR", "rupiah": "IDR", "印尼盾": "IDR",
        "myr": "MYR", "ringgit": "MYR", "林吉特": "MYR", "马币": "MYR",
        "php": "PHP", "₱": "PHP", "菲律宾比索": "PHP",
        "nzd": "NZD", "nz$": "NZD", "纽元": "NZD", "新西兰元": "NZD",
        "zar": "ZAR", "rand": "ZAR", "南非兰特": "ZAR",
        "czk": "CZK", "捷克克朗": "CZK",
        "huf": "HUF", "福林": "HUF",
        "ron": "RON", "列伊": "RON",
        "bgn": "BGN",
        "isk": "ISK",
        "btc": "BTC", "bitcoin": "BTC", "比特币": "BTC",
        "eth": "ETH", "ethereum": "ETH", "以太坊": "ETH",
    ]

    /// Ordered longest-first so `HK$`, `NT$`, `CN¥` match before `$` or `¥`.
    private static let leadingCurrencySymbols: [(symbol: String, code: String, ambiguousYen: Bool)] = [
        ("HK$", "HKD", false), ("NT$", "TWD", false), ("NZ$", "NZD", false),
        ("US$", "USD", false), ("MX$", "MXN", false), ("CN¥", "CNY", false), ("JP¥", "JPY", false),
        ("S$", "SGD", false), ("A$", "AUD", false), ("C$", "CAD", false), ("R$", "BRL", false),
        ("$", "USD", false), ("€", "EUR", false), ("£", "GBP", false),
        ("¥", "JPY", true), ("￥", "CNY", true),
        ("₩", "KRW", false), ("₹", "INR", false), ("฿", "THB", false),
        ("₫", "VND", false), ("₽", "RUB", false), ("₪", "ILS", false),
        ("₱", "PHP", false), ("₺", "TRY", false),
    ]

    private static func resolveCurrencyCode(_ token: String) -> String? {
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return currencyAliases[key]
    }

    private static func evaluateCurrency(
        _ input: String,
        defaultCurrency: String,
        snapshot: CurrencyRateSnapshot
    ) -> ConversionResult? {
        // Explicit `X from to Y`
        for (lhs, rhs) in splitConversionCandidates(input) {
            guard let targetCode = resolveCurrencyCode(rhs) else { continue }
            if let (amount, rawSourceCode, wasAmbiguousYen) = parseCurrencyLHS(lhs) {
                var sourceCode = rawSourceCode
                if wasAmbiguousYen {
                    if targetCode == "JPY" {
                        sourceCode = "CNY"
                    } else if targetCode == "CNY" {
                        sourceCode = "JPY"
                    }
                }
                if let res = buildCurrencyResult(amount: amount, from: sourceCode, to: targetCode, snapshot: snapshot) {
                    return res
                }
            }
        }

        // Single-currency smart default (`$50`, `€200`, `100 usd`, `1000 jpy`)
        if let (amount, sourceCode, _) = parseCurrencyLHS(input, allowBareWords: false) {
            let targetCode: String
            if sourceCode != defaultCurrency {
                targetCode = defaultCurrency
            } else {
                targetCode = (sourceCode == "USD") ? "EUR" : "USD"
            }
            return buildCurrencyResult(amount: amount, from: sourceCode, to: targetCode, snapshot: snapshot)
        }

        return nil
    }

    private static func parseCurrencyLHS(
        _ lhs: String,
        allowBareWords: Bool = true
    ) -> (amount: Double, code: String, ambiguousYen: Bool)? {
        let trimmed = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle leading minus sign before currency symbol (`-$50`)
        let isNegativeLeading = trimmed.hasPrefix("-")
        let body = isNegativeLeading ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed

        // 1. Leading currency symbol (`$50`, `€200`, `¥1000`, `HK$500`, `$100 * 1.08`)
        for entry in leadingCurrencySymbols {
            if body.uppercased().hasPrefix(entry.symbol.uppercased()) {
                let rest = String(body.dropFirst(entry.symbol.count)).trimmingCharacters(in: .whitespaces)
                if let val = evaluateNumericExpression(rest) {
                    return (isNegativeLeading ? -val : val, entry.code, entry.ambiguousYen)
                }
            }
        }

        // 2. Trailing currency code/alias (`100 usd`, `100usd`, `100 * 1.08 usd`, `500 人民币`)
        //    When `allowBareWords == false`, require explicit 3-letter ISO code or unambiguous CJK currency name
        //    so plain words like "100 pound" (which could be weight!) don't misroute when there's no target currency.
        if let (exprPart, tokenPart) = splitTrailingToken(trimmed) {
            let lowerTok = tokenPart.lowercased()
            if !allowBareWords && (lowerTok == "pound" || lowerTok == "pounds") {
                return nil
            }
            if let code = resolveCurrencyCode(tokenPart), let val = evaluateNumericExpression(exprPart) {
                return (val, code, tokenPart == "¥" || tokenPart == "￥")
            }
        }

        // 3. Inline math with embedded currency (`100 usd * 1.08`, `100usd * 1.08`)
        if allowBareWords, let (val, (code, ambig)) = parseEmbeddedTokenMath(trimmed, resolver: { tok in
            resolveCurrencyCode(tok).map { ($0, tok == "¥" || tok == "￥") }
        }) {
            return (val, code, ambig)
        }

        return nil
    }

    private static func buildCurrencyResult(
        amount: Double,
        from sourceCode: String,
        to targetCode: String,
        snapshot: CurrencyRateSnapshot
    ) -> ConversionResult? {
        guard amount.isFinite,
              let srcRate = snapshot.ratesPerUSD[sourceCode], srcRate > 0,
              let dstRate = snapshot.ratesPerUSD[targetCode], dstRate > 0 else {
            return nil
        }
        let converted = (amount / srcRate) * dstRate
        let unitRate = dstRate / srcRate
        guard converted.isFinite else { return nil }

        let dstInfo = currencyInfos[targetCode] ?? CurrencyInfo(code: targetCode, symbol: "", decimals: 2)

        let formattedAmount = formatCurrencyDisplay(converted, info: dstInfo)
        let rawAmount = formatRawDecimal(converted, maxDecimals: dstInfo.decimals == 0 ? 2 : max(dstInfo.decimals, 4))
        let srcDisplay = "\(formatCleanNumber(amount)) \(sourceCode)"
        let unitRateStr = "1 \(sourceCode) = \(formatCleanNumber(unitRate, maxDecimals: unitRate < 1 ? 6 : 4)) \(targetCode)"
        let inverseRate = srcRate / dstRate
        let inverseRateStr = "1 \(targetCode) = \(formatCleanNumber(inverseRate, maxDecimals: inverseRate < 1 ? 6 : 4)) \(sourceCode)"

        return ConversionResult(
            category: .currency,
            inputExpression: "\(srcDisplay) → \(targetCode)",
            formattedValue: formattedAmount,
            rawValue: rawAmount,
            subtitle: "\(srcDisplay) · \(snapshot.attributionText)",
            rateOrMetaNote: "\(unitRateStr) · \(snapshot.attributionText)",
            details: [
                ConversionDetail(label: LauncherL10n.tr("Exchange Rate"), value: unitRateStr),
                ConversionDetail(label: LauncherL10n.tr("Inverse Rate"), value: inverseRateStr),
                ConversionDetail(label: LauncherL10n.tr("Source"), value: snapshot.attributionText),
            ]
        )
    }

    private static func formatCurrencyDisplay(_ value: Double, info: CurrencyInfo) -> String {
        let minDigits: Int
        let maxDigits: Int
        if abs(value) > 0 && abs(value) < 0.01 && info.decimals <= 2 {
            minDigits = 4
            maxDigits = 6
        } else {
            minDigits = info.decimals
            maxDigits = info.decimals
        }
        let numStr = CachedFormatters.formatNumber(
            NSNumber(value: value),
            style: .decimal,
            minFractionDigits: minDigits,
            maxFractionDigits: maxDigits,
            usesGroupingSeparator: true,
            locale: Locale(identifier: "en_US_POSIX")
        ) ?? String(format: "%.2f", value)
        if info.symbol.isEmpty {
            return "\(numStr) \(info.code)"
        }
        if value < 0 {
            let positive = numStr.hasPrefix("-") ? String(numStr.dropFirst()) : numStr
            return "-\(info.symbol)\(positive) \(info.code)"
        }
        return "\(info.symbol)\(numStr) \(info.code)"
    }

    // MARK: - 5. Physical & Digital Units Converter (Foundation.Measurement)

    private enum UnitDimension: Equatable {
        case length(UnitLength)
        case mass(UnitMass)
        case temperature(UnitTemperature)
        case volume(UnitVolume)
        case area(UnitArea)
        case speed(UnitSpeed)
        case duration(UnitDuration)
        case storage(UnitInformationStorage)
        case energy(UnitEnergy)
        case power(UnitPower)
        case pressure(UnitPressure)

        var familyID: String {
            switch self {
            case .length: "length"
            case .mass: "mass"
            case .temperature: "temperature"
            case .volume: "volume"
            case .area: "area"
            case .speed: "speed"
            case .duration: "duration"
            case .storage: "storage"
            case .energy: "energy"
            case .power: "power"
            case .pressure: "pressure"
            }
        }
    }

    private struct UnitSpec {
        let dimension: UnitDimension
        let displaySymbol: String
        let allowStandalone: Bool
        let defaultTargetKey: String?
    }

    // Custom Dimension extensions for everyday units (`jin` = 0.5 kg, `day` = 86400 s, `week` = 604800 s, `mu` = 666.6667 m²)
    private static let unitJin = UnitMass(symbol: "斤", converter: UnitConverterLinear(coefficient: 0.5))
    private static let unitDay = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
    private static let unitWeek = UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800))
    private static let unitMu = UnitArea(symbol: "亩", converter: UnitConverterLinear(coefficient: 2000.0 / 3.0))
    private static let unitWattHour = UnitEnergy(symbol: "Wh", converter: UnitConverterLinear(coefficient: 3_600))
    private static let unitAtmosphere = UnitPressure(symbol: "atm", converter: UnitConverterLinear(coefficient: 101_325))

    private static let unitRegistry: [String: UnitSpec] = {
        var map: [String: UnitSpec] = [:]
        func add(_ aliases: [String], _ dim: UnitDimension, symbol: String, standalone: Bool = false, defaultTarget: String? = nil) {
            let spec = UnitSpec(dimension: dim, displaySymbol: symbol, allowStandalone: standalone, defaultTargetKey: defaultTarget)
            for alias in aliases {
                map[alias.lowercased()] = spec
            }
        }

        // Length
        add(["km", "kilometer", "kilometers", "kilometre", "kilometres", "公里", "千米", "キロ", "キロメートル", "킬로미터"], .length(.kilometers), symbol: "km", standalone: true, defaultTarget: "mi")
        add(["mi", "mile", "miles", "英里", "マイル", "마일"], .length(.miles), symbol: "mi", standalone: true, defaultTarget: "km")
        add(["m", "meter", "meters", "metre", "metres", "米", "公尺", "メートル", "미터"], .length(.meters), symbol: "m", standalone: false, defaultTarget: "ft")
        add(["cm", "centimeter", "centimeters", "centimetre", "centimetres", "厘米", "公分", "センチ", "센티미터"], .length(.centimeters), symbol: "cm", standalone: true, defaultTarget: "in")
        add(["mm", "millimeter", "millimeters", "millimetre", "millimetres", "毫米", "ミリ", "밀리미터"], .length(.millimeters), symbol: "mm", standalone: true, defaultTarget: "in")
        add(["ft", "foot", "feet", "英尺", "フィート", "피트"], .length(.feet), symbol: "ft", standalone: true, defaultTarget: "m")
        add(["in", "inch", "inches", "英寸", "インチ", "인치"], .length(.inches), symbol: "in", standalone: false, defaultTarget: "cm")
        add(["yd", "yard", "yards", "码", "ヤード", "야드"], .length(.yards), symbol: "yd", standalone: true, defaultTarget: "m")
        add(["nm", "nanometer", "nanometers", "nanometre", "纳米"], .length(.nanometers), symbol: "nm", standalone: false, defaultTarget: "mm")
        add(["nmi", "nautical mile", "nautical miles", "海里"], .length(.nauticalMiles), symbol: "nmi", standalone: true, defaultTarget: "km")
        add(["um", "μm", "micrometer", "micrometers", "微米"], .length(.micrometers), symbol: "μm", standalone: false, defaultTarget: "mm")

        // Mass / Weight
        add(["kg", "kilogram", "kilograms", "kilo", "kilos", "公斤", "千克", "キログラム", "킬로그램"], .mass(.kilograms), symbol: "kg", standalone: true, defaultTarget: "lb")
        add(["lb", "lbs", "pound", "pounds", "磅", "ポンド", "파운드"], .mass(.pounds), symbol: "lb", standalone: true, defaultTarget: "kg")
        add(["g", "gram", "grams", "克", "グラム", "그램"], .mass(.grams), symbol: "g", standalone: false, defaultTarget: "oz")
        add(["oz", "ounce", "ounces", "盎司", "オンス", "온스"], .mass(.ounces), symbol: "oz", standalone: true, defaultTarget: "g")
        add(["mg", "milligram", "milligrams", "毫克"], .mass(.milligrams), symbol: "mg", standalone: true, defaultTarget: "g")
        add(["t", "tonne", "tonnes", "metric ton", "metric tons", "吨", "公吨"], .mass(.metricTons), symbol: "t", standalone: false, defaultTarget: "kg")
        add(["st", "stone", "stones"], .mass(.stones), symbol: "st", standalone: false, defaultTarget: "kg")
        add(["jin", "斤"], .mass(unitJin), symbol: "斤", standalone: true, defaultTarget: "kg")

        // Temperature
        add(["c", "°c", "℃", "celsius", "centigrade", "摄氏度", "摄氏", "摂氏", "섭씨"], .temperature(.celsius), symbol: "°C", standalone: true, defaultTarget: "f")
        add(["f", "°f", "℉", "fahrenheit", "华氏度", "华氏", "華氏", "화씨"], .temperature(.fahrenheit), symbol: "°F", standalone: true, defaultTarget: "c")
        add(["k", "kelvin", "开尔文", "ケルビン", "켈빈"], .temperature(.kelvin), symbol: "K", standalone: false, defaultTarget: "c")

        // Volume
        add(["l", "liter", "liters", "litre", "litres", "升", "リットル", "리터"], .volume(.liters), symbol: "L", standalone: false, defaultTarget: "gal")
        add(["ml", "milliliter", "milliliters", "millilitre", "millilitres", "毫升", "ミリリットル", "밀리리터"], .volume(.milliliters), symbol: "mL", standalone: true, defaultTarget: "fl oz")
        add(["gal", "gallon", "gallons", "加仑", "ガロン", "갤런"], .volume(.gallons), symbol: "gal", standalone: true, defaultTarget: "l")
        add(["qt", "quart", "quarts", "夸脱"], .volume(.quarts), symbol: "qt", standalone: true, defaultTarget: "l")
        add(["pt", "pint", "pints", "品脱"], .volume(.pints), symbol: "pt", standalone: false, defaultTarget: "ml")
        add(["cup", "cups", "杯"], .volume(.cups), symbol: "cup", standalone: false, defaultTarget: "ml")
        add(["fl oz", "floz", "fl. oz", "fluid ounce", "fluid ounces", "液量盎司"], .volume(.fluidOunces), symbol: "fl oz", standalone: true, defaultTarget: "ml")
        add(["tbsp", "tablespoon", "tablespoons"], .volume(.tablespoons), symbol: "tbsp", standalone: true, defaultTarget: "ml")
        add(["tsp", "teaspoon", "teaspoons"], .volume(.teaspoons), symbol: "tsp", standalone: true, defaultTarget: "ml")

        // Area
        add(["sqm", "m2", "m²", "sq m", "square meter", "square meters", "平方米", "平米", "平方公尺"], .area(.squareMeters), symbol: "m²", standalone: true, defaultTarget: "sqft")
        add(["sqft", "ft2", "ft²", "sq ft", "square foot", "square feet", "平方英尺", "平方尺"], .area(.squareFeet), symbol: "ft²", standalone: true, defaultTarget: "sqm")
        add(["sqkm", "km2", "km²", "square kilometer", "square kilometers", "平方公里", "平方千米"], .area(.squareKilometers), symbol: "km²", standalone: true, defaultTarget: "sqmi")
        add(["sqmi", "mi2", "mi²", "square mile", "square miles", "平方英里"], .area(.squareMiles), symbol: "mi²", standalone: true, defaultTarget: "sqkm")
        add(["acre", "acres", "英亩"], .area(.acres), symbol: "acre", standalone: true, defaultTarget: "ha")
        add(["ha", "hectare", "hectares", "公顷"], .area(.hectares), symbol: "ha", standalone: true, defaultTarget: "acre")
        add(["mu", "亩"], .area(unitMu), symbol: "亩", standalone: false, defaultTarget: "sqm")

        // Speed
        add(["kmh", "kph", "km/h", "kmph", "公里/小时", "千米/小时", "时速"], .speed(.kilometersPerHour), symbol: "km/h", standalone: true, defaultTarget: "mph")
        add(["mph", "mi/h", "英里/小时"], .speed(.milesPerHour), symbol: "mph", standalone: true, defaultTarget: "kmh")
        add(["m/s", "mps", "米/秒"], .speed(.metersPerSecond), symbol: "m/s", standalone: true, defaultTarget: "kmh")
        add(["kt", "kts", "knot", "knots", "节"], .speed(.knots), symbol: "kn", standalone: true, defaultTarget: "kmh")

        // Duration
        add(["ms", "millisecond", "milliseconds", "毫秒"], .duration(.milliseconds), symbol: "ms", standalone: false, defaultTarget: "s")
        add(["s", "sec", "secs", "second", "seconds", "秒"], .duration(.seconds), symbol: "s", standalone: false, defaultTarget: "min")
        add(["min", "mins", "minute", "minutes", "分钟"], .duration(.minutes), symbol: "min", standalone: false, defaultTarget: "h")
        add(["h", "hr", "hrs", "hour", "hours", "小时"], .duration(.hours), symbol: "hr", standalone: false, defaultTarget: "min")
        add(["d", "day", "days", "天"], .duration(unitDay), symbol: "d", standalone: false, defaultTarget: "h")
        add(["wk", "wks", "week", "weeks", "周"], .duration(unitWeek), symbol: "wk", standalone: false, defaultTarget: "d")

        // Digital Storage (SI base-1000 & IEC base-1024)
        add(["b", "byte", "bytes", "字节"], .storage(.bytes), symbol: "B", standalone: false, defaultTarget: "kb")
        add(["kb", "kilobyte", "kilobytes"], .storage(.kilobytes), symbol: "KB", standalone: true, defaultTarget: "mb")
        add(["mb", "megabyte", "megabytes"], .storage(.megabytes), symbol: "MB", standalone: true, defaultTarget: "gb")
        add(["gb", "gigabyte", "gigabytes"], .storage(.gigabytes), symbol: "GB", standalone: true, defaultTarget: "mb")
        add(["tb", "terabyte", "terabytes"], .storage(.terabytes), symbol: "TB", standalone: true, defaultTarget: "gb")
        add(["pb", "petabyte", "petabytes"], .storage(.petabytes), symbol: "PB", standalone: true, defaultTarget: "tb")
        add(["kib", "kibibyte", "kibibytes"], .storage(.kibibytes), symbol: "KiB", standalone: true, defaultTarget: "b")
        add(["mib", "mebibyte", "mebibytes"], .storage(.mebibytes), symbol: "MiB", standalone: true, defaultTarget: "kib")
        add(["gib", "gibibyte", "gibibytes"], .storage(.gibibytes), symbol: "GiB", standalone: true, defaultTarget: "mib")
        add(["tib", "tebibyte", "tebibytes"], .storage(.tebibytes), symbol: "TiB", standalone: true, defaultTarget: "gib")
        add(["bit", "bits"], .storage(.bits), symbol: "bit", standalone: false, defaultTarget: "b")
        add(["kbit", "kilobit", "kilobits"], .storage(.kilobits), symbol: "kbit", standalone: false, defaultTarget: "kb")
        add(["mbit", "megabit", "megabits"], .storage(.megabits), symbol: "Mbit", standalone: false, defaultTarget: "mb")
        add(["gbit", "gigabit", "gigabits"], .storage(.gigabits), symbol: "Gbit", standalone: false, defaultTarget: "gb")

        // Energy
        add(["j", "joule", "joules", "焦耳"], .energy(.joules), symbol: "J", standalone: false, defaultTarget: "cal")
        add(["kj", "kilojoule", "kilojoules", "千焦"], .energy(.kilojoules), symbol: "kJ", standalone: true, defaultTarget: "kcal")
        add(["cal", "calorie", "calories", "卡路里"], .energy(.calories), symbol: "cal", standalone: false, defaultTarget: "j")
        add(["kcal", "kilocalorie", "kilocalories", "千卡", "大卡"], .energy(.kilocalories), symbol: "kcal", standalone: true, defaultTarget: "kj")
        add(["wh", "watt-hour", "watt hour"], .energy(unitWattHour), symbol: "Wh", standalone: false, defaultTarget: "kj")
        add(["kwh", "kilowatt-hour", "kilowatt hour", "千瓦时"], .energy(.kilowattHours), symbol: "kWh", standalone: true, defaultTarget: "kj")

        // Power
        add(["w", "watt", "watts", "瓦"], .power(.watts), symbol: "W", standalone: false, defaultTarget: "hp")
        add(["kw", "kilowatt", "kilowatts", "千瓦"], .power(.kilowatts), symbol: "kW", standalone: true, defaultTarget: "hp")
        add(["mw", "megawatt", "megawatts", "兆瓦"], .power(.megawatts), symbol: "MW", standalone: false, defaultTarget: "kw")
        add(["hp", "horsepower", "马力"], .power(.horsepower), symbol: "hp", standalone: true, defaultTarget: "kw")

        // Pressure
        add(["pa", "pascal", "pascals", "帕斯卡"], .pressure(.newtonsPerMetersSquared), symbol: "Pa", standalone: false, defaultTarget: "kpa")
        add(["kpa", "kilopascal", "kilopascals", "千帕"], .pressure(.kilopascals), symbol: "kPa", standalone: true, defaultTarget: "psi")
        add(["bar", "bars"], .pressure(.bars), symbol: "bar", standalone: false, defaultTarget: "psi")
        add(["mbar", "millibar", "millibars"], .pressure(.millibars), symbol: "mbar", standalone: true, defaultTarget: "kpa")
        add(["psi"], .pressure(.poundsForcePerSquareInch), symbol: "psi", standalone: true, defaultTarget: "bar")
        add(["atm", "atmosphere", "atmospheres", "大气压"], .pressure(unitAtmosphere), symbol: "atm", standalone: true, defaultTarget: "kpa")
        add(["mmhg"], .pressure(.millimetersOfMercury), symbol: "mmHg", standalone: true, defaultTarget: "kpa")

        return map
    }()

    /// Multi-word unit suffixes matched longest-first before single-word splitting.
    private static let multiWordUnitKeys: [String] = unitRegistry.keys
        .filter { $0.contains(" ") }
        .sorted { $0.count > $1.count }

    private static func resolveUnit(_ raw: String) -> UnitSpec? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return unitRegistry[key]
    }

    private static func evaluateUnit(_ input: String) -> ConversionResult? {
        // 1. Explicit `X fromUnit to|in|-> toUnit`
        for (lhs, rhs) in splitConversionCandidates(input) {
            guard let targetSpec = resolveUnit(rhs) else { continue }
            if let (value, sourceSpec) = parseUnitLHS(lhs, allowStandaloneOnly: false),
               sourceSpec.dimension.familyID == targetSpec.dimension.familyID {
                return buildUnitResult(value: value, from: sourceSpec, to: targetSpec)
            }
        }

        // 2. Smart single-unit shorthand (`72f`, `22c`, `100km`, `68kg`, `150lbs`, `2.5gb`)
        if let (value, sourceSpec) = parseUnitLHS(input, allowStandaloneOnly: true),
           let defaultKey = sourceSpec.defaultTargetKey,
           let targetSpec = unitRegistry[defaultKey] {
            return buildUnitResult(value: value, from: sourceSpec, to: targetSpec)
        }

        return nil
    }

    private static func parseUnitLHS(
        _ lhs: String,
        allowStandaloneOnly: Bool
    ) -> (value: Double, spec: UnitSpec)? {
        let trimmed = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Check multi-word suffixes (`fl oz`, `sq ft`, `nautical mile`, etc.)
        for multi in multiWordUnitKeys where lower.hasSuffix(multi) {
            let prefix = String(trimmed.dropLast(multi.count)).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty, let spec = unitRegistry[multi],
               (!allowStandaloneOnly || spec.allowStandalone),
               let val = evaluateNumericExpression(prefix) {
                return (val, spec)
            }
        }

        // 2. Check trailing unit token (`72f`, `72°f`, `100 km`, `5.5 lb`, `37摄氏度`, `50 公斤`)
        if let (exprPart, tokenPart) = splitTrailingToken(trimmed),
           let spec = resolveUnit(tokenPart),
           (!allowStandaloneOnly || spec.allowStandalone),
           let val = evaluateNumericExpression(exprPart) {
            // Guard against bare 1-letter `c`/`f` attached to non-temperature words or hex (`0xf` already handled by Calculator)
            if allowStandaloneOnly && (tokenPart.lowercased() == "c" || tokenPart.lowercased() == "f") {
                if exprPart.lowercased().hasPrefix("0x") { return nil }
            }
            return (val, spec)
        }

        // 3. Inline math with embedded unit (`100 km * 2` when an explicit target unit was provided)
        if !allowStandaloneOnly,
           let (val, spec) = parseEmbeddedTokenMath(trimmed, resolver: { tok in resolveUnit(tok) }) {
            return (val, spec)
        }

        return nil
    }

    private static func buildUnitResult(value: Double, from source: UnitSpec, to target: UnitSpec) -> ConversionResult? {
        guard value.isFinite else { return nil }
        let convertedValue: Double
        switch (source.dimension, target.dimension) {
        case let (.length(s), .length(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.mass(s), .mass(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.temperature(s), .temperature(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.volume(s), .volume(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.area(s), .area(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.speed(s), .speed(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.duration(s), .duration(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.storage(s), .storage(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.energy(s), .energy(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.power(s), .power(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        case let (.pressure(s), .pressure(t)):
            convertedValue = Measurement(value: value, unit: s).converted(to: t).value
        default:
            return nil
        }
        guard convertedValue.isFinite else { return nil }

        let srcStr = "\(formatCleanNumber(value)) \(source.displaySymbol)"
        let dstNum = formatCleanNumber(convertedValue, maxDecimals: 4)
        let formatted = "\(dstNum) \(target.displaySymbol)"
        let raw = formatRawDecimal(convertedValue, maxDecimals: 6)

        var details: [ConversionDetail] = [
            ConversionDetail(label: LauncherL10n.tr("From"), value: srcStr),
            ConversionDetail(label: LauncherL10n.tr("To"), value: formatted),
        ]
        // Add helpful cross-reference for temperature (Kelvin) or storage (IEC vs SI)
        if case let (.temperature(s), _) = (source.dimension, target.dimension) {
            let kelvin = Measurement(value: value, unit: s).converted(to: .kelvin).value
            if target.displaySymbol != "K" {
                details.append(ConversionDetail(label: LauncherL10n.tr("Kelvin"), value: "\(formatCleanNumber(kelvin, maxDecimals: 2)) K"))
            }
        } else if case let (.storage(s), _) = (source.dimension, target.dimension) {
            let bytes = Measurement(value: value, unit: s).converted(to: .bytes).value
            if target.displaySymbol != "GiB" && bytes >= 1024 * 1024 {
                let gib = Measurement(value: value, unit: s).converted(to: .gibibytes).value
                details.append(ConversionDetail(label: LauncherL10n.tr("Binary (GiB)"), value: "\(formatCleanNumber(gib, maxDecimals: 4)) GiB"))
            } else if target.displaySymbol != "B" {
                details.append(ConversionDetail(label: LauncherL10n.tr("Bytes"), value: "\(formatCleanNumber(bytes, maxDecimals: 0)) B"))
            }
        }

        return ConversionResult(
            category: .unit,
            inputExpression: "\(srcStr) → \(target.displaySymbol)",
            formattedValue: formatted,
            rawValue: raw,
            subtitle: "\(srcStr) = \(formatted)",
            rateOrMetaNote: source.dimension.familyID.capitalized,
            details: details
        )
    }

    // MARK: - Shared Parsing & Formatting Helpers

    private static let primaryConnectorUTF8: [[UInt8]] = [
        "->", "→", " into ", " to ", " as ", " 换算 ", " 换成 ", "换算成", "换算", "换成", "转成", "转为", "转", "到", "成", "="
    ].map { Array($0.utf8) }
    private static let inConnectorUTF8: [UInt8] = Array(" in ".utf8)

    private static func matchesASCIICaseInsensitive(
        _ needle: [UInt8],
        in buf: UnsafeBufferPointer<UInt8>,
        at pos: Int
    ) -> Bool {
        for k in 0..<needle.count {
            var hb = buf[pos + k]
            if hb >= 0x41 && hb <= 0x5A { hb &+= 0x20 }
            var nb = needle[k]
            if nb >= 0x41 && nb <= 0x5A { nb &+= 0x20 }
            if hb != nb { return false }
        }
        return true
    }

    private static func hasASCIICaseInsensitivePrefix(_ prefix: String, in haystack: String) -> String.Index? {
        var hay = haystack
        let prefixBytes = Array(prefix.utf8)
        let matched: Bool = hay.withUTF8 { buf in
            buf.count >= prefixBytes.count && matchesASCIICaseInsensitive(prefixBytes, in: buf, at: 0)
        }
        guard matched else { return nil }
        let idx = hay.utf8.index(hay.utf8.startIndex, offsetBy: prefixBytes.count)
        return idx.samePosition(in: hay)
    }

    private static func asciiCaseInsensitiveRange(
        of needleBytes: [UInt8],
        in haystack: String,
        from startIndex: String.Index
    ) -> Range<String.Index>? {
        guard !needleBytes.isEmpty else { return nil }
        var hay = haystack
        let startOffset = hay.utf8.distance(from: hay.utf8.startIndex, to: startIndex)
        let matchOffsets: (Int, Int)? = hay.withUTF8 { buf in
            let nCount = needleBytes.count
            guard buf.count >= nCount, startOffset <= buf.count - nCount else { return nil }
            let limit = buf.count - nCount
            for pos in startOffset...limit where matchesASCIICaseInsensitive(needleBytes, in: buf, at: pos) {
                return (pos, pos + nCount)
            }
            return nil
        }
        guard let (loOff, hiOff) = matchOffsets else { return nil }
        let loU8 = hay.utf8.index(hay.utf8.startIndex, offsetBy: loOff)
        let hiU8 = hay.utf8.index(hay.utf8.startIndex, offsetBy: hiOff)
        if let lo = loU8.samePosition(in: hay), let hi = hiU8.samePosition(in: hay) {
            return lo..<hi
        }
        return asciiCaseInsensitiveRange(of: needleBytes, in: hay, from: hay.utf8.index(after: loU8))
    }

    /// Generates `(lhs, rhs)` split candidates across English, symbolic, and CJK conversion connectors.
    private static func splitConversionCandidates(_ input: String) -> [(lhs: String, rhs: String)] {
        var hay = input
        var byteRanges: [(Int, Int)] = []

        hay.withUTF8 { buf in
            let count = buf.count
            // 1. Unambiguous connectors first
            for needle in primaryConnectorUTF8 {
                let nCount = needle.count
                guard nCount > 0, count >= nCount else { continue }
                let limit = count - nCount
                var pos = 0
                while pos <= limit {
                    if matchesASCIICaseInsensitive(needle, in: buf, at: pos) {
                        byteRanges.append((pos, pos + nCount))
                        pos += nCount
                    } else {
                        pos += 1
                    }
                }
            }

            // 2. `" in "` connector (advance by 1 byte so overlapping `"10 in in cm"` finds both positions; try last first!)
            let inCount = inConnectorUTF8.count
            if count >= inCount {
                var inOffsets: [(Int, Int)] = []
                for pos in 0...(count - inCount) where matchesASCIICaseInsensitive(inConnectorUTF8, in: buf, at: pos) {
                    inOffsets.append((pos, pos + inCount))
                }
                byteRanges.append(contentsOf: inOffsets.reversed())
            }
        }

        guard !byteRanges.isEmpty else { return [] }
        var results: [(String, String)] = []
        results.reserveCapacity(byteRanges.count)
        let utf8 = hay.utf8
        for (loOff, hiOff) in byteRanges {
            let loU8 = utf8.index(utf8.startIndex, offsetBy: loOff)
            let hiU8 = utf8.index(utf8.startIndex, offsetBy: hiOff)
            guard let lo = loU8.samePosition(in: hay),
                  let hi = hiU8.samePosition(in: hay) else {
                continue
            }
            let lhs = String(hay[..<lo]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rhs = String(hay[hi...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !lhs.isEmpty && !rhs.isEmpty {
                results.append((lhs, rhs))
            }
        }
        return results
    }

    /// Splits `"72f"`, `"72°f"`, `"100 km"`, `"2.5 gb"`, `"50 公斤"`, `"100 * 1.08 usd"` into `(numericOrMathPart, trailingUnitToken)`.
    private static func splitTrailingToken(_ raw: String) -> (expr: String, token: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // If whitespace separates the trailing token (`100 km`, `5.5 lb`, `100 * 1.08 usd`, `100 m/s`)
        if let lastSpace = trimmed.lastIndex(where: \.isWhitespace) {
            let expr = String(trimmed[..<lastSpace]).trimmingCharacters(in: .whitespaces)
            let token = String(trimmed[trimmed.index(after: lastSpace)...]).trimmingCharacters(in: .whitespaces)
            if !expr.isEmpty && !token.isEmpty {
                return (expr, token)
            }
        }

        // Attached suffix (`72f`, `72°f`, `-40°c`, `100km`, `2.5gb`, `37摄氏度`, `100m²`, `100ft2`)
        let chars = Array(trimmed)
        var i = 0
        if i < chars.count && (chars[i] == "+" || chars[i] == "-" || chars[i] == "−") {
            i += 1
        }
        var seenDigit = false
        var seenDot = false
        while i < chars.count {
            let c = chars[i]
            if c.isNumber || c == "," || c == "_" {
                seenDigit = true
                i += 1
            } else if c == ".", !seenDot {
                seenDot = true
                i += 1
            } else {
                break
            }
        }
        guard seenDigit && i < chars.count else { return nil }
        let expr = String(chars[0..<i])
        let token = String(chars[i...]).trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else { return nil }
        return (expr, token)
    }

    /// Supports expressions like `"100 usd * 1.08"` or `"50 km + 10"` where a single unit/currency token sits inside a math expression.
    private static func parseEmbeddedTokenMath<T>(
        _ raw: String,
        resolver: (String) -> T?
    ) -> (value: Double, resolved: T)? {
        // Only engage when math operators are present so we never do unnecessary scans
        guard raw.contains(where: { "+-*/^()%×÷".contains($0) }) else { return nil }
        let calcReserved: Set<String> = ["pi", "e", "sqrt", "abs", "sin", "cos", "tan", "log", "log10", "ln", "round", "floor", "ceil", "mod", "hex", "bin"]

        let parts = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        for idx in parts.indices {
            let tok = parts[idx]
            let lower = tok.lowercased()
            if calcReserved.contains(lower) { continue }
            if let resolved = resolver(tok) {
                var remaining = parts
                remaining.remove(at: idx)
                let mathExpr = remaining.joined(separator: " ")
                if let val = evaluateNumericExpression(mathExpr) {
                    return (val, resolved)
                }
            } else if let split = splitTrailingToken(tok),
                      !calcReserved.contains(split.token.lowercased()),
                      let resolved = resolver(split.token) {
                var remaining = parts
                remaining[idx] = split.expr
                let mathExpr = remaining.joined(separator: " ")
                if let val = evaluateNumericExpression(mathExpr) {
                    return (val, resolved)
                }
            }
        }
        return nil
    }

    /// Evaluates either a plain decimal number (`1,234.56`, `-40`) or a pure arithmetic expression (`100 * 1.08`, `(50 + 25)`).
    private static func evaluateNumericExpression(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cleanNum = trimmed
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "−", with: "-")
        if let direct = Double(cleanNum), direct.isFinite {
            return direct
        }
        if let calc = Calculator.evaluate("= " + trimmed), calc.numericValue.isFinite {
            return calc.numericValue
        }
        return nil
    }

    private static func parseSignedInteger(_ raw: String) -> Int64? {
        let clean = raw.replacingOccurrences(of: "_", with: "").trimmingCharacters(in: .whitespaces)
        return Int64(clean)
    }

    private static func splitLeadingNumberAndLetters(_ token: String) -> (number: String, letters: String)? {
        let chars = Array(token)
        var i = 0
        while i < chars.count && chars[i].isNumber { i += 1 }
        guard i > 0 && i < chars.count else { return nil }
        return (String(chars[0..<i]), String(chars[i...]))
    }

    private static func formatCleanNumber(_ value: Double, maxDecimals: Int = 2) -> String {
        if abs(value) < 1e-12 { return "0" }
        let rounded = value.rounded()
        let effectiveMax: Int
        if abs(value - rounded) < 1e-9 && abs(rounded) < 1e15 {
            effectiveMax = 0
        } else if abs(value) < 0.01 {
            effectiveMax = max(maxDecimals, 6)
        } else {
            effectiveMax = maxDecimals
        }
        return CachedFormatters.formatNumber(
            NSNumber(value: value),
            style: .decimal,
            minFractionDigits: 0,
            maxFractionDigits: effectiveMax,
            usesGroupingSeparator: abs(value) >= 1000,
            locale: Locale(identifier: "en_US_POSIX")
        ) ?? String(format: "%.4g", value)
    }

    private static func formatRawDecimal(_ value: Double, maxDecimals: Int) -> String {
        if abs(value) < 1e-12 { return "0" }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-9 && abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }
        return CachedFormatters.formatNumber(
            NSNumber(value: value),
            style: .decimal,
            minFractionDigits: 0,
            maxFractionDigits: maxDecimals,
            usesGroupingSeparator: false,
            locale: Locale(identifier: "en_US_POSIX")
        ) ?? String(format: "%.6g", value)
    }

    private static func formatISO8601UTC(_ date: Date, includeMillis: Bool = false) -> String {
        CachedFormatters.formatISO8601UTC(date, includeMillis: includeMillis)
    }

    private static func formatISODate(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "yyyy-MM-dd", timeZone: timeZone)
    }

    private static func formatMediumDate(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "MMM d, yyyy", timeZone: timeZone)
    }

    private static func formatMediumDateWithWeekday(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "EEE, MMM d, yyyy", timeZone: timeZone)
    }

    private static func formatWeekdayMonthDay(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "EEE, MMM d", timeZone: timeZone)
    }

    private static func formatFullDateTime(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "yyyy-MM-dd HH:mm:ss", timeZone: timeZone)
    }

    private static func formatClockTime(_ date: Date, timeZone: TimeZone) -> String {
        CachedFormatters.formatDate(date, format: "HH:mm", timeZone: timeZone)
    }

    private static func timeZoneShortLabel(_ tz: TimeZone, at date: Date) -> String {
        if let abbrev = tz.abbreviation(for: date), !abbrev.isEmpty {
            return abbrev
        }
        return formatUTCOffset(tz.secondsFromGMT(for: date))
    }

    private static func formatUTCOffset(_ seconds: Int) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let absSec = abs(seconds)
        let hours = absSec / 3600
        let mins = (absSec % 3600) / 60
        if mins == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, mins)
    }

    private static func formatHourDelta(_ hours: Double) -> String {
        if abs(hours) < 1e-6 { return "same time" }
        let sign = hours > 0 ? "+" : "-"
        let absH = abs(hours)
        let whole = Int(absH)
        let mins = Int(((absH - Double(whole)) * 60).rounded())
        if mins == 0 {
            return "\(sign)\(whole)h"
        }
        return "\(sign)\(whole)h \(mins)m"
    }

    private static func formatRelativeDelta(from now: Date, to target: Date) -> String {
        let delta = target.timeIntervalSince(now)
        let absSec = abs(delta)
        let suffix = delta >= 0 ? "from now" : "ago"
        if absSec < 60 { return "just now" }
        if absSec < 3600 {
            let m = Int((absSec / 60).rounded())
            return "\(m)m \(suffix)"
        }
        if absSec < 86_400 {
            let h = Int((absSec / 3600).rounded())
            return "\(h)h \(suffix)"
        }
        let d = Int((absSec / 86_400).rounded())
        if d < 365 {
            return "\(d)d \(suffix)"
        }
        let y = Double(d) / 365.25
        return String(format: "%.1fy %@", y, suffix)
    }
}
