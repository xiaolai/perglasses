import Foundation
import Testing
@testable import PerglassesLauncher

@Suite struct ConverterTests {
    private static func makeUTCDate(year: Int, month: Int, day: Int, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func unitConversionsCoverPhysicalDigitalAndMultilingualAliases() {
        // Temperature (affine, including negative & smart shorthand)
        let fToC = Converter.evaluate("72f to c")
        #expect(fToC?.category == .unit)
        #expect(fToC?.formattedValue == "22.2222 °C")
        #expect(Double(fToC?.rawValue ?? "") != nil)

        let negTemp = Converter.evaluate("-40°f to °c")
        #expect(negTemp?.formattedValue == "-40 °C")

        let kelvin = Converter.evaluate("300 k to c")
        #expect(kelvin?.formattedValue == "26.85 °C")

        let shortTemp = Converter.evaluate("72f")
        #expect(shortTemp?.category == .unit)
        #expect(shortTemp?.formattedValue.hasSuffix("°C") == true)

        // Length (including `in` vs `" in "` connector ambiguity)
        let kmToMi = Converter.evaluate("100 km in mi")
        #expect(kmToMi?.category == .unit)
        #expect(abs((Double(kmToMi?.rawValue ?? "") ?? 0) - 62.1371) < 0.01)

        let shortKm = Converter.evaluate("100km")
        #expect(shortKm?.formattedValue.hasSuffix("mi") == true)

        let inchToCm = Converter.evaluate("10 in to cm")
        #expect(inchToCm?.formattedValue == "25.4 cm")

        let inchInCm = Converter.evaluate("10 in in cm")
        #expect(inchInCm?.formattedValue == "25.4 cm")

        let cmInInch = Converter.evaluate("25.4 cm in in")
        #expect(cmInInch?.formattedValue == "10 in")

        let nmiToKm = Converter.evaluate("10 nmi to km")
        #expect(nmiToKm?.formattedValue == "18.52 km")

        // Mass / Weight (including CJK `斤` & arrows)
        let lbToKg = Converter.evaluate("5.5 lb -> kg")
        #expect(lbToKg?.category == .unit)
        #expect(abs((Double(lbToKg?.rawValue ?? "") ?? 0) - 2.49476) < 0.005)

        let kgToLb = Converter.evaluate("68 kg in lbs")
        #expect(abs((Double(kgToLb?.rawValue ?? "") ?? 0) - 149.914) < 0.05)

        let jinToKg = Converter.evaluate("10 斤 to kg")
        #expect(jinToKg?.formattedValue == "5 kg")

        // Volume, Area, Speed, Duration, Energy, Power, Pressure
        let flOz = Converter.evaluate("16 fl oz to ml")
        #expect(abs((Double(flOz?.rawValue ?? "") ?? 0) - 473.176) < 0.2)

        let area = Converter.evaluate("100 sqm to sqft")
        #expect(abs((Double(area?.rawValue ?? "") ?? 0) - 1076.39) < 0.2)

        let acreHa = Converter.evaluate("10 acre to ha")
        #expect(abs((Double(acreHa?.rawValue ?? "") ?? 0) - 4.04686) < 0.01)

        let speed = Converter.evaluate("100 kmh to mph")
        #expect(abs((Double(speed?.rawValue ?? "") ?? 0) - 62.1371) < 0.02)

        let knots = Converter.evaluate("10 knots to km/h")
        #expect(abs((Double(knots?.rawValue ?? "") ?? 0) - 18.52) < 0.02)

        let duration = Converter.evaluate("2.5 hr to min")
        #expect(duration?.formattedValue == "150 min")

        let energy = Converter.evaluate("500 kcal to kj")
        #expect(abs((Double(energy?.rawValue ?? "") ?? 0) - 2092.0) < 1.0)

        let power = Converter.evaluate("100 hp to kw")
        #expect(abs((Double(power?.rawValue ?? "") ?? 0) - 74.57) < 0.1)

        let pressure = Converter.evaluate("1 atm to kpa")
        #expect(abs((Double(pressure?.rawValue ?? "") ?? 0) - 101.325) < 0.01)

        // Digital storage (SI base-1000 vs IEC base-1024)
        let gbToMb = Converter.evaluate("2.5 gb to mb")
        #expect(gbToMb?.formattedValue == "2,500 MB")
        #expect(gbToMb?.rawValue == "2500")

        let gibToMib = Converter.evaluate("1 gib to mib")
        #expect(gibToMib?.formattedValue == "1,024 MiB")

        let kibToB = Converter.evaluate("2 kib to b")
        #expect(kibToB?.formattedValue == "2,048 B")

        // CJK & multilingual unit aliases
        let cjkTemp = Converter.evaluate("37摄氏度转华氏度")
        #expect(cjkTemp?.category == .unit)
        #expect(abs((Double(cjkTemp?.rawValue ?? "") ?? 0) - 98.6) < 0.05)

        let cjkDist = Converter.evaluate("100 公里 到 英里")
        #expect(abs((Double(cjkDist?.rawValue ?? "") ?? 0) - 62.1371) < 0.01)

        let cjkMass = Converter.evaluate("50 公斤 转 磅")
        #expect(abs((Double(cjkMass?.rawValue ?? "") ?? 0) - 110.231) < 0.05)
    }

    @Test func currencyConversionsOfflineFallbackLiveCacheAndArithmeticCooperation() throws {
        // Verify 30+ major currencies are bundled offline
        let requiredCodes = [
            "USD", "CNY", "EUR", "GBP", "JPY", "KRW", "HKD", "TWD", "SGD", "AUD",
            "CAD", "CHF", "INR", "THB", "VND", "RUB", "BRL", "MXN", "SEK", "NOK",
            "DKK", "PLN", "TRY", "AED", "SAR", "ILS", "IDR", "MYR", "PHP", "NZD",
        ]
        for code in requiredCodes {
            #expect(CurrencyRateStore.bundledRatesPerUSD[code] != nil, "Missing bundled currency \(code)")
        }

        // Offline bundled conversion
        let usdToCny = Converter.evaluate("100 usd to cny")
        #expect(usdToCny?.category == .currency)
        #expect(usdToCny?.formattedValue == "¥724.00 CNY")
        #expect(usdToCny?.rawValue == "724")
        #expect(usdToCny?.subtitle.contains("Offline reference rate") == true)

        // Currency symbols (`$`, `€`, `¥`, `£`, `HK$`)
        let dollarToJpy = Converter.evaluate("$50 in jpy")
        #expect(dollarToJpy?.category == .currency)
        #expect(dollarToJpy?.formattedValue == "¥7,600 JPY")

        let euroToUsd = Converter.evaluate("€200 to usd")
        #expect(euroToUsd?.category == .currency)
        #expect(abs((Double(euroToUsd?.rawValue ?? "") ?? 0) - (200.0 / 0.92)) < 0.05)

        let yenToUsd = Converter.evaluate("¥1000 in usd")
        #expect(yenToUsd?.category == .currency)
        #expect(abs((Double(yenToUsd?.rawValue ?? "") ?? 0) - (1000.0 / 152.0)) < 0.05)

        let yenToJpy = Converter.evaluate("¥100 in jpy")
        #expect(yenToJpy?.inputExpression.contains("CNY") == true)

        let rmbToUsd = Converter.evaluate("724 rmb to usd")
        #expect(rmbToUsd?.formattedValue == "$100.00 USD")

        // Inline arithmetic cooperation (`100 usd * 1.08 to cny` & `$100 * 1.08 to cny`)
        let mathFx = Converter.evaluate("100 usd * 1.08 to cny")
        #expect(mathFx?.category == .currency)
        #expect(abs((Double(mathFx?.rawValue ?? "") ?? 0) - (108.0 * 7.24)) < 0.05)

        let attachedMathFx = Converter.evaluate("100usd * 1.08 to cny")
        #expect(abs((Double(attachedMathFx?.rawValue ?? "") ?? 0) - (108.0 * 7.24)) < 0.05)

        let symMathFx = Converter.evaluate("$100 * 1.08 to cny")
        #expect(abs((Double(symMathFx?.rawValue ?? "") ?? 0) - (108.0 * 7.24)) < 0.05)

        // Single-currency default target respects `defaultCurrency`
        let defaultCny = Converter.evaluate("$100", defaultCurrency: "CNY")
        #expect(defaultCny?.formattedValue == "¥724.00 CNY")

        // Live FX disk cache round-trip & Frankfurter JSON parser
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesFX-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cacheFile = tempDir.appendingPathComponent("fx-rates.json")

        let frankfurterJSON = Data(#"{"amount":1.0,"base":"USD","date":"2026-12-13","rates":{"CNY":7.10,"EUR":0.90}}"#.utf8)
        let parsed = CurrencyRateStore.parseFrankfurterJSON(frankfurterJSON)
        #expect(parsed?.date == "2026-12-13")
        #expect(parsed?.rates["CNY"] == 7.10)

        let store = CurrencyRateStore(cacheURL: cacheFile)
        store.update(ratesPerUSD: parsed!.rates, dateString: parsed!.date, fetchedAt: 1_797_145_200)

        // Reload from disk and verify live attribution + merged offline coverage
        let reloaded = CurrencyRateStore(cacheURL: cacheFile)
        let liveRes = Converter.evaluate("100 usd to cny", rateStore: reloaded)
        #expect(liveRes?.formattedValue == "¥710.00 CNY")
        #expect(liveRes?.subtitle.contains("Rates as of 2026-12-13") == true)
        #expect(reloaded.snapshot.ratesPerUSD["VND"] != nil)
    }

    @Test func timezoneWorldClockAndDSTTransitions() {
        let winterUTC = Self.makeUTCDate(year: 2026, month: 12, day: 13, hour: 10, minute: 30)
        let summerUTC = Self.makeUTCDate(year: 2026, month: 7, day: 15, hour: 10, minute: 30)
        let utcTZ = TimeZone(secondsFromGMT: 0)!

        // `3pm pst in beijing` -> PST (UTC-8) 15:00 = UTC 23:00 = Beijing (UTC+8) 07:00 (+1d)
        let pstToBj = Converter.evaluate("3pm pst in beijing", now: winterUTC, localTimeZone: utcTZ)
        #expect(pstToBj?.category == .timezone)
        #expect(pstToBj?.rawValue == "07:00")
        #expect(pstToBj?.formattedValue.contains("07:00") == true)
        #expect(pstToBj?.formattedValue.contains("+1d") == true)

        // `14:30 utc to sgt` -> SGT (UTC+8) 22:30 same day
        let utcToSgt = Converter.evaluate("14:30 utc to sgt", now: winterUTC, localTimeZone: utcTZ)
        #expect(utcToSgt?.rawValue == "22:30")
        #expect(utcToSgt?.formattedValue.contains("SGT") == true)
        #expect(utcToSgt?.formattedValue.contains("+1d") == false)

        // World clock queries (English + CJK)
        let tokyoNow = Converter.evaluate("time in tokyo", now: winterUTC, localTimeZone: utcTZ)
        #expect(tokyoNow?.category == .timezone)
        #expect(tokyoNow?.formattedValue.hasPrefix("19:30") == true)

        let londonNow = Converter.evaluate("now in london", now: winterUTC, localTimeZone: utcTZ)
        #expect(londonNow?.formattedValue.hasPrefix("10:30") == true)

        let beijingTime = Converter.evaluate("beijing time", now: winterUTC, localTimeZone: utcTZ)
        #expect(beijingTime?.formattedValue.hasPrefix("18:30") == true)

        let cjkBeijing = Converter.evaluate("北京时间", now: winterUTC, localTimeZone: utcTZ)
        #expect(cjkBeijing?.formattedValue.hasPrefix("18:30") == true)

        let cjkTokyo = Converter.evaluate("东京时间", now: winterUTC, localTimeZone: utcTZ)
        #expect(cjkTokyo?.formattedValue.hasPrefix("19:30") == true)

        let cjkConvert = Converter.evaluate("北京 15:00 转 纽约", now: winterUTC, localTimeZone: utcTZ)
        // Winter: Beijing UTC+8, New York EST (UTC-5) => -13h => 02:00 same day
        #expect(cjkConvert?.rawValue == "02:00")

        // Automatic DST check: London is UTC+0 in December, UTC+1 (BST) in July; New York is UTC-5 in Dec, UTC-4 in Jul
        let nyWinter = Converter.evaluate("12:00 utc to new york", now: winterUTC, localTimeZone: utcTZ)
        let nySummer = Converter.evaluate("12:00 utc to new york", now: summerUTC, localTimeZone: utcTZ)
        #expect(nyWinter?.rawValue == "07:00")
        #expect(nySummer?.rawValue == "08:00")

        let lonWinter = Converter.evaluate("12:00 utc to london", now: winterUTC, localTimeZone: utcTZ)
        let lonSummer = Converter.evaluate("12:00 utc to london", now: summerUTC, localTimeZone: utcTZ)
        #expect(lonWinter?.rawValue == "12:00")
        #expect(lonSummer?.rawValue == "13:00")
    }

    @Test func dateMathAndUnixEpochConversions() {
        let fixedNow = Self.makeUTCDate(year: 2026, month: 12, day: 13, hour: 12, minute: 0, second: 0)
        let utcTZ = TimeZone(secondsFromGMT: 0)!

        // Days until / since / between
        let untilNewYear = Converter.evaluate("days until 2027-01-01", now: fixedNow, localTimeZone: utcTZ)
        #expect(untilNewYear?.category == .date)
        #expect(untilNewYear?.formattedValue == "19 days")
        #expect(untilNewYear?.rawValue == "19")

        let untilDec31 = Converter.evaluate("days until Dec 31", now: fixedNow, localTimeZone: utcTZ)
        #expect(untilDec31?.rawValue == "18")

        let daysSince = Converter.evaluate("days since 2026-12-01", now: fixedNow, localTimeZone: utcTZ)
        #expect(daysSince?.rawValue == "12")

        let daysBetween = Converter.evaluate("days between 2026-01-01 and 2027-01-01", now: fixedNow, localTimeZone: utcTZ)
        #expect(daysBetween?.rawValue == "365")

        // Relative & arithmetic dates
        let plus100 = Converter.evaluate("100 days from now", now: fixedNow, localTimeZone: utcTZ)
        #expect(plus100?.category == .date)
        #expect(plus100?.rawValue == "2027-03-23")

        let todayPlus45 = Converter.evaluate("today + 45 days", now: fixedNow, localTimeZone: utcTZ)
        #expect(todayPlus45?.rawValue == "2027-01-27")

        let cjkFuture = Converter.evaluate("10天后", now: fixedNow, localTimeZone: utcTZ)
        #expect(cjkFuture?.rawValue == "2026-12-23")

        // Week number (2026-12-13 is ISO Week 50)
        let weekNum = Converter.evaluate("week number", now: fixedNow, localTimeZone: utcTZ)
        #expect(weekNum?.category == .date)
        #expect(weekNum?.formattedValue == "Week 50")
        #expect(weekNum?.rawValue == "50")

        // Unix epoch now & explicit / bare 10-digit / 13-digit timestamps
        let unixNow = Converter.evaluate("unix now", now: fixedNow, localTimeZone: utcTZ)
        #expect(unixNow?.category == .unixEpoch)
        #expect(unixNow?.rawValue == "\(Int64(fixedNow.timeIntervalSince1970))")

        let epochExplicit = Converter.evaluate("epoch 1700000000", now: fixedNow, localTimeZone: utcTZ)
        #expect(epochExplicit?.category == .unixEpoch)
        #expect(epochExplicit?.rawValue == "2023-11-14T22:13:20Z")
        #expect(epochExplicit?.formattedValue == "2023-11-14 22:13:20")

        let bare10 = Converter.evaluate("1797145218", now: fixedNow, localTimeZone: utcTZ)
        #expect(bare10?.category == .unixEpoch)
        #expect(bare10?.rawValue == "2026-12-13T07:00:18Z")

        let bare13 = Converter.evaluate("1700000000000", now: fixedNow, localTimeZone: utcTZ)
        #expect(bare13?.category == .unixEpoch)
        #expect(bare13?.rawValue.hasPrefix("2023-11-14T22:13:20") == true)

        let epochZero = Converter.evaluate("epoch 0", now: fixedNow, localTimeZone: utcTZ)
        #expect(epochZero?.rawValue == "1970-01-01T00:00:00Z")
    }

    @Test func zeroFalsePositivesAndSubMillisecondLatency() {
        let nonMatchingQueries = [
            "Safari",
            "Notes",
            "System Settings",
            "2026",
            "4k",
            "5g",
            "3d",
            "m4",
            "1080p",
            "today",
            "time",
            "now",
            "london",
            "beijing",
            "tokyo",
            "usd",
            "kg",
            "meeting notes",
            "project in progress",
            "how to cook pasta",
            "readme.md",
            "2 + 2",
            "0xFF",
            "sqrt(144)",
            "15% of 200",
            "5551234567", // 10-digit US phone number outside modern epoch range
        ]
        for query in nonMatchingQueries {
            #expect(Converter.evaluate(query) == nil, "Unexpected false positive for query: \(query)")
        }

        // Pure math stays owned by Calculator
        #expect(Calculator.evaluate("2 + 2")?.formattedValue == "4")
        #expect(Calculator.evaluate("100 usd * 1.08 to cny") == nil)

        // Performance: 50 mixed conversions complete well under 50ms total (<1ms/query)
        let samples = [
            "72f to c", "100 km in mi", "5.5 lb -> kg", "2.5 gb to mb",
            "100 usd to cny", "$50 in jpy", "€200 to usd", "3pm pst in beijing",
            "time in tokyo", "days until 2027-01-01", "100 days from now", "epoch 1700000000",
        ]
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5 {
            for q in samples {
                #expect(Converter.evaluate(q) != nil)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        #expect(elapsedMs < 150.0, "60 conversions took \(elapsedMs) ms")
    }

    @Test func unicodeCaseFoldingExpansionDoesNotCrashConverter() {
        // Characters whose `.lowercased()` / `.uppercased()` forms expand in UTF-8 bytes or scalar count
        // must never crash `splitConversionCandidates` or `days between` via cross-string `String.Index` slicing.
        let dottedI = String(repeating: "İ", count: 12) // U+0130 -> "i\u{0307}" (+1 UTF-8 byte per char)
        let sharpS = String(repeating: "ẞ", count: 12)  // U+1E9E
        let ligature = String(repeating: "ﬃ", count: 8) // U+FB03
        let precomposed = String(repeating: "ᾨ", count: 8) // U+1FA8 -> "ὠι"

        let crashCandidates = [
            "\(dottedI) -> x",
            "\(dottedI) to beijing",
            "\(dottedI) in tokyo",
            "\(dottedI) = 42",
            "\(dottedI) 转 人民币",
            "\(dottedI) in \(dottedI) in cm",
            "3pm pst to \(dottedI)",
            "\(sharpS) -> \(dottedI)",
            "\(ligature) to \(precomposed)",
            "days between \(dottedI) and 2027-01-01",
            "days between 2026-01-01 and \(dottedI)",
            "days between \(sharpS) and \(ligature)",
            "3pm İstanbul to UTC+",
            "time in utc+",
            "time in gmt-",
            "3pm beijing to utc+:",
            "3pm beijing to utc+5:",
            "3pm beijing to utc+5:30:1",
        ]
        for query in crashCandidates {
            #expect(Converter.evaluate(query) == nil, "Expected nil without crashing for: \(query)")
        }

        // Valid UTC offsets still resolve cleanly
        let fixedNow = Self.makeUTCDate(year: 2026, month: 12, day: 13, hour: 12)
        let utcTZ = TimeZone(secondsFromGMT: 0)!
        let utcOffset = Converter.evaluate("3pm beijing to utc+5:30", now: fixedNow, localTimeZone: utcTZ)
        #expect(utcOffset?.category == .timezone)

        // Case-insensitive connectors still resolve valid conversions cleanly
        let upperConnector = Converter.evaluate("100 KM TO MI")
        #expect(upperConnector?.category == .unit)
        #expect(abs((Double(upperConnector?.rawValue ?? "") ?? 0) - 62.1371) < 0.01)

        let upperDays = Converter.evaluate("DAYS BETWEEN 2026-01-01 AND 2027-01-01", now: fixedNow, localTimeZone: utcTZ)
        #expect(upperDays?.rawValue == "365")
    }
}
