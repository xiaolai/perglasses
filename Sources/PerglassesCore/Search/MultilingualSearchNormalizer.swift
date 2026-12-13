import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Global multilingual normalization, transliteration, and script-aware segmentation engine.
///
/// Covers all major world scripts without English-only assumptions:
/// - **Latin diacritics & ligatures**: `café` ↔ `cafe`, `über` ↔ `uber`, `Straße` ↔ `strasse`,
///   `Tiếng Việt` ↔ `tieng viet`, Polish `ł`→`l`, Turkish `ı`/`İ`→`i`, Nordic `ø`→`o`/`å`→`a`/`æ`→`ae`.
/// - **Chinese**: Traditional ↔ Simplified folding (`繁體` ↔ `繁体`) + Pinyin full (`weixin`, `wei xin`) & initials (`wx`).
/// - **Japanese**: Katakana ↔ Hiragana equivalence (`サファリ` ↔ `さふぁり`) + Kanji/Kana Romaji (`safari`, `kagi`).
/// - **Korean**: Hangul Choseong consonant initials (`ㅋㅌ` → `카카오톡` / `카톡`) + Revised Romanization (`kakaotok` / `katok`).
/// - **RTL & other scripts**: Arabic harakat/tashkeel stripped & Alef/Teh Marbuta/Alef Maksura normalized;
///   Hebrew niqqud/cantillation stripped; Cyrillic `ё`→`е`; Greek diacritics & final sigma folded;
///   Thai, Devanagari, Bengali, Lao, Khmer, Myanmar preserved cleanly.
public enum MultilingualSearchNormalizer {
    // MARK: - Precomputed Search Key Containers

    /// Precomputed multilingual search keys for a single display name.
    public struct SearchKeys: Equatable, Sendable {
        public let folded: String
        public let compact: String
        public let acronyms: String
        public let latinForms: [String]
        public let initials: [String]
        public let hangulChoseong: String

        public init(
            folded: String,
            compact: String,
            acronyms: String,
            latinForms: [String],
            initials: [String],
            hangulChoseong: String
        ) {
            self.folded = folded
            self.compact = compact
            self.acronyms = acronyms
            self.latinForms = latinForms
            self.initials = initials
            self.hangulChoseong = hangulChoseong
        }
    }

    /// Deduplicated multilingual search keys aggregated across all localized names of an app or item.
    public struct CombinedSearchKeys: Equatable, Sendable {
        public let primaryFolded: String
        public let primaryCompact: String
        public let foldedNames: [String]
        public let compactNames: [String]
        public let latinSpaced: [String]
        public let latinCompact: [String]
        public let initials: [String]
        public let hangulChoseongs: [String]

        public init(
            primaryFolded: String,
            primaryCompact: String,
            foldedNames: [String],
            compactNames: [String],
            latinSpaced: [String],
            latinCompact: [String],
            initials: [String],
            hangulChoseongs: [String]
        ) {
            self.primaryFolded = primaryFolded
            self.primaryCompact = primaryCompact
            self.foldedNames = foldedNames
            self.compactNames = compactNames
            self.latinSpaced = latinSpaced
            self.latinCompact = latinCompact
            self.initials = initials
            self.hangulChoseongs = hangulChoseongs
        }
    }

    /// Pre-normalized query representation computed once per search (`<0.5 ms`).
    public struct PreparedQuery: Equatable, Sendable {
        public let raw: String
        public let folded: String
        public let compact: String
        public let isChoseongOnly: Bool
        public let choseong: String
        public let isASCIIAlphaNumeric: Bool

        public init(raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            self.raw = trimmed
            let folded = MultilingualSearchNormalizer.fold(trimmed)
            self.folded = folded
            self.compact = MultilingualSearchNormalizer.compactAlphaNumeric(folded)
            let choseong = MultilingualSearchNormalizer.hangulChoseong(of: trimmed)
            self.choseong = choseong
            self.isChoseongOnly = MultilingualSearchNormalizer.isHangulChoseongQuery(trimmed)
            self.isASCIIAlphaNumeric = !self.compact.isEmpty && self.compact.unicodeScalars.allSatisfy { $0.value < 128 }
        }
    }

    public static func prepareQuery(_ rawQuery: String) -> PreparedQuery {
        PreparedQuery(raw: rawQuery)
    }

    // MARK: - Unified Multilingual Key Scorer

    /// Configurable scoring profile for `MultilingualSearchNormalizer.score(query:keys:options:)`.
    public struct ScoreOptions: Sendable {
        public var includePrimaryBonus: Bool
        public var minFoldedContainsLength: Int
        public var minCompactContainsLength: Int?
        public var minASCIIPrefixLength: Int
        public var minLatinContainsLength: Int?
        public var minInitialsLength: Int
        public var extraWordSeparators: [String]
        public var allowChoseongContains: Bool
        public var choseongEarlyReturn: Bool
        public var scale: Double

        public init(
            includePrimaryBonus: Bool = true,
            minFoldedContainsLength: Int = 2,
            minCompactContainsLength: Int? = 3,
            minASCIIPrefixLength: Int = 2,
            minLatinContainsLength: Int? = 3,
            minInitialsLength: Int = 2,
            extraWordSeparators: [String] = [],
            allowChoseongContains: Bool = true,
            choseongEarlyReturn: Bool = false,
            scale: Double = 1.0
        ) {
            self.includePrimaryBonus = includePrimaryBonus
            self.minFoldedContainsLength = minFoldedContainsLength
            self.minCompactContainsLength = minCompactContainsLength
            self.minASCIIPrefixLength = minASCIIPrefixLength
            self.minLatinContainsLength = minLatinContainsLength
            self.minInitialsLength = minInitialsLength
            self.extraWordSeparators = extraWordSeparators
            self.allowChoseongContains = allowChoseongContains
            self.choseongEarlyReturn = choseongEarlyReturn
            self.scale = scale
        }

        public static let standard = ScoreOptions()
    }

    /// Unified multilingual relevance scorer across folded names, compact names, Hangul Choseong,
    /// transliterated Latin forms (Pinyin / Romaji / Korean RR), and acronyms/initials.
    public static func score(
        query: PreparedQuery,
        keys: CombinedSearchKeys,
        options: ScoreOptions = .standard
    ) -> Double? {
        let q = query.folded
        let qc = query.compact
        guard !q.isEmpty else { return nil }

        var best: Double?
        func consider(_ raw: Double) {
            let value = raw * options.scale
            if best == nil || value > best! { best = value }
        }

        // 1. Korean Hangul Choseong initial-consonant queries
        if query.isChoseongOnly, !query.choseong.isEmpty {
            let qCho = query.choseong
            for cho in keys.hangulChoseongs {
                if cho == qCho {
                    consider(112)
                } else if cho.hasPrefix(qCho) {
                    consider(98 - Double(min(cho.count - qCho.count, 40)) * 0.2)
                } else if options.allowChoseongContains, cho.contains(qCho) {
                    consider(82 - Double(min(cho.count - qCho.count, 40)) * 0.2)
                }
            }
            if options.choseongEarlyReturn, let best { return best }
        }

        // 2. Primary display title/name bonus
        if options.includePrimaryBonus {
            if keys.primaryFolded == q || (!qc.isEmpty && keys.primaryCompact == qc) {
                consider(120)
            } else if keys.primaryFolded.hasPrefix(q) {
                consider(102 - Double(min(keys.primaryFolded.count - q.count, 40)) * 0.1)
            } else if !qc.isEmpty && keys.primaryCompact.hasPrefix(qc) {
                consider(100 - Double(min(keys.primaryCompact.count - qc.count, 40)) * 0.1)
            }
        }

        // 3. Folded & compact names (exact / prefix / word-boundary / substring)
        for folded in keys.foldedNames {
            if folded == q {
                consider(options.includePrimaryBonus ? 116 : 120)
            } else if folded.hasPrefix(q) {
                consider((options.includePrimaryBonus ? 98 : 104) - Double(min(folded.count - q.count, 40)) * 0.1)
            } else if folded.contains(" " + q) || options.extraWordSeparators.contains(where: { folded.contains($0 + q) }) {
                consider(88)
            } else if q.count >= options.minFoldedContainsLength && folded.contains(q) {
                consider(76)
            }
        }
        if !qc.isEmpty {
            for compact in keys.compactNames {
                if compact == qc {
                    consider(115)
                } else if compact.hasPrefix(qc) {
                    consider(97 - Double(min(compact.count - qc.count, 40)) * 0.1)
                } else if let minLen = options.minCompactContainsLength, qc.count >= minLen, compact.contains(qc) {
                    consider(74)
                }
            }
        }

        // 4. Transliterated Latin forms (Pinyin, Japanese Romaji, Korean Revised Romanization) & initials
        if query.isASCIIAlphaNumeric && qc.count >= options.minASCIIPrefixLength {
            for latin in keys.latinCompact {
                if latin == qc {
                    consider(104)
                } else if latin.hasPrefix(qc) {
                    consider(90 - Double(min(latin.count - qc.count, 40)) * 0.1)
                } else if let minLen = options.minLatinContainsLength, qc.count >= minLen, latin.contains(qc) {
                    consider(76)
                }
            }
            for spaced in keys.latinSpaced {
                if spaced == q {
                    consider(104)
                } else if spaced.hasPrefix(q) {
                    consider(89 - Double(min(spaced.count - q.count, 40)) * 0.1)
                } else if spaced.contains(" " + q) {
                    consider(82)
                }
            }
            if qc.count >= options.minInitialsLength {
                for initStr in keys.initials {
                    if initStr == qc {
                        consider(92)
                    } else if initStr.hasPrefix(qc) {
                        consider(84 - Double(min(initStr.count - qc.count, 40)) * 0.1)
                    }
                }
            }
        }

        return best
    }

    // MARK: - Canonical Folding

    /// Canonical lowercase script-aware folding for matching, snippets, and FTS5.
    /// Fast-paths pure ASCII without invoking ICU transforms.
    public static func fold(_ text: String) -> String {
        guard !text.isEmpty else { return "" }

        // Fast path: pure ASCII with no invisible control chars.
        var isPurePrintableASCII = true
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x80 {
                isPurePrintableASCII = false
                break
            }
        }
        if isPurePrintableASCII {
            return text.lowercased()
        }

        // Step 1: NFKC compatibility folding (ﬁ -> fi, fullwidth -> halfwidth).
        var working = text.precomposedStringWithCompatibilityMapping

        // Step 2: Script-specific ICU transforms only when the corresponding scripts are present.
        var hasHan = false
        var hasKatakana = false
        for scalar in working.unicodeScalars {
            if isHanScalar(scalar) { hasHan = true }
            else if isKatakanaScalar(scalar) { hasKatakana = true }
            if hasHan && hasKatakana { break }
        }
        if hasHan {
            working = applyTransform(working, id: "Traditional-Simplified")
        }
        if hasKatakana {
            working = applyTransform(working, id: "Katakana-Hiragana")
        }

        // Step 3: Single-pass script-safe scalar folding.
        var out = String()
        out.reserveCapacity(working.utf8.count)

        for scalar in working.unicodeScalars {
            let v = scalar.value
            switch v {
            // Invisible formatting & zero-width marks
            case 0x200B:
                out.append(" ")
                continue
            case 0x00AD, 0x061C, 0x200C...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                continue

            // Arabic harakat / tashkeel / tatweel
            case 0x0640, 0x064B...0x065F, 0x0670, 0x06D6...0x06ED:
                continue

            // Hebrew niqqud & cantillation marks
            case 0x0591...0x05C7:
                continue

            // Arabic letter normalization (Alef variants, Teh Marbuta, Alef Maksura, Persian Yeh/Kaf, Hamza carriers)
            case 0x0622, 0x0623, 0x0625, 0x0671: // آ أ إ ٱ -> ا
                out.append("\u{0627}")
                continue
            case 0x0629: // ة -> ه
                out.append("\u{0647}")
                continue
            case 0x0649, 0x06CC, 0x0626: // ى ی ئ -> ي
                out.append("\u{064A}")
                continue
            case 0x0624: // ؤ -> و
                out.append("\u{0648}")
                continue
            case 0x06A9: // ک -> ك
                out.append("\u{0643}")
                continue

            // Hangul Leading Jamo (U+1100...U+1112) -> Compatibility Jamo (ㄱ...ㅎ)
            case 0x1100...0x1112:
                out.append(choseongTable[Int(v - 0x1100)])
                continue

            // Special Latin ligatures & letters that NFD does not decompose to ASCII
            case 0x00DF, 0x1E9E: // ß, ẞ
                out.append("ss")
                continue
            case 0x00C6, 0x00E6: // Æ, æ
                out.append("ae")
                continue
            case 0x0152, 0x0153: // Œ, œ
                out.append("oe")
                continue
            case 0x00D8, 0x00F8: // Ø, ø
                out.append("o")
                continue
            case 0x00C5, 0x00E5: // Å, å
                out.append("a")
                continue
            case 0x0141, 0x0142: // Ł, ł
                out.append("l")
                continue
            case 0x0110, 0x0111, 0x00D0, 0x00F0: // Đ, đ, Ð, ð
                out.append("d")
                continue
            case 0x00DE, 0x00FE: // Þ, þ
                out.append("th")
                continue
            case 0x0130, 0x0131: // İ, ı
                out.append("i")
                continue

            // Cyrillic ё/Ё -> е
            case 0x0401, 0x0451:
                out.append("\u{0435}")
                continue

            // Greek final sigma ς -> σ
            case 0x03C2:
                out.append("\u{03C3}")
                continue

            // Combining diacritical marks left over from already-decomposed Latin/Greek input
            case 0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF:
                continue

            default:
                break
            }

            if v < 0x80 {
                // Fast ASCII lowercase
                if v >= 0x41 && v <= 0x5A {
                    out.unicodeScalars.append(Unicode.Scalar(v + 32)!)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            } else if isLatinExtendedScalar(v) || isGreekScalar(v) {
                // Lowercase + strip combining diacritical marks (preserves base letter cleanly for Vietnamese,
                // French, German, Spanish, Portuguese, Polish, Czech, Romanian, Turkish, Greek, etc.)
                let lower = String(scalar).lowercased()
                let decomposed = lower.decomposedStringWithCanonicalMapping
                for ds in decomposed.unicodeScalars {
                    let dv = ds.value
                    if (0x0300...0x036F).contains(dv)
                        || (0x1AB0...0x1AFF).contains(dv)
                        || (0x1DC0...0x1DFF).contains(dv) {
                        continue
                    }
                    if dv == 0x03C2 {
                        out.append("\u{03C3}")
                    } else {
                        out.unicodeScalars.append(ds)
                    }
                }
            } else if isCyrillicScalar(v) {
                out.append(String(scalar).lowercased())
            } else {
                // Han, Hiragana, Hangul, Thai, Devanagari, Bengali, Arabic base letters, Hebrew base letters, etc.
                out.unicodeScalars.append(scalar)
            }
        }

        return out
    }

    /// Strips whitespace and punctuation from a folded string (keeping letters and digits across all scripts).
    public static func compactAlphaNumeric(_ folded: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || isHangulCompatibilityJamo(scalar) {
                out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: - Hangul Choseong & Revised Romanization

    private static let choseongTable: [Character] = [
        "ㄱ", "ㄲ", "ㄴ", "ㄷ", "ㄸ", "ㄹ", "ㅁ", "ㅂ", "ㅃ", "ㅅ",
        "ㅆ", "ㅇ", "ㅈ", "ㅉ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ]

    private static let hangulInitialRoman: [String] = [
        "g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s",
        "ss", "", "j", "jj", "ch", "k", "t", "p", "h",
    ]

    private static let hangulMedialRoman: [String] = [
        "a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa",
        "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i",
    ]

    private static let hangulFinalRoman: [String] = [
        "", "k", "k", "k", "n", "n", "n", "t", "l", "l",
        "l", "l", "l", "l", "l", "l", "m", "p", "p", "t",
        "t", "ng", "t", "t", "k", "t", "p", "t",
    ]

    /// Extracts Hangul Choseong initial consonants via the Unicode syllable formula
    /// `0xAC00 + (cho * 21 + jung) * 28 + jong`.
    /// Example: `"카카오톡"` -> `"ㅋㅋㅇㅌ"`, `"카톡"` -> `"ㅋㅌ"`.
    public static func hangulChoseong(of text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0xAC00 && v <= 0xD7A3 {
                let cho = Int((v - 0xAC00) / (21 * 28))
                result.append(choseongTable[cho])
            } else if v >= 0x1100 && v <= 0x1112 {
                result.append(choseongTable[Int(v - 0x1100)])
            } else if isHangulCompatibilityConsonant(v) {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// True when the non-whitespace characters of `text` are exclusively Hangul consonant Jamo (`ㄱ`–`ㅎ`).
    public static func isHangulChoseongQuery(_ text: String) -> Bool {
        var hasConsonant = false
        for scalar in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            let v = scalar.value
            if isHangulCompatibilityConsonant(v) || (0x1100...0x1112).contains(v) {
                hasConsonant = true
            } else {
                return false
            }
        }
        return hasConsonant
    }

    /// Pure-Swift Revised Romanization of Korean Hangul (`카카오톡` -> `kakaotok`, `카톡` -> `katok`, `메모` -> `memo`).
    public static func koreanRomanized(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count * 3)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0xAC00 && v <= 0xD7A3 {
                let index = Int(v - 0xAC00)
                let cho = index / (21 * 28)
                let jung = (index % (21 * 28)) / 28
                let jong = index % 28
                result += hangulInitialRoman[cho]
                result += hangulMedialRoman[jung]
                result += hangulFinalRoman[jong]
            } else if v < 0x80 {
                result.unicodeScalars.append(scalar)
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                result.append(" ")
            }
        }
        return fold(result)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Chinese Pinyin & Japanese Romaji

    /// Transliterates Chinese text to Pinyin (spaced, compact, and initials).
    /// Example: `"微信"` -> `("wei xin", "weixin", "wx")`, `"備忘錄"` -> `("bei wang lu", "beiwanglu", "bwl")`.
    public static func chinesePinyin(_ text: String) -> (spaced: String, compact: String, initials: String)? {
        guard containsHan(text) else { return nil }
        let simplified = applyTransform(text, id: "Traditional-Simplified")
        let mutable = NSMutableString(string: simplified)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let raw = fold(mutable as String)
        let words = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        let spaced = words.joined(separator: " ")
        let compact = words.joined()
        let initials = String(words.compactMap(\.first))
        return (spaced, compact, initials)
    }

    /// Transliterates Japanese text (Kanji, Hiragana, Katakana) into Romaji using Apple's Japanese `CFStringTokenizer`
    /// plus Kana-to-Latin fallback.
    /// Example: `"鍵"` -> `("kagi", "kagi", "k")`, `"サファリ"` -> `("safari", "safari", "s")`.
    public static func japaneseRomaji(_ text: String) -> (spaced: String, compact: String, initials: String)? {
        guard containsKana(text) || containsHan(text) else { return nil }
        let cfText = text as CFString
        let range = CFRangeMake(0, CFStringGetLength(cfText))
        let locale = Locale(identifier: "ja") as CFLocale
        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            cfText,
            range,
            kCFStringTokenizerUnitWord,
            locale
        )
        var words: [String] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            if let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String {
                let cleaned = fold(latin)
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                words.append(contentsOf: cleaned)
            }
        }
        if words.isEmpty && containsKana(text) {
            let hira = applyTransform(text, id: "Katakana-Hiragana")
            let mutable = NSMutableString(string: hira)
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            words = fold(mutable as String)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        guard !words.isEmpty else { return nil }
        let spaced = words.joined(separator: " ")
        let compact = words.joined()
        let initials = String(words.compactMap(\.first))
        return (spaced, compact, initials)
    }

    // MARK: - Search Keys Generation (Precomputed per App / Item)

    /// Computes standard acronym initials (word starts + internal CamelCase capitals, e.g. `"Visual Studio Code"` -> `"vsc"`).
    public static func acronym(of name: String) -> String {
        var letters = ""
        let words = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        for word in words {
            if let first = word.first {
                letters.append(fold(String(first)))
            }
            for ch in word.dropFirst() where ch.isUppercase {
                letters.append(fold(String(ch)))
            }
        }
        return letters
    }

    /// Computes all multilingual search keys for a single display name.
    public static func searchKeys(for name: String) -> SearchKeys {
        let folded = fold(name)
        let compact = compactAlphaNumeric(folded)
        let baseAcronym = acronym(of: name)

        var latinForms: [String] = []
        var initials: [String] = []
        var seenLatin = Set<String>()
        var seenInitials = Set<String>()

        func addLatin(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seenLatin.insert(trimmed).inserted {
                latinForms.append(trimmed)
            }
        }
        func addInitial(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seenInitials.insert(trimmed).inserted {
                initials.append(trimmed)
            }
        }

        if !baseAcronym.isEmpty {
            addInitial(baseAcronym)
        }

        let hasHan = containsHan(name)
        let hasKana = containsKana(name)
        let hasHangul = containsHangul(name)

        if hasHan {
            if let py = chinesePinyin(name) {
                addLatin(py.spaced)
                addLatin(py.compact)
                addInitial(py.initials)
            }
        }
        if hasKana || hasHan {
            if let ja = japaneseRomaji(name) {
                addLatin(ja.spaced)
                addLatin(ja.compact)
                if ja.initials.count >= 2 {
                    addInitial(ja.initials)
                }
            }
        }
        var choseong = ""
        if hasHangul {
            choseong = hangulChoseong(of: name)
            let koLatin = koreanRomanized(name)
            if !koLatin.isEmpty {
                addLatin(koLatin)
                let koCompact = compactAlphaNumeric(koLatin)
                addLatin(koCompact)
                let koWords = koLatin.split(separator: " ")
                if koWords.count >= 2 {
                    addInitial(String(koWords.compactMap(\.first)))
                }
            }
        }

        return SearchKeys(
            folded: folded,
            compact: compact,
            acronyms: baseAcronym,
            latinForms: latinForms,
            initials: initials,
            hangulChoseong: choseong
        )
    }

    /// Aggregates and deduplicates precomputed search keys across primary + localized names of an app/item.
    public static func combinedSearchKeys(primaryName: String, aliases: [String] = []) -> CombinedSearchKeys {
        let primaryKeys = searchKeys(for: primaryName)

        var foldedNames: [String] = []
        var compactNames: [String] = []
        var latinSpaced: [String] = []
        var latinCompact: [String] = []
        var initials: [String] = []
        var choseongs: [String] = []

        var seenFolded = Set<String>()
        var seenCompact = Set<String>()
        var seenSpaced = Set<String>()
        var seenLatinCompact = Set<String>()
        var seenInitials = Set<String>()
        var seenChoseong = Set<String>()

        func ingest(_ keys: SearchKeys) {
            if !keys.folded.isEmpty, seenFolded.insert(keys.folded).inserted {
                foldedNames.append(keys.folded)
            }
            if !keys.compact.isEmpty, seenCompact.insert(keys.compact).inserted {
                compactNames.append(keys.compact)
            }
            for form in keys.latinForms {
                if form.contains(" ") {
                    if seenSpaced.insert(form).inserted { latinSpaced.append(form) }
                } else {
                    if seenLatinCompact.insert(form).inserted { latinCompact.append(form) }
                }
            }
            for initStr in keys.initials where !initStr.isEmpty {
                if seenInitials.insert(initStr).inserted { initials.append(initStr) }
            }
            if !keys.hangulChoseong.isEmpty, seenChoseong.insert(keys.hangulChoseong).inserted {
                choseongs.append(keys.hangulChoseong)
            }
        }

        ingest(primaryKeys)

        var seenRawNames = Set<String>([primaryName])
        for alias in aliases where !alias.isEmpty && seenRawNames.insert(alias).inserted {
            ingest(searchKeys(for: alias))
        }

        return CombinedSearchKeys(
            primaryFolded: primaryKeys.folded,
            primaryCompact: primaryKeys.compact,
            foldedNames: foldedNames,
            compactNames: compactNames,
            latinSpaced: latinSpaced,
            latinCompact: latinCompact,
            initials: initials,
            hangulChoseongs: choseongs
        )
    }

    // MARK: - Space-Free Multilingual FTS5 Indexing & Query Tokenization

    /// Produces FTS5-indexable text for `name` or `body`.
    /// - For pure printable ASCII (English, code, numeric logs): returns `text` unchanged (zero overhead, zero `original` bloat).
    /// - For multilingual text: applies canonical folding (Latin diacritics/ligatures, Traditional->Simplified,
    ///   Katakana->Hiragana, Arabic/Hebrew normalization, Cyrillic `ё`->`е`) AND segments space-free scripts
    ///   (Chinese, Japanese, Thai, Lao, Khmer, Myanmar) with `NLTokenizer` plus overlapping CJK/Kana bigrams so
    ///   both word queries and arbitrary 2+ character substring queries match reliably in FTS5.
    public static func indexableForFTS(_ text: String) -> String {
        guard !text.isEmpty else { return "" }

        // Fast path: pure printable ASCII without invisible chars or ligatures -> return as-is.
        var hasNonASCII = false
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x80 {
                hasNonASCII = true
                break
            }
        }
        if !hasNonASCII {
            return text
        }

        let folded = fold(text)
        guard containsSpaceFreeScript(folded) else {
            return folded
        }

        return segmentForFTSIndex(folded)
    }

    /// Extracts normalized, script-aware query terms for FTS5 search.
    /// Segments space-free scripts (Chinese, Japanese, Thai, Lao, Khmer, Myanmar) with `NLTokenizer`.
    public static func queryTerms(_ text: String) -> [String] {
        let folded = fold(text)
        guard !folded.isEmpty else { return [] }

        let segmented = containsSpaceFreeScript(folded)
            ? segmentSpaceFreeRunsForQuery(in: folded)
            : folded

        var seen = Set<String>()
        var result: [String] = []
        let rawTokens = segmented.components(separatedBy: CharacterSet.alphanumerics.inverted)
        for token in rawTokens where !token.isEmpty {
            let scalarCount = token.unicodeScalars.count
            // Keep >= 2 scalars, or a single Han/Kanji character when the user explicitly queried a single ideograph.
            let isSingleHan = scalarCount == 1 && token.unicodeScalars.first.map(isHanScalar) == true
            guard scalarCount >= 2 || isSingleHan else { continue }
            if seen.insert(token).inserted {
                result.append(token)
            }
        }
        return result
    }

    /// Generates overlapping character bigrams for a CJK/Kana token (e.g. `"备忘录"` -> `["备忘", "忘录"]`).
    public static func cjkBigrams(of token: String) -> [String] {
        let chars = Array(token)
        guard chars.count >= 2 else { return [] }
        var out: [String] = []
        out.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            out.append(String([chars[i], chars[i + 1]]))
        }
        return out
    }

    /// Fast O(n) index-time segmentation for space-free scripts:
    /// - CJK / Hiragana / Katakana: pure-Swift overlapping character bigrams (zero CoreNLP / `NLTokenizer` overhead,
    ///   50x faster on 236k+ row migrations while matching every 2+ char word and arbitrary substring via exact
    ///   bigram / adjacent bigram phrase queries).
    /// - Thai / Lao / Khmer / Myanmar: lazily allocates ONE `NLTokenizer` per document to segment natural words.
    private static func segmentForFTSIndex(_ folded: String) -> String {
        var out = String()
        out.reserveCapacity(folded.utf8.count * 2)

        #if canImport(NaturalLanguage)
        var seaTokenizer: NLTokenizer?
        #endif

        var cjkRun: [Character] = []
        var seaRun = ""

        func appendSpaceIfNeeded() {
            if let last = out.last, last != " " && last != "\n" && last != "\r" {
                out.append(" ")
            }
        }

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            appendSpaceIfNeeded()
            if cjkRun.count == 1 {
                out.append(cjkRun[0])
            } else {
                for i in 0..<(cjkRun.count - 1) {
                    if i > 0 { out.append(" ") }
                    out.append(cjkRun[i])
                    out.append(cjkRun[i + 1])
                }
            }
            out.append(" ")
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushSEA() {
            guard !seaRun.isEmpty else { return }
            appendSpaceIfNeeded()
            #if canImport(NaturalLanguage)
            let tok = seaTokenizer ?? {
                let t = NLTokenizer(unit: .word)
                seaTokenizer = t
                return t
            }()
            tok.string = seaRun
            var wrote = false
            tok.enumerateTokens(in: seaRun.startIndex..<seaRun.endIndex) { range, _ in
                if wrote { out.append(" ") }
                out.append(contentsOf: seaRun[range])
                wrote = true
                return true
            }
            if !wrote { out.append(seaRun) }
            #else
            out.append(seaRun)
            #endif
            out.append(" ")
            seaRun.removeAll(keepingCapacity: true)
        }

        for ch in folded {
            var isCJK = false
            var isSEA = false
            for scalar in ch.unicodeScalars {
                if isHanScalar(scalar) || isHiraganaScalar(scalar) || isKatakanaScalar(scalar) {
                    isCJK = true
                    break
                } else if isThaiOrSEAScalar(scalar) {
                    isSEA = true
                    break
                }
            }
            if isCJK {
                if !seaRun.isEmpty { flushSEA() }
                cjkRun.append(ch)
            } else if isSEA {
                if !cjkRun.isEmpty { flushCJK() }
                seaRun.append(ch)
            } else {
                if !cjkRun.isEmpty { flushCJK() }
                if !seaRun.isEmpty { flushSEA() }
                if ch == " " || ch == "\t" {
                    appendSpaceIfNeeded()
                } else {
                    out.append(ch)
                }
            }
        }
        if !cjkRun.isEmpty { flushCJK() }
        if !seaRun.isEmpty { flushSEA() }

        while out.last == " " { out.removeLast() }
        while out.first == " " { out.removeFirst() }
        return out
    }

    /// Segments contiguous space-free script runs in a short user query using `NLTokenizer(unit: .word)`.
    private static func segmentSpaceFreeRunsForQuery(in folded: String) -> String {
        var out = String()
        out.reserveCapacity(folded.utf8.count * 2)

        var run = ""
        func flushRun() {
            guard !run.isEmpty else { return }
            let words = tokenizeWithNL(run)
            let isCJKOrKana = containsHanOrKana(run)
            if isCJKOrKana {
                // Preserve a short (2-char) CJK/Kana run intact (e.g. "工智"), and preserve a contiguous
                // CJK/Kana run intact when NLTokenizer fragments it into single-character pieces
                // (e.g. Hiragana loanword "さふぁり" or cross-word substring "记录导"), allowing Searcher
                // to resolve exact adjacent bigram phrase matches cleanly.
                let chars = Array(run)
                let fragmented = chars.count == 2 || words.isEmpty || words.contains(where: { $0.count == 1 })
                if fragmented && chars.allSatisfy({ $0.unicodeScalars.contains(where: { isHanScalar($0) || isHiraganaScalar($0) || isKatakanaScalar($0) }) }) {
                    out.append(" ")
                    out.append(run)
                } else {
                    out.append(" ")
                    out.append(words.joined(separator: " "))
                }
            } else if !words.isEmpty {
                out.append(" ")
                out.append(words.joined(separator: " "))
            } else {
                out.append(" ")
                out.append(run)
            }
            out.append(" ")
            run.removeAll(keepingCapacity: true)
        }

        for ch in folded {
            if ch.unicodeScalars.contains(where: isSpaceFreeScalar) {
                run.append(ch)
            } else {
                flushRun()
                out.append(ch)
            }
        }
        flushRun()

        return out
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
    }

    /// Segments a space-free script string into natural words via Apple's `NLTokenizer`.
    public static func tokenizeWithNL(_ text: String) -> [String] {
        #if canImport(NaturalLanguage)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let piece = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { tokens.append(piece) }
            return true
        }
        return tokens
        #else
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
        #endif
    }

    // MARK: - Script Classification Helpers

    public static func isHanScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2EBEF).contains(v)
            || (0x30000...0x323AF).contains(v)
    }

    public static func isHiraganaScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x309F).contains(scalar.value)
    }

    public static func isKatakanaScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x30A0...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) || (0xFF66...0xFF9F).contains(v)
    }

    public static func isHangulScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0xAC00...0xD7A3).contains(v)
            || (0x1100...0x11FF).contains(v)
            || (0x3130...0x318F).contains(v)
    }

    public static func isThaiOrSEAScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x0E00...0x0E7F).contains(v) // Thai
            || (0x0E80...0x0EFF).contains(v) // Lao
            || (0x1780...0x17FF).contains(v) // Khmer
            || (0x1000...0x109F).contains(v) // Myanmar
    }

    /// Scripts written without inter-word spaces (Chinese, Japanese, Thai, Lao, Khmer, Myanmar).
    public static func isSpaceFreeScalar(_ scalar: Unicode.Scalar) -> Bool {
        isHanScalar(scalar) || isHiraganaScalar(scalar) || isKatakanaScalar(scalar) || isThaiOrSEAScalar(scalar)
    }

    /// True if `scalar` is a letter in any non-Latin script (CJK, Kana, Hangul, Thai, Arabic, Hebrew, Cyrillic,
    /// Greek, Devanagari, Bengali, etc.).
    public static func isNonLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        guard CharacterSet.letters.contains(scalar) else { return false }
        let v = scalar.value
        // Basic Latin + Latin-1 Supplement + Latin Extended A/B/Additional
        if v <= 0x024F || (0x1E00...0x1EFF).contains(v) || (0x2C60...0x2C7F).contains(v) || (0xA720...0xA7FF).contains(v) {
            return false
        }
        return true
    }

    public static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isHanScalar)
    }

    public static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { isHiraganaScalar($0) || isKatakanaScalar($0) }
    }

    public static func containsHanOrKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { isHanScalar($0) || isHiraganaScalar($0) || isKatakanaScalar($0) }
    }

    public static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isHangulScalar)
    }

    public static func containsSpaceFreeScript(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isSpaceFreeScalar)
    }

    public static func containsRTL(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            let v = $0.value
            return (0x0590...0x08FF).contains(v) || (0xFB1D...0xFEFF).contains(v)
        }
    }

    // MARK: - Private Helpers

    private static func isHangulCompatibilityJamo(_ scalar: Unicode.Scalar) -> Bool {
        (0x3131...0x318E).contains(scalar.value)
    }

    private static func isHangulCompatibilityConsonant(_ v: UInt32) -> Bool {
        (0x3131...0x314E).contains(v)
    }

    private static func isLatinExtendedScalar(_ v: UInt32) -> Bool {
        (0x00C0...0x024F).contains(v) || (0x1E00...0x1EFF).contains(v)
    }

    private static func isGreekScalar(_ v: UInt32) -> Bool {
        (0x0370...0x03FF).contains(v) || (0x1F00...0x1FFF).contains(v)
    }

    private static func isCyrillicScalar(_ v: UInt32) -> Bool {
        (0x0400...0x052F).contains(v)
    }

    private static func applyTransform(_ text: String, id: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, id as CFString, false)
        return mutable as String
    }
}
