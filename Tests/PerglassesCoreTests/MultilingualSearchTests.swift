import Foundation
import Testing
@testable import PerglassesCore
#if canImport(Vision)
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Vision
#endif

@Suite struct MultilingualSearchTests {
    // MARK: - MultilingualSearchNormalizer: Global Script Folding & Transliteration

    @Test func latinDiacriticsLigaturesAndSpecialLettersFoldCleanly() {
        #expect(MultilingualSearchNormalizer.fold("café") == "cafe")
        #expect(MultilingualSearchNormalizer.fold("über") == "uber")
        #expect(MultilingualSearchNormalizer.fold("Straße") == "strasse")
        #expect(MultilingualSearchNormalizer.fold("GROẞ") == "gross")
        #expect(MultilingualSearchNormalizer.fold("naïve") == "naive")
        #expect(MultilingualSearchNormalizer.fold("garçon") == "garcon")
        #expect(MultilingualSearchNormalizer.fold("Español") == "espanol")
        #expect(MultilingualSearchNormalizer.fold("Tiếng Việt") == "tieng viet")
        #expect(MultilingualSearchNormalizer.fold("Đà Nẵng") == "da nang")
        #expect(MultilingualSearchNormalizer.fold("Łódź") == "lodz")
        #expect(MultilingualSearchNormalizer.fold("İstanbul") == "istanbul")
        #expect(MultilingualSearchNormalizer.fold("Diyarbakır") == "diyarbakir")
        #expect(MultilingualSearchNormalizer.fold("København") == "kobenhavn")
        #expect(MultilingualSearchNormalizer.fold("Ålborg") == "alborg")
        #expect(MultilingualSearchNormalizer.fold("Cæsar") == "caesar")
        #expect(MultilingualSearchNormalizer.fold("Cœur") == "coeur")
    }

    @Test func chineseTraditionalSimplifiedAndPinyinTransliteration() throws {
        // Traditional <-> Simplified equivalence
        #expect(MultilingualSearchNormalizer.fold("繁體") == MultilingualSearchNormalizer.fold("繁体"))
        #expect(MultilingualSearchNormalizer.fold("備忘錄") == MultilingualSearchNormalizer.fold("备忘录"))
        #expect(MultilingualSearchNormalizer.fold("臺灣") == MultilingualSearchNormalizer.fold("台湾"))

        // Full Pinyin & initials
        let wx = try #require(MultilingualSearchNormalizer.chinesePinyin("微信"))
        #expect(wx.spaced == "wei xin")
        #expect(wx.compact == "weixin")
        #expect(wx.initials == "wx")

        let bwl = try #require(MultilingualSearchNormalizer.chinesePinyin("備忘錄"))
        #expect(bwl.spaced == "bei wang lu")
        #expect(bwl.compact == "beiwanglu")
        #expect(bwl.initials == "bwl")
    }

    @Test func japaneseKanaEquivalenceAndKanjiRomaji() throws {
        // Hiragana <-> Katakana equivalence
        #expect(MultilingualSearchNormalizer.fold("サファリ") == MultilingualSearchNormalizer.fold("さふぁり"))
        #expect(MultilingualSearchNormalizer.fold("メモ") == MultilingualSearchNormalizer.fold("めも"))
        #expect(MultilingualSearchNormalizer.fold("カギ") == MultilingualSearchNormalizer.fold("かぎ"))

        // Romaji transliteration for Kana & Kanji
        let safari = try #require(MultilingualSearchNormalizer.japaneseRomaji("サファリ"))
        #expect(safari.compact == "safari")

        let kagiKanji = try #require(MultilingualSearchNormalizer.japaneseRomaji("鍵"))
        #expect(kagiKanji.compact == "kagi")

        let kagiKana = try #require(MultilingualSearchNormalizer.japaneseRomaji("かぎ"))
        #expect(kagiKana.compact == "kagi")
    }

    @Test func koreanHangulChoseongAndRevisedRomanization() {
        #expect(MultilingualSearchNormalizer.hangulChoseong(of: "카카오톡") == "ㅋㅋㅇㅌ")
        #expect(MultilingualSearchNormalizer.hangulChoseong(of: "카톡") == "ㅋㅌ")
        #expect(MultilingualSearchNormalizer.isHangulChoseongQuery("ㅋㅌ"))
        #expect(!MultilingualSearchNormalizer.isHangulChoseongQuery("카톡"))
        // Leading Jamo (U+110F U+1110) normalizes to Compatibility Jamo (ㅋㅌ)
        #expect(MultilingualSearchNormalizer.hangulChoseong(of: "\u{110F}\u{1110}") == "ㅋㅌ")

        #expect(MultilingualSearchNormalizer.koreanRomanized("카카오톡") == "kakaotok")
        #expect(MultilingualSearchNormalizer.koreanRomanized("카톡") == "katok")
        #expect(MultilingualSearchNormalizer.koreanRomanized("메모") == "memo")
    }

    @Test func rtlArabicHebrewCyrillicGreekThaiAndIndicScripts() {
        // Arabic: harakat/tashkeel stripped, Alef/Teh Marbuta/Alef Maksura normalized
        #expect(MultilingualSearchNormalizer.fold("مَرْحَبًا أَحْمَد") == MultilingualSearchNormalizer.fold("مرحبا احمد"))
        #expect(MultilingualSearchNormalizer.fold("القاهرة") == MultilingualSearchNormalizer.fold("القاهره"))
        #expect(MultilingualSearchNormalizer.fold("إسلام") == MultilingualSearchNormalizer.fold("اسلام"))
        #expect(MultilingualSearchNormalizer.containsRTL("القاهرة"))

        // Hebrew: niqqud stripped
        #expect(MultilingualSearchNormalizer.fold("שָׁלוֹם עוֹלָם") == "שלום עולם")
        #expect(MultilingualSearchNormalizer.containsRTL("שלום"))

        // Cyrillic: case folded and ё -> е
        #expect(MultilingualSearchNormalizer.fold("Ёжик Привет") == "ежик привет")

        // Greek: tonos stripped and final sigma folded
        #expect(MultilingualSearchNormalizer.fold("Αθήνα Κόσμος") == "αθηνα κοσμοσ")

        // Thai: NLTokenizer segments space-free Thai text cleanly
        let thaiTokens = MultilingualSearchNormalizer.tokenizeWithNL("สวัสดีครับประเทศไทย")
        #expect(thaiTokens.contains("สวัสดี"))
        #expect(thaiTokens.contains("ไทย"))

        // Devanagari & Bengali preserved without corrupting vowel signs
        #expect(MultilingualSearchNormalizer.fold("नमस्ते दुनिया") == "नमस्ते दुनिया")
        #expect(MultilingualSearchNormalizer.fold("কলকাতায় বৃষ্টি হচ্ছে") == "কলকাতায় বৃষ্টি হচ্ছে")
    }

    // MARK: - Script-Aware SearchText.hasProse

    @Test func scriptAwareHasProseHandlesSpaceFreeAndNonLatinScripts() {
        // Space-free CJK/Japanese/Thai/Korean scripts trigger vector search cleanly
        #expect(SearchText.hasProse("今天去公园散步"))
        #expect(SearchText.hasProse("東京の天気を調べる"))
        #expect(SearchText.hasProse("สวัสดีครับ"))
        #expect(SearchText.hasProse("카카오톡 대화"))
        #expect(SearchText.hasProse("인공지능"))

        // Very short 2-char CJK/Kana/Hangul labels remain keyword-only
        #expect(!SearchText.hasProse("微信"))
        #expect(!SearchText.hasProse("メモ"))
        #expect(!SearchText.hasProse("카톡"))

        // Other non-Latin scripts (>= 2 non-Latin words)
        #expect(SearchText.hasProse("مرحبا بالعالم"))
        #expect(SearchText.hasProse("שלום עולם"))
        #expect(SearchText.hasProse("Привет мир"))
        #expect(SearchText.hasProse("কলকাতায় বৃষ্টি হচ্ছে"))
        #expect(SearchText.hasProse("नमस्ते दुनिया"))

        // Latin stubs still rejected; Latin prose still accepted
        #expect(!SearchText.hasProse("DEBUG=true"))
        #expect(!SearchText.hasProse("Meeting at 3"))
        #expect(!SearchText.hasProse("12 34 56 78 90"))
        #expect(SearchText.hasProse("Buy milk, eggs and bread tomorrow"))
    }

    // MARK: - Space-Free Multilingual FTS5 + Snippets + Non-Destructive Schema 5 -> 6 Migration

    @Test func spaceFreeMultilingualFTS5AndSnippetsAcrossAllScripts() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesMultilingualFTS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try IndexStore(directory: dir)
        var nextInode: UInt64 = 1
        func add(_ path: String, _ text: String) throws {
            let id = try store.insert(Candidate(path: path, kind: .doc, size: 100, mtime: 1, inode: nextInode, device: 1))
            nextInode += 1
            try store.addSegment(file: id, kind: .chunk, modality: .text, loc: 1, text: text)
        }

        try add("/docs/zh-simp.txt", "微信聊天记录导出以及人工智能研究报告")
        try add("/docs/zh-trad.txt", "這是繁體中文備忘錄檔案")
        try add("/docs/ja.txt", "東京の天気を調べるサファリの設定メモ")
        try add("/docs/ko.txt", "카카오톡에서 중요한 메시지를 보냈습니다")
        try add("/docs/th.txt", "สวัสดีครับประเทศไทยและกรุงเทพมหานคร")
        try add("/docs/eu.txt", "Die Straße in München führt zum Café für Tiếng Việt und Łódź in København")
        try add("/docs/ar.txt", "مَرْحَبًا أَحْمَد في القاهرة الكبرى")
        try add("/docs/he.txt", "שָׁלוֹם עוֹלָם מִירוּשָׁלַיִם")
        try add("/docs/ru.txt", "Ёжик в тумане идёт домой")

        let searcher = try Searcher(store: store, loadVectors: false)

        // Chinese Simplified: space-free substrings & cross-word bigrams
        let zhHit1 = try searcher.search("聊天", queryVector: nil)
        #expect(zhHit1.map(\.path) == ["/docs/zh-simp.txt"])
        #expect(zhHit1.first?.excerpt?.contains("«聊天»") == true)

        // Arbitrary 2-char & 3-char substrings across word boundaries
        #expect(try searcher.search("工智", queryVector: nil).map(\.path) == ["/docs/zh-simp.txt"])
        #expect(try searcher.search("记录导", queryVector: nil).map(\.path) == ["/docs/zh-simp.txt"])

        // Chinese Traditional <-> Simplified cross-script match
        let tradHit = try searcher.search("繁体", queryVector: nil)
        #expect(tradHit.map(\.path) == ["/docs/zh-trad.txt"])
        #expect(tradHit.first?.excerpt?.contains("«繁體»") == true)
        #expect(try searcher.search("备忘录", queryVector: nil).map(\.path) == ["/docs/zh-trad.txt"])

        // Japanese: Kanji + Hiragana query matching Katakana doc
        #expect(try searcher.search("天気", queryVector: nil).map(\.path) == ["/docs/ja.txt"])
        let kanaHit = try searcher.search("さふぁり", queryVector: nil)
        #expect(kanaHit.map(\.path) == ["/docs/ja.txt"])
        #expect(kanaHit.first?.excerpt?.contains("«サファリ»") == true)

        // Korean: particle-attached noun matched cleanly
        #expect(try searcher.search("카카오톡", queryVector: nil).map(\.path) == ["/docs/ko.txt"])

        // Thai: space-free word segmentation via NLTokenizer
        #expect(try searcher.search("ประเทศไทย", queryVector: nil).map(\.path) == ["/docs/th.txt"])
        #expect(try searcher.search("สวัสดี", queryVector: nil).map(\.path) == ["/docs/th.txt"])

        // European diacritics, ligatures & special letters
        #expect(try searcher.search("strasse", queryVector: nil).map(\.path) == ["/docs/eu.txt"])
        #expect(try searcher.search("cafe", queryVector: nil).map(\.path) == ["/docs/eu.txt"])
        #expect(try searcher.search("tieng viet", queryVector: nil).map(\.path) == ["/docs/eu.txt"])
        #expect(try searcher.search("lodz", queryVector: nil).map(\.path) == ["/docs/eu.txt"])
        #expect(try searcher.search("kobenhavn", queryVector: nil).map(\.path) == ["/docs/eu.txt"])

        // Arabic & Hebrew diacritic-stripped & letter-normalized matching
        #expect(try searcher.search("احمد", queryVector: nil).map(\.path) == ["/docs/ar.txt"])
        #expect(try searcher.search("القاهره", queryVector: nil).map(\.path) == ["/docs/ar.txt"])
        #expect(try searcher.search("שלום", queryVector: nil).map(\.path) == ["/docs/he.txt"])

        // Cyrillic ё <-> е
        #expect(try searcher.search("ежик", queryVector: nil).map(\.path) == ["/docs/ru.txt"])
    }

    @Test func schemaFiveMigratesNonDestructivelyToSchemaSixPreservingAllVectors() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesMigrationV6-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let expectedVector = FakeEmbedder.vector(for: "preserved-embedding-177k")
        let expectedBlob = Vectors.half(expectedVector)

        // Construct a realistic Schema 5 DB with existing vectors + ASCII + space-free multilingual text
        do {
            let db = try Database(path: dir.appendingPathComponent("index.sqlite").path)
            try db.execute("""
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
                    size INTEGER NOT NULL, mtime REAL NOT NULL, inode INTEGER NOT NULL, device INTEGER NOT NULL,
                    state TEXT NOT NULL DEFAULT 'pending', detail TEXT, info TEXT, indexed_at REAL);
                CREATE INDEX files_inode ON files(device, inode);
                CREATE INDEX files_state ON files(state, kind);
                CREATE TABLE segments(id INTEGER PRIMARY KEY, file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL, modality TEXT NOT NULL, loc REAL, loc_end REAL, excerpt TEXT, vec BLOB);
                CREATE INDEX segments_file ON segments(file);
                CREATE VIRTUAL TABLE fts USING fts5(name, body, original UNINDEXED,
                    tokenize = "porter unicode61 remove_diacritics 2 categories 'L* N* Co M*'");
                INSERT INTO files VALUES(1, '/d/ascii.txt', 'doc', 50, 1, 1, 1, 'done', NULL, NULL, 1);
                INSERT INTO segments VALUES(1, 1, 'chunk', 'text', 1, NULL, 'Plain ASCII text', ?);
                INSERT INTO fts(rowid, name, body, original) VALUES(1, '', 'Plain ASCII text', NULL);
                INSERT INTO files VALUES(2, '/d/zh.txt', 'doc', 50, 1, 2, 1, 'done', NULL, NULL, 1);
                INSERT INTO segments VALUES(2, 2, 'chunk', 'text', 1, NULL, '微信聊天记录导出', ?);
                INSERT INTO fts(rowid, name, body, original) VALUES(2, '', '微信聊天记录导出', NULL);
                INSERT INTO files VALUES(3, '/d/de.txt', 'doc', 50, 1, 3, 1, 'done', NULL, NULL, 1);
                INSERT INTO segments VALUES(3, 3, 'chunk', 'text', 1, NULL, 'Große Straße', ?);
                INSERT INTO fts(rowid, name, body, original) VALUES(3, '', 'Große Straße', NULL);
                PRAGMA user_version = 5;
                """)
            try db.run("UPDATE segments SET vec = ? WHERE id IN (1, 2, 3)", [.blob(expectedBlob)])
        }

        // Open with IndexStore -> triggers Schema 5 -> 6 migration
        let store = try IndexStore(directory: dir)
        var version: Int64 = 0
        try store.db.query("PRAGMA user_version") { version = $0.int(0) }
        #expect(version == IndexStore.schemaVersion)

        // All 3 vectors must survive byte-for-byte untouched!
        var preservedBlobs: [Data] = []
        try store.db.query("SELECT vec FROM segments ORDER BY id") { row in
            if let blob = row.blob(0) { preservedBlobs.append(blob) }
        }
        #expect(preservedBlobs.count == 3)
        #expect(preservedBlobs.allSatisfy { $0 == expectedBlob })

        // Pure-ASCII row kept `original` NULL (not needlessly rewritten)
        var asciiOriginal: String? = "sentinel"
        try store.db.query("SELECT original FROM fts WHERE rowid = 1") { asciiOriginal = $0.text(0) }
        #expect(asciiOriginal == nil)

        // Space-free Chinese & German ligature rows are now immediately searchable!
        let searcher = try Searcher(store: store, loadVectors: false)
        #expect(try searcher.search("聊天", queryVector: nil).map(\.path) == ["/d/zh.txt"])
        #expect(try searcher.search("strasse", queryVector: nil).map(\.path) == ["/d/de.txt"])
        #expect(try searcher.search("Plain ASCII", queryVector: nil).map(\.path) == ["/d/ascii.txt"])
        // Original text preserved intact for previews
        #expect(try searcher.text(ofSegment: 2) == "微信聊天记录导出")
        #expect(try searcher.text(ofSegment: 3) == "Große Straße")
    }

    // MARK: - Automatic Multilingual Vision OCR & Regular Photo OCR

    #if canImport(Vision)
    @Test func visionOCRUsesAutomaticLanguageDetectionAndIndexesRegularPhotos() throws {
        // 1. Verify VNRecognizeTextRequest is configured with automaticallyDetectsLanguage == true
        let req = OCR.makeRequest()
        #expect(req.automaticallyDetectsLanguage == true)
        #expect(req.recognitionLevel == .accurate)
        #expect(req.usesLanguageCorrection == true)

        // 2. Render a regular JPEG photo (NOT a screenshot!) containing multilingual text
        let rawDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerglassesPhotoOCR-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
        let dir = URL(fileURLWithPath: FolderSelection.realPath(rawDir.path))
        let photosDir = dir.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let photoURL = photosDir.appendingPathComponent("vacation_receipt.jpg")
        try Self.writeTextJPEG(lines: ["Cafe Strasse QX9041", "微信备忘录"], to: photoURL)

        let store = try IndexStore(directory: dir.appendingPathComponent("index"))
        let indexer = try Indexer(store: store, options: IndexOptions(), makeEmbedder: { FakeEmbedder() })
        _ = try indexer.sync([photosDir])
        _ = try indexer.run()

        // Confirm it was classified as a regular .image (NOT .screenshot)
        var fileKind: String?
        try store.db.query("SELECT kind FROM files WHERE path = ?", [.text(photoURL.path)]) { fileKind = $0.text(0) }
        #expect(fileKind == FileKind.image.rawValue)

        // Confirm both .image (vector) and .ocr (keyword-only, vec IS NULL) segments exist
        var segKinds: [String] = []
        var ocrVectors = -1
        try store.db.query("SELECT kind FROM segments WHERE kind != 'name' ORDER BY id") {
            segKinds.append($0.text(0) ?? "")
        }
        try store.db.query("SELECT COUNT(vec) FROM segments WHERE kind = 'ocr'") {
            ocrVectors = Int($0.int(0))
        }
        #expect(segKinds == ["image", "ocr"])
        #expect(ocrVectors == 0)

        // Confirm keyword search finds the regular photo by BOTH Latin and Chinese OCR text
        let searcher = try Searcher(store: store, loadVectors: false)
        #expect(try searcher.search("QX9041", queryVector: nil).map(\.path) == [photoURL.path])
        #expect(try searcher.search("备忘录", queryVector: nil).map(\.path) == [photoURL.path])
    }

    private static func writeTextJPEG(lines: [String], to url: URL) throws {
        let width = 1000, height = 400
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for (idx, text) in lines.enumerated() {
            let fontName = idx == 0 ? "Helvetica" : "PingFangSC-Regular"
            let font = CTFontCreateWithName(fontName as CFString, 56, nil)
            let attr = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
            ])
            let ctLine = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 40, y: CGFloat(height - 120 - idx * 120))
            CTLineDraw(ctLine, ctx)
        }

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    #endif
}
