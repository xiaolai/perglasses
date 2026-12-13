import Foundation
import Testing
@testable import PerglassesLauncher

@Suite("I18n Catalog, Locale Formatters & RTL Support")
struct LocalizationCompletenessTests {
    private static func repoRoot() -> URL {
        // Tests/PerglassesLauncherTests/LocalizationCompletenessTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct CatalogFile: Decodable {
        let sourceLanguage: String
        let version: String
        let strings: [String: Entry]

        struct Entry: Decodable {
            let localizations: [String: Localization]?
        }

        struct Localization: Decodable {
            let stringUnit: StringUnit?
        }

        struct StringUnit: Decodable {
            let state: String?
            let value: String?
        }
    }

    @Test("Localizable.xcstrings has 100% key coverage across all 9 locales with zero format mismatches")
    func catalogHasCompleteNineLocaleCoverage() throws {
        let root = Self.repoRoot()
        let catalogURL = root.appendingPathComponent("Sources/PerglassesApp/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let catalog = try JSONDecoder().decode(CatalogFile.self, from: data)

        #expect(catalog.sourceLanguage == "en")
        #expect(catalog.strings.count >= 500)

        // Verify all 9 Tier-1 locales are present, non-empty, and format-specifier parity holds
        var missingCount = 0
        var emptyCount = 0
        var specifierMismatches: [String] = []

        for (key, entry) in catalog.strings {
            let expectedSpecs = LocalizationCatalogValidator.canonicalSpecifierSignature(in: key)
            let locs = entry.localizations ?? [:]
            for locale in RTLTextSupport.tier1Locales {
                guard let unit = locs[locale]?.stringUnit, let value = unit.value else {
                    missingCount += 1
                    continue
                }
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyCount += 1
                    continue
                }
                let actualSpecs = LocalizationCatalogValidator.canonicalSpecifierSignature(in: value)
                if actualSpecs != expectedSpecs {
                    specifierMismatches.append("[\(locale)] \(key) -> \(value)")
                }
            }
        }

        #expect(missingCount == 0, "Expected 0 missing translations across 9 locales")
        #expect(emptyCount == 0, "Expected 0 empty translations across 9 locales")
        #expect(specifierMismatches.isEmpty, "Format specifier mismatches: \(specifierMismatches.prefix(5))")

        // Verify every L10n.tr / L10n.fmt / LauncherL10n.tr / LauncherL10n.fmt literal in PerglassesApp & PerglassesLauncher exists in the catalog
        let scanDirs = [
            root.appendingPathComponent("Sources/PerglassesApp"),
            root.appendingPathComponent("Sources/PerglassesLauncher"),
        ]
        let regex = try NSRegularExpression(pattern: #"(?:L10n|LauncherL10n)\.(?:tr|fmt)\(\s*"((?:[^"\\]|\\.)*)""#)
        var missingCodeKeys: [String] = []

        for dir in scanDirs {
            if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
                for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                    let source = try String(contentsOf: fileURL, encoding: .utf8)
                    let nsRange = NSRange(source.startIndex..<source.endIndex, in: source)
                    for match in regex.matches(in: source, range: nsRange) {
                        guard let keyRange = Range(match.range(at: 1), in: source) else { continue }
                        let raw = String(source[keyRange])
                        let decoded = raw
                            .replacingOccurrences(of: "\\\"", with: "\"")
                            .replacingOccurrences(of: "\\n", with: "\n")
                            .replacingOccurrences(of: "\\t", with: "\t")
                            .replacingOccurrences(of: "\\\\", with: "\\")
                        if catalog.strings[decoded] == nil {
                            missingCodeKeys.append(decoded)
                        }
                    }
                }
            }
        }
        #expect(missingCodeKeys.isEmpty, "Code keys missing from catalog: \(missingCodeKeys.prefix(5))")
    }

    @Test("Info.plist declares all 9 Tier-1 locales in CFBundleLocalizations")
    func infoPlistDeclaresAllTier1Locales() throws {
        let plistURL = Self.repoRoot().appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let declared = raw?["CFBundleLocalizations"] as? [String] ?? []
        for locale in RTLTextSupport.tier1Locales {
            #expect(declared.contains(locale), "Info.plist missing locale \(locale)")
        }
    }

    @Test("RTLTextSupport detects RTL locales and isolates LTR technical strings")
    func rtlSupportAndIsolation() {
        #expect(RTLTextSupport.isRightToLeft(Locale(identifier: "ar")))
        #expect(RTLTextSupport.isRightToLeft(Locale(identifier: "ar_SA")))
        #expect(RTLTextSupport.isRightToLeft(Locale(identifier: "he")))
        #expect(!RTLTextSupport.isRightToLeft(Locale(identifier: "en_US")))
        #expect(!RTLTextSupport.isRightToLeft(Locale(identifier: "zh-Hans")))
        #expect(!RTLTextSupport.isRightToLeft(Locale(identifier: "ja")))

        let isolated = RTLTextSupport.isolateLTR("~/Downloads/report.pdf")
        #expect(isolated.hasPrefix(RTLTextSupport.lri))
        #expect(isolated.hasSuffix(RTLTextSupport.pdi))
        #expect(RTLTextSupport.isolateLTR(isolated) == isolated)

        #expect(RTLTextSupport.shouldPinLTR("~/Documents/spec.md"))
        #expect(RTLTextSupport.shouldPinLTR("/Applications/Notes.app"))
        #expect(RTLTextSupport.shouldPinLTR("https://example.com/path"))
        #expect(RTLTextSupport.shouldPinLTR("⌃⌥⌘C"))
        #expect(RTLTextSupport.shouldPinLTR("⌘Space"))
        #expect(!RTLTextSupport.shouldPinLTR("Search files"))

        #expect(RTLTextSupport.containsRTLScript("البحث السريع"))
        #expect(!RTLTextSupport.containsRTLScript("Quick Search"))
    }

    @Test("LocalizationCatalogValidator handles standard, positional, and escaped specifiers")
    func formatSpecifierValidation() {
        #expect(LocalizationCatalogValidator.formatSpecifiers(in: "%@ of %@ (%lld%%)") == ["%@", "%@", "%lld"])
        #expect(
            LocalizationCatalogValidator.canonicalSpecifierSignature(in: "%@ files in %@")
                == LocalizationCatalogValidator.canonicalSpecifierSignature(in: "%2$@ 中有 %1$@ 个文件")
        )
        #expect(LocalizationCatalogValidator.formatSpecifiers(in: "100%% ready").isEmpty)
    }

    @Test("LocaleFormatters formats file sizes, counts, durations, and dates across locales")
    func localeFormattersWorkAcrossLocales() {
        let de = Locale(identifier: "de_DE")
        let en = Locale(identifier: "en_US")
        let ja = Locale(identifier: "ja_JP")
        let ar = Locale(identifier: "ar_SA")

        #expect(!LocaleFormatters.byteCount(1_536_000).isEmpty)
        #expect(!LocaleFormatters.roughByteCount(1_536_000).isEmpty)
        #expect(LocaleFormatters.integer(12_345, locale: en) == "12,345")
        #expect(LocaleFormatters.integer(12_345, locale: de) == "12.345")
        #expect(!LocaleFormatters.percent(0.75, locale: en).isEmpty)
        #expect(LocaleFormatters.converterValue(12.5, unitSymbol: "km", locale: de) == "12,5 km")
        #expect(LocaleFormatters.converterValue(12.5, unitSymbol: "km", locale: en) == "12.5 km")
        #expect(!LocaleFormatters.roughDuration(45, locale: ja).isEmpty)
        #expect(!LocaleFormatters.roughDuration(240, locale: ar).isEmpty)
        #expect(!LocaleFormatters.abbreviatedDate(Date(timeIntervalSince1970: 1_700_000_000), locale: ja).isEmpty)
        #expect(!LocaleFormatters.shortTime(Date(timeIntervalSince1970: 1_700_000_000), locale: de).isEmpty)
        #expect(!LocaleFormatters.relativeDate(Date().addingTimeInterval(-3600), locale: ar).isEmpty)
    }
}
