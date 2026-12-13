import Darwin
import Foundation
import PerglassesCore

/// An installed macOS Apple Shortcut discovered via `/usr/bin/shortcuts list`.
public struct ShortcutItem: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let name: String
    public var folder: String?
    public var quickKey: String?
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    private enum CodingKeys: String, CodingKey {
        case id, name, folder, quickKey
    }

    public init(name: String, folder: String? = nil, quickKey: String? = nil) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = "shortcut:\(cleanName)"
        self.name = cleanName
        let cleanFolder = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.folder = (cleanFolder?.isEmpty == false) ? cleanFolder : nil
        self.quickKey = QuickKeyNormalizer.normalize(quickKey)
        var aliases: [String] = []
        if let f = self.folder { aliases.append(f) }
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: cleanName,
            aliases: aliases
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = try container.decode(String.self, forKey: .name)
        let decodedFolder = try container.decodeIfPresent(String.self, forKey: .folder)
        let decodedQuickKey = try container.decodeIfPresent(String.self, forKey: .quickKey)
        self.init(name: decodedName, folder: decodedFolder, quickKey: decodedQuickKey)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(folder, forKey: .folder)
        try container.encodeIfPresent(quickKey, forKey: .quickKey)
    }

    public static func == (lhs: ShortcutItem, rhs: ShortcutItem) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.folder == rhs.folder && lhs.quickKey == rhs.quickKey
    }
}

/// A matched Apple Shortcut entry carrying any inline parameter text typed after the Quick Key or shortcut name.
public struct ShortcutMatch: Equatable, Sendable {
    public let item: ShortcutItem
    /// Optional inline input argument typed after the Quick Key or shortcut name (e.g. `"nr buy milk"` -> `"buy milk"`).
    public let argument: String
    /// Non-nil when matched via an exact 2–4 character Quick Key (promotes immediately to Rank #1).
    public let matchedQuickKey: String?
    public let score: Double

    public init(item: ShortcutItem, argument: String = "", matchedQuickKey: String? = nil, score: Double) {
        self.item = item
        self.argument = argument
        self.matchedQuickKey = matchedQuickKey
        self.score = score
    }

    public var isExactQuickKeyMatch: Bool { matchedQuickKey != nil }
}

/// Shared normalizer/validator for 2–4 character Quick Keys across `.pgflow` workflows and Apple Shortcuts.
public nonisolated enum QuickKeyNormalizer {
    public static let minLength = 2
    public static let maxLength = 4

    /// Normalizes a Quick Key candidate to lowercase ASCII alphanumeric (`2...4` chars), or `nil` if empty/invalid.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard cleaned.count >= minLength, cleaned.count <= maxLength else { return nil }
        guard cleaned.unicodeScalars.allSatisfy({
            ($0.value >= 0x30 && $0.value <= 0x39) // 0-9
                || ($0.value >= 0x61 && $0.value <= 0x7A) // a-z
        }) else {
            return nil
        }
        return cleaned
    }

    /// Splits a raw query into `(firstTokenLowercased, trailingArgument)` for Quick Key / keyword matching.
    public static func splitFirstToken(_ rawQuery: String) -> (token: String, argument: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }
        if let spaceIdx = trimmed.firstIndex(where: \.isWhitespace) {
            let token = String(trimmed[..<spaceIdx]).lowercased()
            let arg = String(trimmed[spaceIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (token, arg)
        }
        return (trimmed.lowercased(), "")
    }
}

/// Result of executing an Apple Shortcut via `/usr/bin/shortcuts run`.
public struct ShortcutRunResult: Equatable, Sendable {
    public let succeeded: Bool
    public let output: String
    public let errorMessage: String?

    public init(succeeded: Bool, output: String, errorMessage: String? = nil) {
        self.succeeded = succeeded
        self.output = output
        self.errorMessage = errorMessage
    }
}

/// Asynchronous, non-blocking Apple Shortcuts CLI bridge (`/usr/bin/shortcuts`) with disk/memory caching,
/// `G1` multilingual matching, 2-letter Quick Keys, and shell-free `Process` execution (`G7`).
public final class ShortcutsCatalog: @unchecked Sendable {
    public static let shortcutsExecutablePath = "/usr/bin/shortcuts"
    public static let defaultRefreshInterval: TimeInterval = 30.0
    public static let exactQuickKeyScore: Double = 1000.0

    private let cacheURL: URL?
    private let quickKeysURL: URL?
    private let executablePath: String
    private let lock = NSLock()

    private var items: [ShortcutItem] = []
    private var quickKeyMap: [String: String] = [:] // shortcutName -> normalizedQuickKey
    private var lastRefreshAt: Date = .distantPast
    private var isRefreshing = false

    /// Called on main queue when background discovery finishes with an updated list.
    public var onUpdate: (@Sendable () -> Void)?

    public init(
        cacheURL: URL? = nil,
        quickKeysURL: URL? = nil,
        executablePath: String = ShortcutsCatalog.shortcutsExecutablePath,
        initialShortcuts: [ShortcutItem]? = nil
    ) {
        self.cacheURL = cacheURL
        self.quickKeysURL = quickKeysURL
        self.executablePath = executablePath

        let loadedKeys = Self.loadQuickKeys(from: quickKeysURL)
        self.quickKeyMap = loadedKeys

        if let initialShortcuts {
            self.items = Self.applyQuickKeys(loadedKeys, to: initialShortcuts)
        } else if let cached = Self.loadCache(from: cacheURL) {
            self.items = Self.applyQuickKeys(loadedKeys, to: cached)
        }
    }

    // MARK: - Accessors

    public var allShortcuts: [ShortcutItem] {
        lock.withLock { items }
    }

    public var quickKeys: [String: String] {
        lock.withLock { quickKeyMap }
    }

    public func quickKey(forShortcut name: String) -> String? {
        lock.withLock { quickKeyMap[name] }
    }

    /// Replaces the in-memory shortcuts list (used for deterministic testing & debug preview seeding).
    public func replaceShortcuts(_ newItems: [ShortcutItem]) {
        lock.withLock {
            items = Self.applyQuickKeys(quickKeyMap, to: newItems)
        }
    }

    /// Assigns or clears a 2–4 character Quick Key alias for an Apple Shortcut and persists to disk.
    @discardableResult
    public func setQuickKey(_ rawAlias: String?, forShortcut name: String) throws -> String? {
        let trimmedInput = rawAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized: String?
        if trimmedInput.isEmpty {
            normalized = nil
        } else {
            guard let valid = QuickKeyNormalizer.normalize(trimmedInput) else {
                throw NSError(
                    domain: "ShortcutsCatalog",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Quick Key must be 2–4 letters or digits (e.g. em, nr, sm)."]
                )
            }
            normalized = valid
        }

        let updatedMap: [String: String] = lock.withLock {
            if let normalized {
                quickKeyMap[name] = normalized
            } else {
                quickKeyMap.removeValue(forKey: name)
            }
            items = Self.applyQuickKeys(quickKeyMap, to: items)
            return quickKeyMap
        }

        if let url = quickKeysURL {
            try Self.saveQuickKeys(updatedMap, to: url)
        }
        return normalized
    }

    // MARK: - Parsing & Argument Building (Pure, Unit-Tested)

    /// Parses stdout from `/usr/bin/shortcuts list`, stripping empty lines and deduplicating in order.
    public static func parseShortcutsList(_ stdout: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in stdout.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Builds exact shell-free `Process.arguments` for `/usr/bin/shortcuts run`.
    /// Never interpolates user text or shortcut names into a shell string.
    public static func buildRunArguments(shortcutName: String, inputFilePath: String?) -> [String] {
        var argv = ["run", shortcutName]
        if let inputFilePath, !inputFilePath.isEmpty {
            argv.append(contentsOf: ["-i", inputFilePath])
        }
        return argv
    }

    // MARK: - Background Discovery

    /// Triggers a non-blocking background refresh via `/usr/bin/shortcuts list` if stale or forced.
    public func refreshInBackground(force: Bool = false) {
        let shouldStart: Bool = lock.withLock {
            if isRefreshing { return false }
            if !force && Date().timeIntervalSince(lastRefreshAt) < Self.defaultRefreshInterval && !items.isEmpty {
                return false
            }
            isRefreshing = true
            return true
        }
        guard shouldStart else { return }

        let execPath = self.executablePath
        let cacheURL = self.cacheURL
        Task.detached(priority: .utility) { [weak self] in
            let names = Self.discoverShortcutNames(executablePath: execPath)
            guard let self else { return }
            let changed: Bool = self.lock.withLock {
                self.isRefreshing = false
                self.lastRefreshAt = Date()
                guard let names else { return false }
                let built = names.map { ShortcutItem(name: $0, quickKey: self.quickKeyMap[$0]) }
                let didChange = built != self.items
                self.items = built
                return didChange
            }
            if let names, let cacheURL {
                let toSave = names.map { ShortcutItem(name: $0) }
                Self.saveCache(toSave, to: cacheURL)
            }
            if changed, let cb = self.onUpdate {
                DispatchQueue.main.async { cb() }
            }
        }
    }

    /// Runs `/usr/bin/shortcuts list` safely with a bounded timeout; returns `nil` on error/unavailable binary.
    public static func discoverShortcutNames(
        executablePath: String = ShortcutsCatalog.shortcutsExecutablePath,
        timeoutSeconds: TimeInterval = 5.0
    ) -> [String]? {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["list"]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        let waitResult = done.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            if process.isRunning { process.terminate() }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        return parseShortcutsList(output)
    }

    // MARK: - Multilingual & Quick Key Matching

    /// Matches Shortcuts by exact Quick Key alias (ranked #1 with score `1000.0`, capturing inline arguments)
    /// and by `G1` `MultilingualSearchNormalizer` fuzzy/transliterated matching on shortcut name + folder.
    public func match(_ rawQuery: String, limit: Int = 6) -> [ShortcutMatch] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let snapshot = lock.withLock { items }
        guard !snapshot.isEmpty else { return [] }

        let (firstToken, trailingArg) = QuickKeyNormalizer.splitFirstToken(trimmed)
        let prepared = MultilingualSearchNormalizer.prepareQuery(trimmed)
        guard !prepared.folded.isEmpty else { return [] }

        var matches: [ShortcutMatch] = []
        matches.reserveCapacity(min(snapshot.count, 16))

        for item in snapshot {
            // 1. Exact 2–4 char Quick Key match promotes straight to Rank #1!
            if let qk = item.quickKey, qk == firstToken {
                matches.append(ShortcutMatch(
                    item: item,
                    argument: trailingArg,
                    matchedQuickKey: qk,
                    score: Self.exactQuickKeyScore
                ))
                continue
            }

            // 2. Exact shortcut name prefix followed by inline argument (e.g. "Timer 10 min")
            let foldedName = item.searchKeys.primaryFolded
            if !foldedName.isEmpty && prepared.folded.hasPrefix(foldedName + " ") {
                let dropCount = item.name.count
                let inlineArg = trimmed.count > dropCount
                    ? String(trimmed.dropFirst(dropCount)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
                matches.append(ShortcutMatch(
                    item: item,
                    argument: inlineArg,
                    matchedQuickKey: nil,
                    score: 122.0
                ))
                continue
            }

            // 3. Multilingual name / folder / transliteration match
            if let baseScore = Self.multilingualScore(query: prepared, item: item) {
                matches.append(ShortcutMatch(
                    item: item,
                    argument: "",
                    matchedQuickKey: nil,
                    score: baseScore
                ))
            }
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name) == .orderedAscending
        }

        return Array(matches.prefix(limit))
    }

    private static func multilingualScore(
        query: MultilingualSearchNormalizer.PreparedQuery,
        item: ShortcutItem
    ) -> Double? {
        let q = query.folded
        let qc = query.compact
        // Require >= 2 chars for Latin unless it's CJK/Hangul/Kana (Quick Key handled above)
        let minLengthOK = q.count >= 2
            || MultilingualSearchNormalizer.containsHanOrKana(q)
            || MultilingualSearchNormalizer.containsHangul(q)
        guard minLengthOK else { return nil }

        let keys = item.searchKeys
        var best: Double?

        func consider(_ score: Double) {
            if best == nil || score > best! { best = score }
        }

        for folded in keys.foldedNames {
            if folded == q {
                consider(120)
            } else if folded.hasPrefix(q) {
                consider(102 - Double(min(folded.count - q.count, 40)) * 0.15)
            } else if folded.contains(" " + q) {
                consider(88)
            } else if q.count >= 2 && folded.contains(q) {
                consider(76)
            }
        }

        if !qc.isEmpty {
            for compact in keys.compactNames {
                if compact == qc { consider(116) }
                else if compact.hasPrefix(qc) { consider(98) }
                else if qc.count >= 3 && compact.contains(qc) { consider(74) }
            }
        }

        if query.isChoseongOnly && !query.choseong.isEmpty {
            for cho in keys.hangulChoseongs {
                if cho == query.choseong { consider(108) }
                else if cho.hasPrefix(query.choseong) { consider(92) }
            }
        }

        if query.isASCIIAlphaNumeric && qc.count >= 2 {
            for latin in keys.latinCompact {
                if latin == qc { consider(104) }
                else if latin.hasPrefix(qc) { consider(90) }
                else if qc.count >= 3 && latin.contains(qc) { consider(76) }
            }
            for spaced in keys.latinSpaced {
                if spaced == q { consider(104) }
                else if spaced.hasPrefix(q) { consider(90) }
                else if spaced.contains(" " + q) { consider(82) }
            }
            for initStr in keys.initials {
                if initStr == qc { consider(92) }
                else if initStr.hasPrefix(qc) { consider(80) }
            }
        }

        // Token-based multi-word query ("remove bg" -> "Remove Background", "focus timer" -> "Start 25m Focus Timer")
        let qTokens = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if qTokens.count >= 2 {
            let nameTokens = keys.primaryFolded
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            if !nameTokens.isEmpty && qTokens.allSatisfy({ qt in
                nameTokens.contains { nt in
                    nt == qt
                        || nt.hasPrefix(qt)
                        || (qt.count >= 2 && Self.isAnchoredSubsequence(qt, in: nt))
                }
            }) {
                consider(96)
            }
        }

        return best
    }

    private static func isAnchoredSubsequence(_ queryToken: String, in targetToken: String) -> Bool {
        guard let qFirst = queryToken.first, targetToken.first == qFirst else { return false }
        var tIdx = targetToken.startIndex
        for ch in queryToken {
            guard let found = targetToken[tIdx...].firstIndex(of: ch) else { return false }
            tIdx = targetToken.index(after: found)
        }
        return true
    }

    // MARK: - Safe Execution (Zero Shell Interpolation)

    /// Executes `/usr/bin/shortcuts run "<name>"` asynchronously in the background.
    /// If `inputText` is non-empty, passes it cleanly via a temporary `0600` file (`-i <path>`) and removes the file on exit.
    public func run(
        _ match: ShortcutMatch,
        fallbackInput: String? = nil,
        timeoutSeconds: TimeInterval = 30.0,
        completion: (@Sendable (ShortcutRunResult) -> Void)? = nil
    ) {
        let name = match.item.name
        let inputText = match.argument.isEmpty ? (fallbackInput ?? "") : match.argument
        let execPath = self.executablePath

        Task.detached(priority: .userInitiated) {
            let result = Self.executeSync(
                executablePath: execPath,
                shortcutName: name,
                inputText: inputText,
                timeoutSeconds: timeoutSeconds
            )
            completion?(result)
        }
    }

    public static func executeSync(
        executablePath: String = ShortcutsCatalog.shortcutsExecutablePath,
        shortcutName: String,
        inputText: String = "",
        timeoutSeconds: TimeInterval = 30.0
    ) -> ShortcutRunResult {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return ShortcutRunResult(succeeded: false, output: "", errorMessage: "Shortcuts CLI is unavailable")
        }

        var tempInputURL: URL?
        defer {
            if let url = tempInputURL {
                try? FileManager.default.removeItem(at: url)
            }
        }

        if !inputText.isEmpty {
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("perglasses-shortcut-\(UUID().uuidString).txt")
            do {
                try Data(inputText.utf8).write(to: fileURL, options: .atomic)
                _ = chmod(fileURL.path, 0o600)
                tempInputURL = fileURL
            } catch {
                return ShortcutRunResult(succeeded: false, output: "", errorMessage: "Could not stage shortcut input")
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = buildRunArguments(shortcutName: shortcutName, inputFilePath: tempInputURL?.path)
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        do {
            try process.run()
        } catch {
            return ShortcutRunResult(succeeded: false, output: "", errorMessage: error.localizedDescription)
        }

        let waitResult = done.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            if process.isRunning { process.terminate() }
            return ShortcutRunResult(succeeded: false, output: "", errorMessage: "Shortcut timed out")
        }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = (String(data: outData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let errStr = (String(data: errData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if process.terminationStatus == 0 {
            return ShortcutRunResult(succeeded: true, output: outStr)
        }
        return ShortcutRunResult(
            succeeded: false,
            output: outStr,
            errorMessage: errStr.isEmpty ? "Shortcut exited with status \(process.terminationStatus)" : errStr
        )
    }

    // MARK: - Persistence Helpers

    private static func applyQuickKeys(_ map: [String: String], to list: [ShortcutItem]) -> [ShortcutItem] {
        list.map { item in
            ShortcutItem(name: item.name, folder: item.folder, quickKey: map[item.name] ?? item.quickKey)
        }
    }

    private static func loadCache(from url: URL?) -> [ShortcutItem]? {
        guard let url,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ShortcutItem].self, from: data) else {
            return nil
        }
        return decoded
    }

    private static func saveCache(_ list: [ShortcutItem], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func loadQuickKeys(from url: URL?) -> [String: String] {
        guard let url,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var clean: [String: String] = [:]
        for (name, alias) in decoded {
            if let norm = QuickKeyNormalizer.normalize(alias) {
                clean[name] = norm
            }
        }
        return clean
    }

    private static func saveQuickKeys(_ map: [String: String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(map)
        try data.write(to: url, options: .atomic)
    }
}
