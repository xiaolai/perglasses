import Foundation

/// Text the way keyword search keeps it and matches it, so that a word is found however it was typed or extracted.
public enum SearchText {
    /// NFKC compatibility folding (ligatures like "ﬁ" become plain ASCII letters) with invisible formatting characters stripped.
    public static func normalized(_ text: String) -> String {
        let compatible = text.precomposedStringWithCompatibilityMapping
        var scalars = String.UnicodeScalarView()
        for scalar in compatible.unicodeScalars {
            switch scalar.value {
            case 0x200B: scalars.append(" ")   // zero-width space: word break
            case 0x00AD, 0x061C, 0x200C...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                continue                         // joiners, direction marks, soft hyphen, BOM
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Folded, script-segmented text for FTS5 keyword indexing (`IndexStore`).
    /// Pure ASCII passes through unchanged; multilingual and space-free scripts are folded & segmented.
    public static func indexable(_ text: String) -> String {
        MultilingualSearchNormalizer.indexableForFTS(text)
    }

    /// Whether text says something in words: at least a fifth of non-whitespace characters are letters.
    /// A data dump or a table of numbers gets keyword search only.
    public static func hasWords(_ text: String) -> Bool {
        var letters = 0, others = 0
        for scalar in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            if CharacterSet.letters.contains(scalar) { letters += 1 } else { others += 1 }
        }
        return letters > 0 && letters * 4 >= others
    }

    /// Enough prose for a vector: `hasWords`, plus script-aware prose thresholds:
    /// - Space-free scripts & Hangul (Chinese, Japanese, Korean, Thai, Lao, Khmer, Myanmar): `>= 4` script characters.
    /// - Other non-Latin scripts (Arabic, Hebrew, Cyrillic, Greek, Devanagari, Bengali, etc.): `>= 2` non-Latin words.
    /// - Latin scripts: `>= 4` whitespace-separated words with a letter (so short stubs like `DEBUG=true` or
    ///   `Meeting at 3` stay keyword-only and don't collapse toward the model's generic centre).
    public static func hasProse(_ text: String) -> Bool {
        guard hasWords(text) else { return false }

        var spaceFreeOrHangulChars = 0
        for character in text {
            var isTargetScript = false
            for scalar in character.unicodeScalars {
                if MultilingualSearchNormalizer.isSpaceFreeScalar(scalar)
                    || MultilingualSearchNormalizer.isHangulScalar(scalar) {
                    if CharacterSet.letters.contains(scalar) {
                        isTargetScript = true
                        break
                    }
                }
            }
            if isTargetScript {
                spaceFreeOrHangulChars += 1
                if spaceFreeOrHangulChars >= 4 { return true }
            }
        }

        var latinWords = 0
        var nonLatinWords = 0
        for word in text.split(whereSeparator: \.isWhitespace) {
            var hasLetter = false
            var hasNonLatin = false
            for scalar in word.unicodeScalars {
                if CharacterSet.letters.contains(scalar) {
                    hasLetter = true
                    if MultilingualSearchNormalizer.isNonLatinLetter(scalar) {
                        hasNonLatin = true
                        break
                    }
                }
            }
            if hasNonLatin {
                nonLatinWords += 1
                if nonLatinWords >= 2 { return true }
            } else if hasLetter {
                latinWords += 1
            }
            if latinWords + nonLatinWords >= 4 { return true }
        }
        return false
    }

    /// Where `word` is in `text` as keyword search would find it (multilingual-folded, ignoring case, diacritics,
    /// Traditional/Simplified, Katakana/Hiragana, Arabic/Hebrew marks), as ranges of the text as written.
    public static func matches(of word: String, in text: String) -> [Range<String.Index>] {
        let needle = MultilingualSearchNormalizer.fold(word)
        guard !needle.isEmpty else { return [] }
        let isSpaceFree = MultilingualSearchNormalizer.containsSpaceFreeScript(needle)
        let folded = Folded(text)
        let haystack = folded.text as NSString
        var found: [Range<String.Index>] = []
        var searchRange = NSRange(location: 0, length: haystack.length)
        while found.count < 500 {
            let hit = haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
            guard hit.location != NSNotFound else { break }
            searchRange = NSRange(location: hit.upperBound, length: haystack.length - hit.upperBound)
            guard let range = folded.original(hit) else { continue }
            if !isSpaceFree {
                if range.lowerBound > text.startIndex, isSpacedWordCharacter(text[text.index(before: range.lowerBound)]) {
                    continue
                }
                if range.upperBound < text.endIndex, isSpacedWordCharacter(text[range.upperBound]) {
                    continue
                }
            }
            if let last = found.last, last.overlaps(range) { continue }
            found.append(range)
        }
        return found
    }

    /// One line from `text` around the first of `terms` it has, the terms marked « » as SQLite's snippet() marks them:
    /// the excerpt of a keyword match, from the text as it's written. Nil when none of the terms is in it.
    public static func snippet(_ text: String, terms: [String], words: Int = 12) -> String? {
        let marks = terms.flatMap { matches(of: $0, in: text) }.sorted { $0.lowerBound < $1.lowerBound }
        guard let first = marks.first else { return nil }
        // About `words` words (or bounded characters for space-free scripts), starting a few before the first match.
        let maxCharsBefore = max(24, words * 3)
        let maxCharsAfter = max(60, words * 8)
        var start = first.lowerBound, before = 0, charsBefore = 0
        while start > text.startIndex, before < words / 3, charsBefore < maxCharsBefore {
            start = text.index(before: start)
            charsBefore += 1
            if text[start].isWhitespace, start < first.lowerBound, !text[text.index(after: start)].isWhitespace {
                before += 1
            }
        }
        if start > text.startIndex, text[start].isWhitespace { start = text.index(after: start) }
        var end = first.upperBound, after = 0, charsAfter = 0
        while end < text.endIndex, after < words - before, charsAfter < maxCharsAfter {
            if text[end].isWhitespace { after += 1 }
            end = text.index(after: end)
            charsAfter += 1
        }
        var out = start > text.startIndex ? "…" : ""
        var cursor = start
        for mark in marks where mark.lowerBound >= start && mark.upperBound <= end && mark.lowerBound >= cursor {
            out += text[cursor..<mark.lowerBound] + "«" + text[mark] + "»"
            cursor = mark.upperBound
        }
        out += text[cursor..<end] + (end < text.endIndex ? "…" : "")
        return out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func isSpacedWordCharacter(_ character: Character) -> Bool {
        if character.unicodeScalars.contains(where: MultilingualSearchNormalizer.isSpaceFreeScalar) {
            return false
        }
        return character.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// `text` folded one character at a time, remembering where each piece came from.
    private struct Folded {
        let text: String
        /// For each UTF-16 unit of `text`, the original character it came from.
        private let origin: [String.Index]
        private let source: String

        init(_ source: String) {
            self.source = source
            var text = "", origin: [String.Index] = []
            var index = source.startIndex
            for character in source {
                let piece = MultilingualSearchNormalizer.fold(String(character))
                text += piece
                origin += Array(repeating: index, count: piece.utf16.count)
                index = source.index(after: index)
            }
            self.text = text
            self.origin = origin
        }

        /// The characters of the source that `range` (in `text`) came from.
        func original(_ range: NSRange) -> Range<String.Index>? {
            guard range.length > 0, range.upperBound <= origin.count else { return nil }
            let first = origin[range.location], last = origin[range.upperBound - 1]
            return first..<source.index(after: last)
        }
    }
}

/// Words to search for in a PDF so its page is among the matches (Preview, opened the way Spotlight opens documents,
/// fills its search with them and lists the matches by page).
public enum Landmark {
    /// `texts`: the PDF's own text (what the app searches, as PDFKit reads it) of pages 1 through `page`. The first of
    /// `words` that's on that page, spelled as the page spells it, preferring one that isn't on an earlier page. Nil for
    /// page 1 (it opens there anyway), or when none of the words is on it.
    public static func find(page: Int, texts: [String], words: [String]) -> String? {
        guard page > 1, texts.count >= page else { return nil }
        let target = texts[page - 1]
        let before = texts.prefix(page - 1).map { SearchText.normalized($0).lowercased() }
        let onPage = words.filter { $0.count >= 3 }.compactMap { word in
            SearchText.matches(of: word, in: target).first.map { String(target[$0]) }
        }
        return onPage.first { word in !before.contains { $0.contains(SearchText.normalized(word).lowercased()) } }
            ?? onPage.first
    }
}
