import Foundation
import Testing
@testable import PerglassesCore

@Suite struct SearchTextTests {
    @Test func stubsHaveWordsButNoProse() {
        for stub in ["DEBUG=true", "root = true", "#separator:pipe", "id,name,value", "User-agent: *", "# Ignore logs\n*.log"] {
            #expect(SearchText.hasWords(stub), "\(stub)")
            #expect(!SearchText.hasProse(stub), "\(stub)")
        }
        #expect(SearchText.hasProse("Buy milk, eggs and bread tomorrow"))
        #expect(!SearchText.hasProse("Meeting at 3"))
        #expect(!SearchText.hasProse("12 34 56 78 90"))
    }

    let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PerglassesTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    @Test func normalizedFoldsCompatibilityCharactersAndInvisibleFormatting() {
        #expect(SearchText.normalized("\u{FB01}le") == "file")                     // fi ligature
        #expect(SearchText.normalized("a\u{00AD}b") == "ab")                       // soft hyphen
        #expect(SearchText.normalized("a\u{200B}b") == "a b")                      // zero-width space breaks words
        #expect(SearchText.normalized("\u{FEFF}hello") == "hello")                 // BOM stripped
    }

    @Test func queryFormattingAndKindHintsWorkForEnglish() {
        #expect(Searcher.ftsQuery("payment error") == "\"payment\" OR \"error\"")
        #expect(Searcher.ftsQuery("payment err", prefixLast: true) == "\"payment\" OR \"err\"*")
        #expect(Searcher.kindHints("screenshot of invoice") == [.screenshot])
        #expect(Searcher.kindHints("zebra video clip") == [.video])
        #expect(Searcher.kindHints("podcast audio notes") == [.audio, .doc])
    }

    @Test func aWordInNoFileIsFoundAtTheStartOfLongerOnes() throws {
        let store = try IndexStore(directory: folder)
        func add(_ path: String, _ text: String, kind: FileKind = .doc, segment: SegmentKind = .chunk) throws {
            let id = try store.insert(Candidate(path: path, kind: kind, size: 1, mtime: 1, inode: UInt64(path.count),
                                                device: 1))
            try store.addSegment(file: id, kind: segment, modality: .text, loc: 1, text: text)
        }
        try add("/shots/settings.png", "Model picker: Grok4 (default)", kind: .screenshot, segment: .ocr)
        try add("/notes/wiki.txt", "Read the Grokipedia page about rivers.")
        try add("/notes/pets.txt", "The cat sleeps on the sofa.")
        try add("/notes/tags.txt", "Pick a category for each photo.")
        let searcher = try Searcher(store: store, loadVectors: false)
        // "grok" is in no file as a word. While it's typed (the last word as a prefix) and once typing stops, it finds
        // the same files.
        let typing = try searcher.search("grok", queryVector: nil, prefixLast: true)
        let stopped = try searcher.search("grok", queryVector: nil)
        #expect(Set(stopped.map(\.path)) == ["/shots/settings.png", "/notes/wiki.txt"])
        #expect(Set(typing.map(\.path)) == Set(stopped.map(\.path)))
        #expect(stopped.first { $0.path == "/shots/settings.png" }?.excerpt?.contains("«Grok4»") == true)
        // Another word with it: both count.
        #expect(try searcher.search("grok rivers", queryVector: nil).map(\.path) == ["/notes/wiki.txt", "/shots/settings.png"])
        // A word that's in a file as typed stays whole: "cat" isn't "category". So do two letters.
        #expect(try searcher.search("cat", queryVector: nil).map(\.path) == ["/notes/pets.txt"])
        #expect(try searcher.search("gr", queryVector: nil).isEmpty)
    }

    @Test func schemaOneMigratesToTheCurrentSchema() throws {
        // An index as schema 1 made it: SQLite's default tokenizer, screenshots' OCR with a vector,
        // its vectors named by the llama.cpp build.
        let built = "google/embeddinggemma-2@bfcd298 llama.cpp-b11461-metal text-q8_0+mmproj-q8_0"
        let db = try Database(path: folder.appendingPathComponent("index.sqlite").path)
        try db.execute("""
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, kind TEXT NOT NULL,
                size INTEGER NOT NULL, mtime REAL NOT NULL, inode INTEGER NOT NULL, device INTEGER NOT NULL,
                state TEXT NOT NULL DEFAULT 'pending', detail TEXT, info TEXT, indexed_at REAL);
            CREATE TABLE segments(id INTEGER PRIMARY KEY, file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                kind TEXT NOT NULL, modality TEXT NOT NULL, loc REAL, loc_end REAL, excerpt TEXT, vec BLOB);
            CREATE VIRTUAL TABLE fts USING fts5(name, body, tokenize = 'porter unicode61 remove_diacritics 2');
            INSERT INTO files VALUES(1, '/d/notes.txt', 'doc', 1, 1, 1, 1, 'done', NULL, NULL, 1);
            INSERT INTO segments VALUES(1, 1, 'chunk', 'text', 1, NULL, NULL, NULL);
            INSERT INTO fts(rowid, name, body) VALUES(1, '', 'The library closes at eight in the evening.');
            INSERT INTO files VALUES(2, '/d/shot.png', 'screenshot', 1, 1, 2, 1, 'done', NULL, NULL, 1);
            INSERT INTO segments VALUES(2, 2, 'ocr', 'text', NULL, NULL, 'Booking K7Q2LM', zeroblob(1536));
            INSERT INTO fts(rowid, name, body) VALUES(2, '', 'Booking K7Q2LM');
            INSERT INTO meta VALUES('fingerprint', '\(built) | photo140 shot280 page280 frame70/3.0s audio30.0/25.0s');
            INSERT INTO meta VALUES('vector_source', '\(built)');
            PRAGMA user_version = 1;
            """)
        let store = try IndexStore(directory: folder)
        var version: Int64 = 0
        try store.db.query("PRAGMA user_version") { version = $0.int(0) }
        #expect(version == IndexStore.schemaVersion)
        let searcher = try Searcher(store: store, loadVectors: false)
        #expect(try searcher.search("library", queryVector: nil).map(\.path) == ["/d/notes.txt"])
        // Schema 3: the screenshot's words are for keyword search only.
        var vectors = -1
        try store.db.query("SELECT COUNT(vec) FROM segments WHERE kind = 'ocr'") { vectors = Int($0.int(0)) }
        #expect(vectors == 0)
        #expect(try searcher.search("K7Q2LM", queryVector: nil).map(\.path) == ["/d/shot.png"])
        // Schema 4: the vectors are named by their version, not by the llama.cpp build that made them.
        let named = "google/embeddinggemma-2@bfcd298 llama.cpp-vectors1 text-q8_0+mmproj-q8_0"
        #expect(try store.meta("vector_source") == named)
        #expect(try store.meta("fingerprint")?.hasPrefix(named + " | ") == true)
        // Schema 5 (long files finished later, `LongFilesTests`) leaves short ones as they were.
        #expect(try store.unfinishedCount() == (0, 0))
    }

    @Test func landmarkFindsThePageInPreview() {
        let pages = ["Quarterly business review\nRevenue grew in Japan and Europe.",
                     "Hiking trip to Mount Fuji\nWe took the Yoshida trail from the fifth station in Japan."]
        // A word that's on that page, preferring one that isn't on an earlier page…
        #expect(Landmark.find(page: 2, texts: pages, words: ["japan", "Yoshida"]) == "Yoshida")
        // …else any that is.
        #expect(Landmark.find(page: 2, texts: pages, words: ["japan", "bread"]) == "Japan")
        #expect(Landmark.find(page: 2, texts: pages, words: ["bread"]) == nil)
        #expect(Landmark.find(page: 1, texts: pages, words: ["japan"]) == nil)   // opens there anyway
    }

    @Test func matchesAreWholeWordsShownAsWritten() {
        let english = "Sunday trip: day two in the Library."
        #expect(SearchText.matches(of: "day", in: english).map { String(english[$0]) } == ["day"])   // not in "Sunday"
        #expect(SearchText.matches(of: "library", in: english).map { String(english[$0]) } == ["Library"])
    }

    @Test func snippetsQuoteTheTextAsWritten() {
        let text = "The downtown public library closes at eight in the evening on Thursday."
        let snippet = SearchText.snippet(text, terms: ["library"])
        #expect(snippet?.contains("«library»") == true)
        #expect(SearchText.snippet(text, terms: ["missing"]) == nil)
    }
}
