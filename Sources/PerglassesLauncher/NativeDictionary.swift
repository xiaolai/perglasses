import CoreServices
import Foundation
import PerglassesCore

/// A cleaned, structured macOS Dictionary entry backed by `DCSCopyTextDefinition`.
public struct DictionaryEntry: Equatable, Sendable {
    public let word: String
    public let headword: String
    public let pronunciation: String?
    public let partOfSpeech: String?
    public let summary: String
    public let formattedBody: String
    public let definition: String
    public let dictionaryAppURL: URL?

    public init(
        word: String,
        headword: String? = nil,
        pronunciation: String? = nil,
        partOfSpeech: String? = nil,
        summary: String? = nil,
        formattedBody: String? = nil,
        definition: String,
        dictionaryAppURL: URL? = nil
    ) {
        self.word = word
        self.headword = headword ?? word
        self.pronunciation = pronunciation
        self.partOfSpeech = partOfSpeech
        self.summary = summary ?? String(definition.prefix(120))
        self.formattedBody = formattedBody ?? definition
        self.definition = definition
        self.dictionaryAppURL = dictionaryAppURL ?? NativeDictionary.dictionaryAppURL(for: word)
    }
}

/// Fast, cached, non-blocking native macOS Dictionary service (`DCSCopyTextDefinition`).
///
/// Design invariants:
/// - `cachedLookup(_:)` is O(1) in-memory (`< 0.01 ms`) and safe to call synchronously on the keystroke path.
/// - `lookup(_:)` performs the CoreServices call off-main-thread on cache miss and caches both hits and misses.
/// - `isEligibleForInlineLookup(_:)` strictly accepts clean lexical words/short phrases and rejects paths,
///   filenames, numbers, code identifiers, and search operators to prevent false positives.
public enum NativeDictionary {
    public enum CacheResult: Equatable, Sendable {
        case hit(DictionaryEntry)
        case miss
        case notCached
    }

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private let maxEntries = 256
        private var entries: [String: DictionaryEntry?] = [:]
        private var order: [String] = []

        func get(_ key: String) -> CacheResult {
            lock.withLock {
                guard let stored = entries[key] else { return .notCached }
                if let hit = stored { return .hit(hit) }
                return .miss
            }
        }

        func set(_ key: String, value: DictionaryEntry?) {
            lock.withLock {
                if entries[key] == nil {
                    order.append(key)
                    if order.count > maxEntries, let evicted = order.first {
                        order.removeFirst()
                        entries.removeValue(forKey: evicted)
                    }
                }
                entries[key] = value
            }
        }

        func clear() {
            lock.withLock {
                entries.removeAll(keepingCapacity: false)
                order.removeAll(keepingCapacity: false)
            }
        }
    }

    private static let cache = CacheBox()

    /// Clears the in-memory lookup cache (used by tests).
    public static func clearCache() {
        cache.clear()
    }

    private static let dictionaryWordAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%:@[]&+=")
        return allowed
    }()

    /// Builds a `dict:///<word>` URL (empty authority + UTF-8 percent-encoded path segment)
    /// to open the definition cleanly in Apple's Dictionary.app for ASCII, CJK, spaces, and punctuation.
    public static func dictionaryAppURL(for word: String) -> URL? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: Self.dictionaryWordAllowed) else {
            return nil
        }
        return URL(string: "dict:///\(encoded)")
    }

    /// True when `rawQuery` is a clean single word or short lexical phrase suitable for zero-prefix inline lookup.
    ///
    /// Rejects paths (`/tmp`), filenames (`report.pdf`), numbers (`2026`), code identifiers (`foo_bar`),
    /// filter operators (`kind:pdf`), URLs, and 1–2 char Latin fragments.
    public static func isEligibleForInlineLookup(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return false }

        let lower = trimmed.lowercased()
        if lower == "clip:" || lower.hasPrefix("clip:") || lower.hasPrefix("cb ")
            || lower == "ipa" || lower.hasPrefix("ipa ") || lower.hasPrefix("ipa:")
            || lower == "sym" || lower.hasPrefix("sym ") || lower.hasPrefix("sym:")
            || lower == "snip" || lower.hasPrefix("snip ") || lower.hasPrefix("snip:")
            || lower.hasPrefix("d ") || lower.hasPrefix("code:") || lower.hasPrefix("sem:")
            || lower.hasPrefix("? ") || trimmed.hasPrefix(";")
            || trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            return false
        }

        // At most 3 whitespace-separated tokens (covers single words & short phrases like "status quo", "ad hoc").
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard !tokens.isEmpty, tokens.count <= 3 else { return false }

        var letterCount = 0
        var hasCJKOrKanaOrHangul = false

        for token in tokens {
            guard let first = token.first, let last = token.last else { return false }
            if !first.isLetter || !last.isLetter { return false }
            for ch in token {
                if ch.isLetter {
                    letterCount += 1
                    for scalar in ch.unicodeScalars where isCJKOrKanaOrHangulScalar(scalar) {
                        hasCJKOrKanaOrHangul = true
                    }
                } else if ch == "-" || ch == "'" || ch == "’" {
                    continue
                } else {
                    // Digits, dots, underscores, slashes, colons, math operators, etc. are strictly rejected.
                    return false
                }
            }
        }

        if hasCJKOrKanaOrHangul {
            return letterCount >= 2 && trimmed.count <= 12
        }
        return letterCount >= 3
    }

    /// O(1) synchronous cache lookup (`< 0.01 ms`). Never invokes `DCSCopyTextDefinition`.
    public static func cachedLookup(_ word: String) -> CacheResult {
        let key = cacheKey(for: word)
        guard !key.isEmpty else { return .miss }
        return cache.get(key)
    }

    /// Synchronous cached CoreServices dictionary lookup. Call off the main thread for live keystroke flows.
    public static func lookup(_ word: String) -> DictionaryEntry? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        let key = cacheKey(for: trimmed)
        switch cache.get(key) {
        case let .hit(entry):
            return entry
        case .miss:
            return nil
        case .notCached:
            break
        }
        let range = CFRange(location: 0, length: (trimmed as NSString).length)
        guard let raw = DCSCopyTextDefinition(nil, trimmed as CFString, range)?.takeRetainedValue() as String?,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cache.set(key, value: nil)
            return nil
        }
        let parsed = parse(word: trimmed, raw: raw)
        cache.set(key, value: parsed)
        return parsed
    }

    /// Async non-blocking lookup suitable for live typing in `SearchPanelController`.
    public static func lookupAsync(_ word: String) async -> DictionaryEntry? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        switch cachedLookup(trimmed) {
        case let .hit(entry):
            return entry
        case .miss:
            return nil
        case .notCached:
            break
        }
        return await Task.detached(priority: .userInitiated) {
            NativeDictionary.lookup(trimmed)
        }.value
    }

    // MARK: - Raw DCSCopyTextDefinition Parser & Formatter

    private static let partsOfSpeech: [String] = [
        "adjective", "adverb", "noun", "verb", "preposition",
        "conjunction", "interjection", "pronoun", "determiner", "exclamation",
    ]

    /// Parses and formats raw `DCSCopyTextDefinition` output across Apple NOAD, Oxford Bilingual,
    /// Longman/LDOCE, and international macOS dictionaries into clean headword, pronunciation,
    /// part-of-speech, concise 1-line summary, and readable multi-line preview body.
    public static func parse(word: String, raw: String) -> DictionaryEntry {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        // Normalize non-breaking spaces and collapse excessive runs while preserving intentional newlines.
        var working = raw
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Strip duplicated/tripled concatenated headword prefixes (e.g. "ephemeralephemeralephemeral /.../").
        let strippedLead = stripRepeatedHeadword(from: working, queryWord: trimmedWord)
        let headword = strippedLead.headword
        working = strippedLead.remainder

        // 2. Strip syllabified duplicate headword immediately following (e.g. "e·phem·er·al" or "ser·en·dip·i·ty").
        working = stripSyllabifiedDuplicate(from: working, headword: headword)

        // 3. Extract pronunciation: pipe-delimited `| əˈfem(ə)rəl |`, slash-delimited `/ɪˈfemərəl/`,
        //    or Pinyin immediately after a CJK headword (e.g. "máodùn").
        var pronunciation: String?
        if let pipe = extractDelimitedPrefix(from: working, open: "|", close: "|", maxLength: 64) {
            pronunciation = pipe.captured
            working = pipe.remainder
        } else if let slash = extractDelimitedPrefix(from: working, open: "/", close: "/", maxLength: 64) {
            pronunciation = slash.captured
            working = slash.remainder
        } else if containsCJK(headword), let pinyin = extractPinyinPrefix(from: working) {
            pronunciation = pinyin.captured
            working = pinyin.remainder
        }

        // 4. Extract leading part of speech (handles "adjective ...", "A. noun ...", "noun [uncountable] ...").
        var partOfSpeech: String?
        var bodyText = working
        if let pos = extractPartOfSpeech(from: bodyText) {
            partOfSpeech = pos.pos
            bodyText = pos.remainder
        }

        // 5. Clean noisy third-party dictionary section artifacts (e.g. "Word OriginWORD ORIGINephemeralOrigin:",
        //    "ExamplesEXAMPLES FROM OTHER DICTIONARIES", "ThesaurusTHESAURUS").
        let cleanedBody = formatBodyText(bodyText, headword: headword)

        // 6. Build concise 1-line summary for Spotlight row subtitle.
        let gloss = extractConciseGloss(from: cleanedBody, headword: headword, partOfSpeech: partOfSpeech)
        let summary: String
        if let pos = partOfSpeech, !gloss.isEmpty {
            summary = "\(pos) · \(gloss)"
        } else if !gloss.isEmpty {
            summary = gloss
        } else if let pos = partOfSpeech {
            summary = pos
        } else {
            summary = String(cleanedBody.prefix(120))
        }

        // 7. Build clean full definition string (for clipboard copy & accessibility).
        var fullParts: [String] = [headword]
        if let pron = pronunciation { fullParts[0] += " /\(pron)/" }
        if let pos = partOfSpeech { fullParts[0] += " (\(pos))" }
        if !cleanedBody.isEmpty { fullParts.append(cleanedBody) }
        let fullCleanDefinition = fullParts.joined(separator: "\n")

        return DictionaryEntry(
            word: trimmedWord,
            headword: headword,
            pronunciation: pronunciation,
            partOfSpeech: partOfSpeech,
            summary: summary,
            formattedBody: cleanedBody.isEmpty ? raw : cleanedBody,
            definition: fullCleanDefinition,
            dictionaryAppURL: dictionaryAppURL(for: trimmedWord)
        )
    }

    private static func cacheKey(for word: String) -> String {
        MultilingualSearchNormalizer.fold(word.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isCJKOrKanaOrHangulScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3400...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2FA1F).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0x3130...0x318F).contains(v)
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
        }
    }

    private static func stripRepeatedHeadword(from raw: String, queryWord: String) -> (headword: String, remainder: String) {
        let lowerRaw = raw.lowercased()
        let lowerQuery = queryWord.lowercased()

        // 1. Match full queryWord (including multi-word phrases like "night shift" or "Dark Mode")
        //    and strip 1x, 2x, or 3x concatenated repeats (e.g. "ephemeralephemeralephemeral /.../").
        if !lowerQuery.isEmpty, lowerRaw.hasPrefix(lowerQuery) {
            var idx = raw.startIndex
            var count = 0
            while idx < raw.endIndex,
                  raw[idx...].lowercased().hasPrefix(lowerQuery) {
                idx = raw.index(idx, offsetBy: queryWord.count)
                count += 1
            }
            // Accept exact boundary after the matched headword(s): end-of-string, whitespace, punctuation, pipe, or slash.
            let atBoundary = idx == raw.endIndex
                || raw[idx].isWhitespace
                || raw[idx] == "|"
                || raw[idx] == "/"
                || raw[idx] == "("
                || raw[idx] == "["
                || raw[idx] == ":"
                || raw[idx] == ","
            if count >= 2 || (count == 1 && atBoundary) {
                let headEnd = raw.index(raw.startIndex, offsetBy: queryWord.count)
                let head = String(raw[raw.startIndex..<headEnd])
                let rem = String(raw[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (head, rem)
            }
        }

        // 2. Otherwise take the first token as headword if followed by space/pipe/slash/newline
        //    (handles inflected queries like "notes" -> lemma "note | nōt | ...").
        if let splitIdx = raw.firstIndex(where: { $0.isWhitespace || $0 == "|" || $0 == "/" }) {
            let firstToken = String(raw[..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !firstToken.isEmpty, firstToken.count <= 40 {
                // Also handle concatenated 2x/3x repeat of the dictionary's lemma (e.g. query "notes" -> lemma "notenote").
                let foldedFirst = firstToken.lowercased()
                for reps in [3, 2] where foldedFirst.count >= reps * 2 && foldedFirst.count.isMultiple(of: reps) {
                    let chunkLen = foldedFirst.count / reps
                    let unit = String(foldedFirst.prefix(chunkLen))
                    if String(repeating: unit, count: reps) == foldedFirst {
                        let cleanHead = String(firstToken.prefix(chunkLen))
                        let rem = String(raw[splitIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        return (cleanHead, rem)
                    }
                }
                let rem = String(raw[splitIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (firstToken, rem)
            }
        }
        return (queryWord, raw)
    }

    private static func stripSyllabifiedDuplicate(from text: String, headword: String) -> String {
        guard let spaceIdx = text.firstIndex(where: { $0.isWhitespace }) else { return text }
        let token = String(text[..<spaceIdx])
        guard token.contains("·") || token.contains("•") else { return text }
        let plain = token
            .replacingOccurrences(of: "·", with: "")
            .replacingOccurrences(of: "•", with: "")
            .lowercased()
        if plain == headword.lowercased() {
            return String(text[spaceIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func extractDelimitedPrefix(
        from text: String,
        open: Character,
        close: Character,
        maxLength: Int
    ) -> (captured: String, remainder: String)? {
        guard text.first == open else { return nil }
        let afterOpen = text.index(after: text.startIndex)
        guard let closeIdx = text[afterOpen...].firstIndex(of: close) else { return nil }
        let captured = String(text[afterOpen..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !captured.isEmpty, captured.count <= maxLength else { return nil }
        let rem = String(text[text.index(after: closeIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (captured, rem)
    }

    private static func extractPinyinPrefix(from text: String) -> (captured: String, remainder: String)? {
        // Matches Pinyin like "máodùn" immediately before "A. noun" or Chinese/English sense.
        guard let spaceIdx = text.firstIndex(where: { $0.isWhitespace }) else { return nil }
        let token = String(text[..<spaceIdx])
        guard token.count >= 2, token.count <= 24 else { return nil }
        let isLatinWithTone = token.unicodeScalars.allSatisfy { s in
            (s.value >= 0x41 && s.value <= 0x7A)
                || (0x00C0...0x024F).contains(s.value)
                || (0x1E00...0x1EFF).contains(s.value)
                || s.value == 0x27 || s.value == 0x2019
        }
        guard isLatinWithTone else { return nil }
        // Ensure it isn't actually a part of speech or single uppercase section marker like "A."
        if partsOfSpeech.contains(token.lowercased()) { return nil }
        let rem = String(text[spaceIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (token, rem)
    }

    private static func extractPartOfSpeech(from text: String) -> (pos: String, remainder: String)? {
        var working = text
        // Optional bilingual section prefix like "A. " or "I\n"
        if working.count >= 3 {
            let prefix2 = working.prefix(2)
            let third = working[working.index(working.startIndex, offsetBy: 2)]
            if prefix2.first?.isUppercase == true, prefix2.last == ".", third.isWhitespace {
                let candidateRest = String(working.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let nested = matchLeadingPOS(in: candidateRest) {
                    return nested
                }
            }
        }
        // Optional Roman numeral line ("I\nnoun\n...")
        if let firstNL = working.firstIndex(of: "\n") {
            let firstLine = String(working[..<firstNL]).trimmingCharacters(in: .whitespaces)
            if ["I", "II", "III", "1"].contains(firstLine) {
                working = String(working[working.index(after: firstNL)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return matchLeadingPOS(in: working)
    }

    private static func matchLeadingPOS(in text: String) -> (pos: String, remainder: String)? {
        let lower = text.lowercased()
        for pos in partsOfSpeech {
            guard lower.hasPrefix(pos) else { continue }
            let endIdx = text.index(text.startIndex, offsetBy: pos.count)
            if endIdx == text.endIndex || text[endIdx].isWhitespace || text[endIdx] == "[" || text[endIdx] == "(" {
                let rem = String(text[endIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (pos, rem)
            }
        }
        return nil
    }

    private static func formatBodyText(_ body: String, headword: String) -> String {
        var text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Clean duplicated third-party Longman/LDOCE banners.
        text = text.replacingOccurrences(
            of: #"Word OriginWORD ORIGIN[^\s]*Origin:"#,
            with: "\nOrigin: ",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"ExamplesEXAMPLES FROM OTHER DICTIONARIES"#,
            with: "\n\nExamples:\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"EXAMPLES FROM THE CORPUS"#,
            with: "\n\nCorpus Examples:\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"ThesaurusTHESAURUS"#,
            with: "\n\nThesaurus:\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"Longman Language Activator"#,
            with: "\n\nRelated:\n",
            options: .regularExpression
        )

        // Add crisp visual breaks for standard Apple NOAD & Oxford Bilingual sense markers.
        text = text.replacingOccurrences(of: " • ", with: "\n• ")
        text = text.replacingOccurrences(of: "▸ ", with: "\n  ▸ ")
        text = text.replacingOccurrences(of: "► ", with: "\n► ")
        for marker in ["DERIVATIVES ", "ORIGIN ", "PHRASES ", "USAGE "] {
            text = text.replacingOccurrences(of: " \(marker)", with: "\n\n\(marker)")
        }
        for circled in ["② ", "③ ", "④ ", "⑤ ", "⑥ "] {
            text = text.replacingOccurrences(of: " \(circled)", with: "\n\(circled)")
        }
        for section in ["B. noun", "B. verb", "B. adjective", "B. adverb", "C. noun", "C. verb", "C. adjective"] {
            text = text.replacingOccurrences(of: " \(section)", with: "\n\n\(section)")
        }
        // Collapse 3+ consecutive newlines into 2 and trim.
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractConciseGloss(from cleanedBody: String, headword: String, partOfSpeech: String?) -> String {
        guard !cleanedBody.isEmpty else { return "" }

        // If Longman/LDOCE placed Origin/Examples first before a "► <headword> ..." definition,
        // prefer the actual headword gloss line for the concise row subtitle!
        let lowerHead = headword.lowercased()
        let lines = cleanedBody
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let firstLine = lines.first,
           firstLine.hasPrefix("Origin:") || firstLine.hasPrefix("[uncountable]") || firstLine.hasPrefix("Examples:") {
            let prefixNeedle = "► \(lowerHead) "
            if let matchLine = lines.first(where: { $0.lowercased().hasPrefix(prefixNeedle) }) {
                var stripped = String(matchLine.dropFirst(prefixNeedle.count)).trimmingCharacters(in: .whitespaces)
                if stripped.lowercased().hasPrefix("formal ") {
                    stripped = String(stripped.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                }
                return truncateGloss(stripped, limit: 120)
            }
        }

        // Standard NOAD / Bilingual: first non-empty line (skipping bare "[uncountable] literary" grammar tags if next line has gloss).
        var candidate = lines.first ?? cleanedBody
        if candidate.hasPrefix("[") && candidate.count < 42 && lines.count > 1 {
            candidate = lines[1]
        }
        // Strip leading "1 " sense number in subtitle for cleaner Spotlight readability.
        if candidate.hasPrefix("1 ") {
            candidate = String(candidate.dropFirst(2))
        }
        return truncateGloss(candidate, limit: 120)
    }

    private static func truncateGloss(_ text: String, limit: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > limit else { return singleLine }
        let prefix = String(singleLine.prefix(limit))
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > limit / 2 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }
}
