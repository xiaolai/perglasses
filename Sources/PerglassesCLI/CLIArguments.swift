import Foundation
import PerglassesCore

let cliName = AppPaths.productName.lowercased()

let usage = """
    \(cliName): search your files by meaning (\(AppPaths.productName) developer CLI)

      \(cliName) estimate <folder>... [--json]     what would be indexed, and how long the first pass takes
      \(cliName) index <folder>... [--limit N]     sync the index with these folders, embed what's new, then the rest
                                              of long PDFs and documents
      \(cliName) search <words>... [--kind K,K] [-n 10] [--json]
                                              "code: <words>" searches the code index
      \(cliName) status                            what's in the index
      \(cliName) speed [--model [--if-needed] [--when-quiet S] [--tries N]] [--json]
                                              this machine's speed next to the M4 Pro behind the estimates, and
                                              what indexing has measured here (costs.json in the index folder);
                                              --model times the model itself (Linux and Windows) and keeps it
      \(cliName) eval <queries.json> [-n 10]       recall of known answers (see tools/evals/; "code: …" queries search code)
      \(cliName) index-service <folder>... [--code-root DIR]... [--code-exclude DIR]... [--backfill] [--prune]
                          [--memory-limit MB] [--time-limit S]
                                              the app's indexing helper (JSON lines; see IndexService); it stops
                                              on a file whose reading passes the limits (see Watchdog)
      \(cliName) worker [--text-only]              the model as a process (JSON lines; the app's query encoder)
      \(cliName) search-service <folder>... [--code-root DIR]... [--encoder-idle S]
                                              the searcher as a process, index open and encoder warm (JSON lines;
                                              see SearchService): for shells that can't link PerglassesCore
      \(cliName) mcp [<folder>...] [--code-root DIR]... [--exclude DIR]...
                                              unified Swift MCP server over JSON-RPC 2.0 stdio
      \(cliName) download-model [--to DIR]         the model files, from the Hugging Face cache or downloaded with
                                              resume, checked (JSON lines: see DownloadModel)
      \(cliName) visor [--json] [--offline]        read-only Sovereign Visor snapshot (ConstitutionEpoch, active
                                              GrantLedger leases, Flight Recorder receipts, staged proposals)

    Options:
      --index DIR          index folder (default: \(AppPaths.productName)'s data folder; see `\(cliName) status`)
      --code               estimate, index or show the code index of these folders (code.sqlite in the index
                           folder): source files, their repos' docs and notebooks, minus what git ignores
      --kind K,K           screenshot, image, pdf, doc, audio, video
      --include-code       also index loose source code and data files as documents (outside code projects)
      --include-datasets   don't skip folders that look like datasets
      --exclude DIR        don't index this folder (repeatable)
      --exclude-ext EXT    don't index files with this extension (repeatable, or comma-separated: "heic,txt")
      --reindex            drop vectors and embed everything again (after changing settings or model)
      --zgate Z            how far a meaning match must stand out (default 2.0)
      --word-weight W      bonus for containing all of the query's words (default 2.0, and for code see Searcher)
      --shot-tokens N      vision tokens per screenshot (default 280; 560 was 2× slower, no better on real shots)
      --code-stretch N     characters a stretch of code holds at most (default 1800; 1200 and 3600 lost on the evals)

    Run `\(cliName) <command> --help` for command-specific options.

    The model: EmbeddingGemma 2 on llama.cpp, from $PERGLASSES_MODELS (only there, when set), else
    \(AppPaths.applicationSupport.appendingPathComponent("Models").path) or the Hugging Face cache. PERGLASSES_WORKER_DIR=worker uses the
    mlx-vlm reference worker instead (evals).
    """

struct CLIError: Error, CustomStringConvertible, Equatable {
    let description: String
    let exitCode: Int32

    init(_ description: String, exitCode: Int32 = 1) {
        self.description = description
        self.exitCode = exitCode
    }
}

struct CLICommandSpec: Sendable {
    let name: String
    let usage: String
    let boolFlags: Set<String>
    let valuedOptions: Set<String>
    let repeatedOptions: Set<String>

    static let all: [String: CLICommandSpec] = {
        let specs: [CLICommandSpec] = [
            CLICommandSpec(
                name: "estimate",
                usage: """
                    Usage: \(cliName) estimate <folder>... [options]

                    Estimate what would be indexed and how long the first pass takes.

                    Options:
                      --index DIR          index folder
                      --json               emit JSON lines (one per folder)
                      --code               estimate the code index
                      --include-code       also include loose source code and data files
                      --include-datasets   don't skip folders that look like datasets
                      --exclude DIR        exclude folder (repeatable)
                      --exclude-ext EXT    exclude file extensions (repeatable, comma-separated)
                      --shot-tokens N      vision tokens per screenshot
                      --code-stretch N     maximum characters per code stretch
                      -h, --help           show this help message
                    """,
                boolFlags: ["--json", "--code", "--include-code", "--include-datasets"],
                valuedOptions: ["--index", "--shot-tokens", "--code-stretch"],
                repeatedOptions: ["--exclude", "--exclude-ext"]
            ),
            CLICommandSpec(
                name: "index",
                usage: """
                    Usage: \(cliName) index <folder>... [options]

                    Sync the index with folders and embed new/updated files.

                    Options:
                      --index DIR          index folder
                      --limit N            stop after indexing N pending files
                      --code               index into the code index (code.sqlite)
                      --include-code       also index loose source code and data files
                      --include-datasets   don't skip folders that look like datasets
                      --exclude DIR        exclude folder (repeatable)
                      --exclude-ext EXT    exclude file extensions (repeatable, comma-separated)
                      --reindex            drop vectors and embed everything again
                      --shot-tokens N      vision tokens per screenshot
                      --code-stretch N     maximum characters per code stretch
                      -h, --help           show this help message
                    """,
                boolFlags: ["--code", "--include-code", "--include-datasets", "--reindex"],
                valuedOptions: ["--index", "--limit", "--shot-tokens", "--code-stretch"],
                repeatedOptions: ["--exclude", "--exclude-ext"]
            ),
            CLICommandSpec(
                name: "search",
                usage: """
                    Usage: \(cliName) search <words>... [options]

                    Search the index ("code: <words>" searches the code index).

                    Options:
                      --index DIR          index folder
                      --kind K,K           filter by kind: screenshot, image, pdf, doc, audio, video
                      -n N                 maximum number of hits (default 10)
                      --json               emit JSON output
                      --zgate Z            meaning match z-score threshold (default 2.0)
                      --word-weight W      keyword match weight bonus
                      -h, --help           show this help message
                    """,
                boolFlags: ["--json"],
                valuedOptions: ["--index", "--kind", "-n", "--zgate", "--word-weight"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "status",
                usage: """
                    Usage: \(cliName) status [options]

                    Show what is currently stored in the index.

                    Options:
                      --index DIR          index folder
                      --code               inspect the code index (code.sqlite)
                      -h, --help           show this help message
                    """,
                boolFlags: ["--code"],
                valuedOptions: ["--index"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "speed",
                usage: """
                    Usage: \(cliName) speed [options]

                    Measure this machine's speed relative to the M4 Pro baseline.

                    Options:
                      --index DIR          index folder
                      --model              benchmark the embedding model itself
                      --if-needed          skip if already measured and steady
                      --when-quiet S       wait up to S seconds for system load to settle
                      --tries N            number of timing runs (default 3)
                      --measure-only       print timing JSON without saving
                      --json               emit JSON output
                      -h, --help           show this help message
                    """,
                boolFlags: ["--model", "--if-needed", "--measure-only", "--json"],
                valuedOptions: ["--index", "--tries", "--when-quiet"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "eval",
                usage: """
                    Usage: \(cliName) eval <queries.json> [options]

                    Evaluate recall and MRR against a query set.

                    Options:
                      --index DIR          index folder
                      -n N                 search depth (default 10)
                      --zgate Z            meaning match z-score threshold (default 2.0)
                      --word-weight W      keyword match weight bonus
                      -h, --help           show this help message
                    """,
                boolFlags: [],
                valuedOptions: ["--index", "-n", "--zgate", "--word-weight"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "index-service",
                usage: """
                    Usage: \(cliName) index-service <folder>... [options]

                    Run the app's indexing helper process (JSON lines protocol).

                    Options:
                      --index DIR          index folder
                      --code               use code options
                      --include-code       also index loose source code and data files
                      --include-datasets   don't skip folders that look like datasets
                      --exclude DIR        exclude folder (repeatable)
                      --exclude-ext EXT    exclude file extensions (repeatable, comma-separated)
                      --code-root DIR      code root folder (repeatable)
                      --code-exclude DIR   excluded code folder (repeatable)
                      --backfill           continue reading unfinished long files
                      --prune              remove indexed files outside configured roots
                      --defer-initial-sync defer initial crawl until requested
                      --defer-code-sync    defer initial code crawl until requested
                      --new-limit N        max new files per pass (default 50)
                      --linger S           idle linger seconds before exit (default 300)
                      --memory-limit MB    watchdog memory limit in MB
                      --time-limit S       watchdog per-file time limit in seconds
                      --shot-tokens N      vision tokens per screenshot
                      --code-stretch N     maximum characters per code stretch
                      -h, --help           show this help message
                    """,
                boolFlags: ["--code", "--include-code", "--include-datasets", "--backfill", "--prune", "--defer-initial-sync", "--defer-code-sync"],
                valuedOptions: ["--index", "--new-limit", "--linger", "--memory-limit", "--time-limit", "--shot-tokens", "--code-stretch"],
                repeatedOptions: ["--exclude", "--exclude-ext", "--code-root", "--code-exclude"]
            ),
            CLICommandSpec(
                name: "worker",
                usage: """
                    Usage: \(cliName) worker [options]

                    Run the embedding model as a JSON lines worker process.

                    Options:
                      --index DIR          index folder
                      --text-only          load text encoder only
                      -h, --help           show this help message
                    """,
                boolFlags: ["--text-only"],
                valuedOptions: ["--index"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "search-service",
                usage: """
                    Usage: \(cliName) search-service <folder>... [options]

                    Run the warm search helper process (JSON lines protocol).

                    Options:
                      --index DIR          index folder
                      --exclude DIR        exclude folder (repeatable)
                      --exclude-ext EXT    exclude file extensions (repeatable, comma-separated)
                      --code-root DIR      code root folder (repeatable)
                      --code-exclude DIR   excluded code folder (repeatable)
                      --encoder-idle S     seconds before unloading idle query encoder (default 300)
                      -h, --help           show this help message
                    """,
                boolFlags: [],
                valuedOptions: ["--index", "--encoder-idle"],
                repeatedOptions: ["--exclude", "--exclude-ext", "--code-root", "--code-exclude"]
            ),
            CLICommandSpec(
                name: "mcp",
                usage: """
                    Usage: \(cliName) mcp [<folder>...] [options]

                    Run the unified Swift MCP server over JSON-RPC 2.0 stdio.

                    Options:
                      --index DIR          index folder
                      --exclude DIR        exclude folder (repeatable)
                      --code-root DIR      approved code root folder (repeatable)
                      -h, --help           show this help message
                    """,
                boolFlags: [],
                valuedOptions: ["--index"],
                repeatedOptions: ["--exclude", "--code-root"]
            ),
            CLICommandSpec(
                name: "visor",
                usage: """
                    Usage: \(cliName) visor [options]

                    Print a read-only Sovereign Visor snapshot.

                    Options:
                      --index DIR          index folder
                      --json               emit JSON output
                      --offline            skip live control broker queries
                      -h, --help           show this help message
                    """,
                boolFlags: ["--json", "--offline"],
                valuedOptions: ["--index"],
                repeatedOptions: []
            ),
            CLICommandSpec(
                name: "download-model",
                usage: """
                    Usage: \(cliName) download-model [options]

                    Download or verify the EmbeddingGemma 2 model files (JSON lines).

                    Options:
                      --to DIR             destination directory for model files
                      --index DIR          index folder
                      -h, --help           show this help message
                    """,
                boolFlags: [],
                valuedOptions: ["--to", "--index"],
                repeatedOptions: []
            ),
        ]
        return Dictionary(uniqueKeysWithValues: specs.map { ($0.name, $0) })
    }()

    static func spec(for command: String) -> CLICommandSpec? {
        all[command]
    }
}

enum CLIParseOutcome {
    case showHelp(String)
    case run(command: String, args: Arguments)
    case unknownCommand(String)
}

enum CLIParser {
    static func parse(_ rawArguments: ArraySlice<String>) throws -> CLIParseOutcome {
        guard let command = rawArguments.first else {
            return .showHelp(usage)
        }
        if command == "-h" || command == "--help" {
            return .showHelp(usage)
        }
        if command == "help" {
            let rest = rawArguments.dropFirst()
            if let sub = rest.first {
                guard let spec = CLICommandSpec.spec(for: sub) else {
                    return .unknownCommand(sub)
                }
                return .showHelp(spec.usage)
            }
            return .showHelp(usage)
        }
        guard let spec = CLICommandSpec.spec(for: command) else {
            return .unknownCommand(command)
        }
        let subArgs = rawArguments.dropFirst()
        for token in subArgs {
            if token == "--" { break }
            if token == "-h" || token == "--help" {
                return .showHelp(spec.usage)
            }
        }
        let parsed = try Arguments(subArgs, spec: spec)
        return .run(command: command, args: parsed)
    }
}

struct Arguments {
    var positional: [String] = []
    var values: [String: String] = [:]
    var lists: [String: [String]] = [:]
    var flags: Set<String> = []

    init(_ raw: ArraySlice<String>, spec: CLICommandSpec) throws {
        var index = raw.startIndex
        var afterDoubleDash = false
        while index < raw.endIndex {
            let argument = raw[index]
            if !afterDoubleDash {
                if argument == "--" {
                    afterDoubleDash = true
                    index += 1
                    continue
                }
                if spec.valuedOptions.contains(argument) || spec.repeatedOptions.contains(argument) {
                    guard index + 1 < raw.endIndex else {
                        throw CLIError("\(argument) needs a value", exitCode: 2)
                    }
                    if spec.repeatedOptions.contains(argument) {
                        lists[argument, default: []].append(raw[index + 1])
                    } else {
                        values[argument] = raw[index + 1]
                    }
                    index += 2
                    continue
                }
                if spec.boolFlags.contains(argument) {
                    flags.insert(argument)
                    index += 1
                    continue
                }
                if argument.hasPrefix("-") && argument != "-" {
                    throw CLIError("unknown option '\(argument)' for '\(spec.name)'\nRun '\(cliName) \(spec.name) --help' for usage.", exitCode: 2)
                }
            }
            positional.append(argument)
            index += 1
        }
    }

    var indexFolder: URL {
        guard let chosen = values["--index"] else { return AppPaths.defaultIndex.standardizedFileURL }
        return URL(fileURLWithPath: (chosen as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// `--code`: the code index, not the main one.
    var code: Bool { flags.contains("--code") }

    func store() throws -> IndexStore {
        try IndexStore(directory: indexFolder, file: code ? IndexStore.codeFile : IndexStore.mainFile)
    }

    var options: IndexOptions {
        var options = IndexOptions()
        options.code = code
        options.includeCode = flags.contains("--include-code")
        options.includeDatasets = flags.contains("--include-datasets")
        options.excludedFolders = (lists["--exclude"] ?? []).map { Self.folderURL($0).path }
        options.excludedExtensions = IndexOptions.extensions((lists["--exclude-ext"] ?? []).joined(separator: ","))
        if let tokens = values["--shot-tokens"].flatMap(Int.init) { options.screenshotBudget = tokens }
        if let characters = values["--code-stretch"].flatMap(Int.init) { options.codeStretch = characters }
        return options
    }

    func folders() throws -> [URL] {
        guard !positional.isEmpty else { throw CLIError("which folders? e.g. \(cliName) index ~/Documents") }
        return try positional.map {
            let url = Self.folderURL($0)
            guard Self.isFolder(url) else { throw CLIError("not a folder: \($0)") }
            guard Self.isReadable(url) else { throw CLIError("can't read \($0) (macOS privacy settings?)") }
            return url
        }
    }

    static func folderURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// The folder can be opened for listing. One that macOS won't let us read (Files and Folders privacy) looks empty
    /// to a crawl, which must never be mistaken for "everything in it was deleted". (The first look may bring up
    /// macOS's prompt.) Opening, not listing: a cloud folder's top level can take a while to list, at every sync.
    static func isReadable(_ url: URL) -> Bool { Crawler.canList(url) }

    /// Dev knobs for A/B runs in tools/evals/.
    var zGate: Double { values["--zgate"].flatMap(Double.init) ?? 2.0 }
    var wordWeight: Double? { values["--word-weight"].flatMap(Double.init) }   // nil: the index's own (`Searcher`)

    func kinds() throws -> Set<FileKind>? {
        guard let list = values["--kind"] else { return nil }
        return Set(try list.split(separator: ",").map {
            guard let kind = FileKind(rawValue: $0.trimmingCharacters(in: .whitespaces)) else {
                throw CLIError("unknown kind \($0); use screenshot, image, pdf, doc, audio, video")
            }
            return kind
        })
    }
}
