import Foundation

/// A file the crawler decided to index.
public struct Candidate: Sendable {
    public let path: String
    public let kind: FileKind
    public let size: Int64
    public let mtime: Double
    public let inode: UInt64
    public let device: UInt64
}

public struct CrawlReport: Sendable {
    public var candidates: [Candidate] = []
    public var skipped: [String: Int] = [:]          // reason → files
    public var skippedFolders: [String: Int] = [:]   // reason → folders not walked into
    public var datasets: [String: Int] = [:]         // folder → files skipped as a dataset
    /// What each chosen folder left out, by reason (the same counts as `skipped`, split by folder), so the apps can
    /// say why a folder shows fewer files than it holds.
    public var leftOut: [String: [String: Int]] = [:]
}

/// Entries checked during a folder walk, including files that may later be skipped.
/// The count is cumulative across roots and is not an indexing total.
public struct CrawlProgress: Sendable, Equatable {
    public let checked: Int
    public let root: String?

    public init(checked: Int, root: String?) {
        self.checked = checked
        self.root = root
    }
}

/// Walks the chosen folders and applies `Rules`. Reads metadata only, never file contents (except the 600-byte
/// sniff that tells a real MPEG-TS video from a TypeScript file).
///
/// For the code index (`IndexOptions.code`) it walks the code folders instead: code files only (`Rules.classifyCode`),
/// in a git repo only those git keeps (`GitFiles`), and none in vendored or built folders.
public enum Crawler {
    /// The folder can be opened for listing, as a walk of it would (a folder macOS won't let us read, or one that's
    /// gone, says no). Opening is enough: listing a cloud folder's top level could take a while.
    public static func canList(_ url: URL) -> Bool { FileSystem.canList(url.path) }

    public static func crawl(_ roots: [URL], options: IndexOptions,
                             gitCache: GitFilesCache? = nil,
                             progress: ((CrawlProgress) -> Void)? = nil) -> CrawlReport {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let keys = options.code ? FileSystem.codeCrawlKeys : FileSystem.crawlKeys
        let keySet = Set(keys)
        var report = CrawlReport()
        var projectRoots = Set<String>()
        var repos = GitRepos(cache: gitCache)
        var found: [Candidate] = []
        var foundRoot: [String: String] = [:]   // path → the chosen folder it was found under (a folder inside
                                                // another root would be walked twice)
        func leftOut(_ reason: String, under root: String) {
            report.skipped[reason, default: 0] += 1
            report.leftOut[root, default: [:]][reason, default: 0] += 1
        }
        let rootPaths = Set(roots.map { $0.standardizedFileURL.path })
        let excluded = options.excludedFolders.map { (path: $0, real: FolderSelection.realPath($0)) }
        var checked = 0
        let clock = ContinuousClock()
        var lastUpdate = clock.now

        for root in roots.map({ $0.standardizedFileURL }) {
            progress?(CrawlProgress(checked: checked, root: root.path))
            lastUpdate = clock.now
            if Rules.isCacheDirectory(root.path) {
                report.skippedFolders["cache folder", default: 0] += 1
                continue
            }
            // A folder chosen on purpose is read whole, whatever markers it holds (a home folder with its dotfiles in
            // git, a repo of notes and pictures); the code-project rule applies to project folders found inside it.
            if options.code { repos.enterRoot(root.path) }
            // A skip applies inside the chosen folders that contain it: a folder chosen inside a skipped one is
            // walked whole (`FolderSelection`). The walk reports real paths (/private/var, where the root says /var).
            let real = FolderSelection.realPath(root.path)
            let skips = excluded.filter {
                FolderSelection.isInside($0.path, root.path) || FolderSelection.isInside($0.path, real)
                    || FolderSelection.isInside($0.real, real)
            }.flatMap { [$0.path, $0.real] }
            #if os(Windows)
            guard let walker = FileSystem.walk(root) else { continue }
            #else
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                             errorHandler: { _, _ in true }) else { continue }
            #endif
            func visit(_ url: URL) {
                #if os(Windows)
                // Foundation's resource values can trap on 2–4 GiB files, even for isDirectory alone.
                // DirectoryWalk supplies this bit from WIN32_FIND_DATAW without asking Foundation.
                let values: URLResourceValues? = nil
                let isDirectory = url.hasDirectoryPath
                let isPackage = false
                #else
                let values = try? url.resourceValues(forKeys: keySet)
                let isDirectory = values?.isDirectory == true
                let isPackage = options.code ? false : FileSystem.isPackage(url, values)
                #endif
                if isDirectory, !isPackage {
                    if let reason = Rules.skipReason(forFolder: url, home: home, excluded: skips)
                        ?? (options.code ? Rules.codeSkipReason(forFolder: url) : nil) {
                        walker.skipDescendants()
                        report.skippedFolders[reason, default: 0] += 1
                        report.leftOut[root.path, default: [:]]["folders " + reason, default: 0] += 1
                    } else if options.code {
                        repos.enter(url.path)
                    } else if Rules.isProjectRoot(url.path) {
                        projectRoots.insert(url.path)
                    }
                    return
                }
                if isPackage {
                    walker.skipDescendants()   // macOS's enumerator never enters one; elsewhere it would
                    let library = ["photoslibrary", "photolibrary"].contains(url.pathExtension.lowercased())
                    leftOut(library ? "Photos library" : "app or bundle", under: root.path)
                    return
                }
                var cachedInfo: FileInfo?
                let classification = options.code
                    ? Rules.classifyCode(url, options: options, info: &cachedInfo)
                    : Rules.classify(url, values: values, options: options, info: &cachedInfo)
                switch classification {
                case .ignore:
                    leftOut("other type", under: root.path)
                case .skip(let reason):
                    leftOut(reason, under: root.path)
                case .index(let kind):
                    let path = url.path
                    guard let info = cachedInfo ?? FileSystem.info(of: path), info.isRegular else {
                        leftOut("link or special file", under: root.path)
                        return
                    }
                    // Reading a dataless placeholder (iCloud "Optimize Mac Storage", File Providers) downloads it.
                    if info.dataless {
                        leftOut("in the cloud, not downloaded", under: root.path)
                        return
                    }
                    if options.code {
                        // Too big to be written by hand; a notebook's file holds its outputs too.
                        let limit = url.pathExtension.lowercased() == "ipynb" ? options.maxNotebookBytes
                            : options.maxCodeBytes
                        if info.size > limit {
                            leftOut("too big to be written by hand", under: root.path)
                            return
                        }
                        if repos.ignores(path) {
                            leftOut("ignored by git", under: root.path)
                            return
                        }
                    }
                    guard foundRoot[path] == nil else { return }
                    foundRoot[path] = root.path
                    found.append(Candidate(path: path, kind: kind, size: info.size, mtime: info.mtime,
                                           inode: info.inode, device: info.device))
                }
            }

            // URL resource values are autoreleased; draining per file keeps a big walk from piling them up (the app
            // crawls on a background queue whose pool only drains when the whole sync is done).
            while let url = autoreleasepool(invoking: { walker.nextObject() as? URL }) {
                if let progress {
                    checked += 1
                    let now = clock.now
                    if now - lastUpdate >= .milliseconds(250) {
                        progress(CrawlProgress(checked: checked, root: root.path))
                        lastUpdate = now
                    }
                }
                autoreleasepool {
                    visit(url)
                }
            }
        }

        // Inside a code project only screenshots count (assets, fixtures and datasets don't).
        var inProject: [String: Bool] = [:]
        func isInProject(_ folder: String) -> Bool {
            if let known = inProject[folder] { return known }
            let parent = (folder as NSString).deletingLastPathComponent
            let answer = projectRoots.contains(folder) || (parent != folder && parent.count > 1 && isInProject(parent))
            inProject[folder] = answer
            return answer
        }
        var kept: [Candidate] = []
        for file in found {
            if !options.code, file.kind != .screenshot, isInProject((file.path as NSString).deletingLastPathComponent) {
                leftOut("inside a code project", under: foundRoot[file.path] ?? "")
            } else {
                kept.append(file)
            }
        }

        if !options.includeDatasets, !options.code {
            let datasets = Rules.datasetFolders(kept.map {
                (($0.path as NSString).deletingLastPathComponent,
                 (($0.path as NSString).lastPathComponent as NSString).deletingPathExtension, $0.kind)
            }, roots: rootPaths)
            if !datasets.isEmpty {
                report.datasets = datasets
                kept.removeAll { file in
                    let skip = datasets[(file.path as NSString).deletingLastPathComponent] != nil
                        && [.image, .audio, .video].contains(file.kind)
                    if skip { leftOut("dataset", under: foundRoot[file.path] ?? "") }
                    return skip
                }
            }
        }
        report.candidates = kept
        progress?(CrawlProgress(checked: checked, root: nil))
        return report
    }
}

/// Process-local cache of `git ls-files` results keyed by repo path and stamped by
/// `.git/index`, `.gitignore`, and `.git/info/exclude` metadata. Callers invalidate
/// affected repos on FSEvents (`invalidate(paths:)`) or globally on `mustScanSubDirs`.
public final class GitFilesCache: @unchecked Sendable {
    struct Stamp: Equatable {
        let index: FileStamp?
        let gitignore: FileStamp?
        let exclude: FileStamp?
    }

    struct FileStamp: Equatable {
        let sec: Int
        let nsec: Int
        let size: Int64
        let ino: UInt64
    }

    struct Entry {
        let stamp: Stamp
        let listing: GitFiles.Listing?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init() {}

    func listing(for repo: String) -> GitFiles.Listing? {
        let current = Self.stamp(for: repo)
        if let hit = lock.withLock({ entries[repo] }), hit.stamp == current {
            return hit.listing
        }
        let fresh = GitFiles.listBytes(repo)
        lock.withLock { entries[repo] = Entry(stamp: current, listing: fresh) }
        return fresh
    }

    /// Invalidates cached repo listings containing any of `paths` (called on code FSEvents batches).
    public func invalidate(paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.withLock {
            entries = entries.filter { repo, _ in
                let prefix = repo.hasSuffix("/") ? repo : repo + "/"
                return !paths.contains { $0 == repo || $0.hasPrefix(prefix) }
            }
        }
    }

    public func invalidateAll() {
        lock.withLock { entries.removeAll() }
    }

    private static func stamp(for repo: String) -> Stamp {
        Stamp(
            index: fileStamp(repo + "/.git/index"),
            gitignore: fileStamp(repo + "/.gitignore"),
            exclude: fileStamp(repo + "/.git/info/exclude")
        )
    }

    private static func fileStamp(_ path: String) -> FileStamp? {
        #if os(Windows)
        guard let info = FileSystem.info(of: path) else { return nil }
        let sec = Int(info.mtime)
        return FileStamp(sec: sec, nsec: Int((info.mtime - Double(sec)) * 1e9), size: info.size, ino: info.inode)
        #else
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return FileStamp(sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec,
                         size: Int64(st.st_size), ino: UInt64(st.st_ino))
        #endif
    }
}

/// The git repos a code crawl walks through, and the files each keeps (`GitFiles`): a file git ignores (a build, an
/// environment, data, a secret listed in .gitignore) isn't code search's to read. A folder that isn't in a repo, or a
/// Mac without git, has no list: everything there counts.
/// Uses UTF-8 byte keys internally to avoid Swift `String` NFC-normalization overhead on ASCII paths.
struct GitRepos {
    private let cache: GitFilesCache?
    /// Repo UTF-8 path → lazy `GitFiles.Listing` (only queried when a candidate code file is actually seen).
    private var loaded: [[UInt8]: GitFiles.Listing?] = [:]
    private var repoPathByBytes: [[UInt8]: String] = [:]
    /// Folder UTF-8 path → enclosing repo UTF-8 path (nil: not in any repo).
    private var repoOf: [[UInt8]: [UInt8]?] = [:]

    init(cache: GitFilesCache? = nil) {
        self.cache = cache
    }

    /// A chosen folder: a repo itself, or inside one (a repo's subfolder chosen on its own).
    mutating func enterRoot(_ path: String) {
        var folder = path
        let pathBytes = Array(path.utf8)
        while true {
            if FileSystem.entryKind(of: folder + "/.git") != nil {
                let repoBytes = Array(folder.utf8)
                repoPathByBytes[repoBytes] = folder
                repoOf[pathBytes] = repoBytes
                return
            }
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent != folder, parent.count > 1 else { break }
            folder = parent
        }
        repoOf[pathBytes] = .some(nil)
    }

    /// A folder the walk goes into: a repo of its own when it has a .git folder (a submodule's or a worktree's .git
    /// file keeps it out of the walk: `Rules.codeSkipReason`).
    mutating func enter(_ path: String) {
        if FileSystem.entryKind(of: path + "/.git") == .directory {
            let repoBytes = Array(path.utf8)
            repoPathByBytes[repoBytes] = path
            repoOf[repoBytes] = repoBytes
        }
    }

    private static func parentBytes(of path: [UInt8]) -> [UInt8]? {
        guard let slash = path.lastIndex(of: UInt8(ascii: "/")), slash > 0 else { return nil }
        return Array(path[..<slash])
    }

    /// The repo `folder` is in, from the closest folder the walk has seen.
    private mutating func repo(of folder: [UInt8]) -> [UInt8]? {
        if let known = repoOf[folder] { return known }
        let answer: [UInt8]?
        if let parent = Self.parentBytes(of: folder) {
            answer = repo(of: parent)
        } else {
            answer = nil
        }
        repoOf[folder] = answer
        return answer
    }

    private mutating func listing(for repoBytes: [UInt8]) -> GitFiles.Listing? {
        if let existing = loaded[repoBytes] { return existing }
        guard let repoPath = repoPathByBytes[repoBytes] else { return nil }
        let value = cache?.listing(for: repoPath) ?? GitFiles.listBytes(repoPath)
        loaded[repoBytes] = value
        return value
    }

    /// Whether git ignores the file at `path` (in a repo whose files git listed).
    mutating func ignores(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard let parent = Self.parentBytes(of: bytes),
              let repoBytes = repo(of: parent),
              let kept = listing(for: repoBytes),
              bytes.count > repoBytes.count + 1 else { return false }
        let rel = Array(bytes[(repoBytes.count + 1)...])
        if kept.bytes.contains(rel) { return false }
        if !kept.nonASCIINFC.isEmpty, rel.contains(where: { $0 >= 0x80 }) {
            let nfc = String(decoding: rel, as: UTF8.self).precomposedStringWithCanonicalMapping
            if kept.nonASCIINFC.contains(nfc) { return false }
        }
        return true
    }
}

/// The files git keeps in a repo: tracked ones, and new ones its .gitignore doesn't leave out.
enum GitFiles {
    struct Listing {
        let bytes: Set<[UInt8]>
        /// Precomposed Unicode fallback set populated only when a repo contains non-ASCII paths.
        let nonASCIINFC: Set<String>
    }

    #if os(Windows)
    private static let nullDevice = "NUL"
    #else
    private static let nullDevice = "/dev/null"
    #endif

    private static var safeEnvironment: [String: String] {
        // Reading only: never wait for, or take, the repo's lock (an editor's git may be busy in it).
        ["GIT_OPTIONAL_LOCKS": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": nullDevice,
         "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
    }

    static func listBytes(_ repo: String) -> Listing? {
        guard let git = FileSystem.git else { return nil }
        // A repo that arrived unzipped or copied keeps its own .git/config, which can name a program (core.fsmonitor
        // runs for ls-files; hooks could for anything else): those settings are overridden, and the system's and
        // the user's config files are left out, so no config git reads here can run anything.
        let result = BoundedSubprocessRunner.run(
            executablePath: git,
            arguments: ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=\(nullDevice)", "-C", repo,
                        "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            environment: safeEnvironment,
            timeoutSeconds: 15.0,
            maxOutputBytes: nil,
            captureStderr: false,
            qos: .utility
        )
        guard result.succeeded else { return nil }
        var rawSet = Set<[UInt8]>()
        var nonASCII = Set<String>()
        for slice in result.stdout.split(separator: 0) {
            let entry = Array(slice)
            rawSet.insert(entry)
            if entry.contains(where: { $0 >= 0x80 }) {
                nonASCII.insert(String(decoding: entry, as: UTF8.self).precomposedStringWithCanonicalMapping)
            }
        }
        return Listing(bytes: rawSet, nonASCIINFC: nonASCII)
    }

    /// Paths relative to `repo`, or nil when git can't say (no git, not a repo, an error). The git is `FileSystem.git`.
    static func list(_ repo: String) -> Set<String>? {
        listBytes(repo).map { Set($0.bytes.map { String(decoding: $0, as: UTF8.self) }) }
    }

    /// Finds the enclosing git repo for `path` (checking up to `root` or `/` for `.git`).
    /// Sets `inSubmoduleOrWorktree` if `path` (when `isDirectory`) or an intermediate folder inside `root` has a `.git` file.
    static func enclosingRepo(of path: String, root: String, isDirectory: Bool = false) -> (repo: String?, inSubmoduleOrWorktree: Bool) {
        let stdRoot = root.hasSuffix("/") ? String(root.dropLast()) : root
        var folder = isDirectory ? path : (path as NSString).deletingLastPathComponent
        while true {
            let insideRoot = folder == stdRoot || folder.hasPrefix(stdRoot + "/")
            if let kind = FileSystem.entryKind(of: folder + "/.git") {
                if kind == .file && insideRoot && folder != stdRoot {
                    return (nil, true)
                }
                return (folder, false)
            }
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent != folder, parent.count > 1 else { break }
            folder = parent
        }
        return (nil, false)
    }

    /// Targeted `git check-ignore --stdin -z` for incremental `sync-code-paths` batches.
    /// Returns the set of absolute paths ignored by git, or nil if git failed/unavailable.
    static func ignoredPaths(_ absolutePaths: [String], repo: String) -> Set<String>? {
        guard let git = FileSystem.git, !absolutePaths.isEmpty else { return nil }
        let prefix = repo.hasSuffix("/") ? repo : repo + "/"
        var stdin = Data()
        var byRel: [String: String] = [:]
        for path in absolutePaths where path.hasPrefix(prefix) {
            let rel = String(path.dropFirst(prefix.count))
            byRel[rel] = path
            stdin.append(contentsOf: rel.utf8)
            stdin.append(0)
        }
        guard !stdin.isEmpty else { return [] }
        let result = BoundedSubprocessRunner.run(
            executablePath: git,
            arguments: ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=\(nullDevice)", "-C", repo,
                        "check-ignore", "--stdin", "-z"],
            environment: safeEnvironment,
            timeoutSeconds: 10.0,
            maxOutputBytes: nil,
            captureStderr: false,
            stdinData: stdin,
            qos: .utility
        )
        // `git check-ignore` exits 0 when at least one path is ignored and 1 when none are ignored.
        guard !result.timedOut, !result.launchFailed, result.exitStatus == 0 || result.exitStatus == 1 else {
            return nil
        }
        var ignored = Set<String>()
        for slice in result.stdout.split(separator: 0) {
            let rel = String(decoding: slice, as: UTF8.self)
            if let abs = byRel[rel] { ignored.insert(abs) }
        }
        return ignored
    }
}
