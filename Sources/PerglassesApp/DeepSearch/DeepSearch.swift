import AppKit
import PerglassesCore
import Foundation
import os
import SwiftUI

/// A confirmed subject–relation–object link grounded in evidence IDs from XAG.
struct DeepRelation: Identifiable, Equatable, Sendable {
    let subject: String
    let relation: String
    let object: String
    let evidenceIDs: [Int]

    var id: String { "\(subject)|\(relation)|\(object)" }
    var summary: String { "\(subject) \(relation) \(object)" }
}

/// One executed hop in an XAG multi-hop evidence chain.
struct DeepHop: Identifiable, Equatable, Sendable {
    let id: Int
    let query: String
    let hitCount: Int
    let seconds: Double
}

/// Monotonic 4-stage Deep Search lifecycle for calm, zero-thrash live progress.
enum DeepSearchStage: Int, Equatable, Sendable {
    case idle = 0
    case planning = 1
    case retrieving = 2
    case verifying = 3
    case synthesizing = 4
    case complete = 5

    var localizedTitle: String {
        switch self {
        case .idle: return L10n.tr("Deep Search")
        case .planning: return L10n.tr("Planning")
        case .retrieving: return L10n.tr("Retrieving")
        case .verifying: return L10n.tr("Verifying")
        case .synthesizing: return L10n.tr("Synthesizing")
        case .complete: return L10n.tr("Complete")
        }
    }
}

/// Parsed streaming event from `ask_round4.py --backend perglasses --stream-jsonl`.
enum DeepStreamEvent: Sendable {
    case start(planner: String, reranker: String)
    case hop(hop: DeepHop, hits: [SearchHit], confirmed: [DeepRelation], unresolved: [String])
    case fallback(reason: String)
    case done(
        mode: String,
        hits: [SearchHit],
        confirmed: [DeepRelation],
        unresolved: [String],
        planningModel: String?,
        fallbackReason: String?
    )
    case error(message: String)
}

/// Pure JSONL parser for XAG `--stream-jsonl` output.
nonisolated enum DeepStreamParser {
    static func parse(line: String) -> DeepStreamEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else {
            return nil
        }
        switch event {
        case "start":
            let planner = json["planner"] as? String ?? "auto"
            let reranker = json["reranker"] as? String ?? "none"
            return .start(planner: planner, reranker: reranker)
        case "hop":
            let number = (json["hop"] as? NSNumber)?.intValue ?? 1
            let query = json["query"] as? String ?? ""
            let seconds = (json["seconds"] as? NSNumber)?.doubleValue ?? 0
            let hits = parseHits(json["hits"] as? [[String: Any]] ?? [])
            let confirmed = parseRelations(json["confirmed_relations"] as? [[String: Any]] ?? [])
            let unresolved = json["unresolved_relations"] as? [String] ?? []
            return .hop(
                hop: DeepHop(id: number, query: query, hitCount: hits.count, seconds: seconds),
                hits: hits,
                confirmed: confirmed,
                unresolved: unresolved
            )
        case "fallback":
            return .fallback(reason: json["reason"] as? String ?? "Planner unavailable; switched to single-hop search.")
        case "done":
            let mode = json["mode"] as? String ?? "agentic"
            let hits = parseHits(json["ranked_hits"] as? [[String: Any]] ?? [])
            let confirmed = parseRelations(json["confirmed_relations"] as? [[String: Any]] ?? [])
            let unresolved = json["unresolved_relations"] as? [String] ?? []
            let model = json["planning_model"] as? String
            let fallbackReason = json["fallback_reason"] as? String
            return .done(
                mode: mode,
                hits: hits,
                confirmed: confirmed,
                unresolved: unresolved,
                planningModel: model,
                fallbackReason: fallbackReason
            )
        case "error":
            return .error(message: json["error"] as? String ?? "Deep Search failed.")
        default:
            return nil
        }
    }

    static func parseRelations(_ raw: [[String: Any]]) -> [DeepRelation] {
        raw.compactMap { item in
            guard let subject = item["subject"] as? String,
                  let relation = item["relation"] as? String,
                  let object = item["object"] as? String else { return nil }
            let evidence = (item["evidence_ids"] as? [NSNumber])?.map(\.intValue) ?? []
            return DeepRelation(subject: subject, relation: relation, object: object, evidenceIDs: evidence)
        }
    }

    static func parseHits(_ raw: [[String: Any]]) -> [SearchHit] {
        raw.compactMap { item in
            guard let path = item["path"] as? String, !path.isEmpty else { return nil }
            let kind = FileKind(rawValue: item["kind"] as? String ?? "") ?? .doc
            let segment = SegmentKind(rawValue: item["segment"] as? String ?? "") ?? .chunk
            let segmentID = (item["segment_id"] as? NSNumber)?.int64Value ?? 0
            let score = (item["score"] as? NSNumber)?.doubleValue ?? 0
            let z = (item["z"] as? NSNumber)?.doubleValue
            let cosine = (item["cosine"] as? NSNumber)?.doubleValue
            let keywordRank = (item["keyword_rank"] as? NSNumber)?.intValue
            let loc = (item["loc"] as? NSNumber)?.doubleValue
            let locEnd = (item["loc_end"] as? NSNumber)?.doubleValue
            let focus = (item["focus"] as? NSNumber)?.doubleValue
            let excerpt = (item["excerpt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (item["text"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(240)) }
            let modified = (item["modified"] as? NSNumber)?.doubleValue ?? 0
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            let info = item["info"] as? [String: String] ?? [:]
            return SearchHit(
                path: path,
                kind: kind,
                score: score,
                z: z,
                cosine: cosine,
                keywordRank: keywordRank,
                segment: segment,
                segmentID: segmentID,
                loc: loc,
                locEnd: locEnd,
                excerpt: excerpt,
                modified: modified,
                size: size,
                info: info,
                focus: focus
            )
        }
    }
}

/// Launches XAG `ask_round4.py --backend perglasses --stream-jsonl` and yields parsed `DeepStreamEvent`s.
nonisolated enum DeepSearchRunner {
    static func resolvePython() -> URL? {
        let candidates = [
            ProcessInfo.processInfo.environment["PERGLASSES_PYTHON"],
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ].compactMap { $0 }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func resolveXAGScript() -> URL? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let explicit = env["PERGLASSES_XAG_SCRIPT"], !explicit.isEmpty {
            candidates.append(explicit)
        }
        if let xagDir = env["PERGLASSES_XAG_DIR"], !xagDir.isEmpty {
            candidates.append(URL(fileURLWithPath: xagDir).appendingPathComponent("ask_round4.py").path)
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/xag/ask_round4.py").path)
        candidates.append("/Applications/Perglasses.app/Contents/Resources/xag/ask_round4.py")
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func resolvePerglassesHelper() -> URL? {
        let candidates = [
            ProcessInfo.processInfo.environment["PERGLASSES_BIN"],
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/perglasses").path,
            "/Applications/Perglasses.app/Contents/Helpers/perglasses",
        ].compactMap { $0 }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func stream(
        question: String,
        indexDirectory: URL,
        roots: [String],
        codeRoots: [String],
        filter: ResultGroupKind?,
        isCode: Bool
    ) -> AsyncStream<DeepStreamEvent> {
        AsyncStream { continuation in
            if let fallbackMsg = UserDefaults.standard.string(forKey: "debugDeepFallback"), !fallbackMsg.isEmpty {
                continuation.yield(.error(message: fallbackMsg))
                continuation.finish()
                return
            }
            if let fixturePath = UserDefaults.standard.string(forKey: "debugDeepFixture"), !fixturePath.isEmpty {
                let expanded = (fixturePath as NSString).expandingTildeInPath
                if let content = try? String(contentsOfFile: expanded, encoding: .utf8) {
                    for line in content.split(whereSeparator: \.isNewline) {
                        if let event = DeepStreamParser.parse(line: String(line)) {
                            continuation.yield(event)
                        }
                    }
                } else {
                    continuation.yield(.error(message: "Could not read Deep Search fixture at \(expanded)."))
                }
                continuation.finish()
                return
            }

            guard let python = resolvePython() else {
                continuation.yield(.error(message: "Python 3 was not found on this Mac. Deep Search requires Python 3 and XAG."))
                continuation.finish()
                return
            }
            guard let script = resolveXAGScript() else {
                continuation.yield(.error(message: "XAG research script (ask_round4.py) was not found. Standard search remains available."))
                continuation.finish()
                return
            }
            guard let perglassesBin = resolvePerglassesHelper() else {
                continuation.yield(.error(message: "Perglasses CLI helper binary was not found for Deep Search."))
                continuation.finish()
                return
            }

            let process = Process()
            process.executableURL = python
            var args = [
                script.path,
                "--backend", "perglasses",
                "--stream-jsonl",
                "--perglasses-bin", perglassesBin.path,
                "--perglasses-index", indexDirectory.path,
                "--reranker", "none",
                "--question", question,
            ]
            if !roots.isEmpty {
                args.append("--roots")
                args.append(contentsOf: roots)
            }
            if !codeRoots.isEmpty {
                args.append("--code-roots")
                args.append(contentsOf: codeRoots)
            }
            if isCode {
                args.append("--code")
            } else if let filter {
                let kinds = filter.kinds.map(\.rawValue).sorted().joined(separator: ",")
                if !kinds.isEmpty {
                    args.append(contentsOf: ["--kinds", kinds])
                }
            }
            process.arguments = args

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            let stateLock = OSAllocatedUnfairLock(initialState: false)
            continuation.onTermination = { _ in
                stateLock.withLock { $0 = true }
                if process.isRunning {
                    process.terminate()
                }
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let alreadyCancelled = stateLock.withLock { $0 }
                guard !alreadyCancelled else {
                    continuation.finish()
                    return
                }
                do {
                    try process.run()
                } catch {
                    continuation.yield(.error(message: "Could not start Deep Search: \(error.localizedDescription)"))
                    continuation.finish()
                    return
                }
                if stateLock.withLock({ $0 }), process.isRunning {
                    process.terminate()
                }

                // Drain stderr concurrently so diagnostic logs can never fill the pipe and stall stdout.
                let stderrLock = OSAllocatedUnfairLock(initialState: Data())
                let stderrGroup = DispatchGroup()
                stderrGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { stderrGroup.leave() }
                    let errHandle = stderr.fileHandleForReading
                    while true {
                        let chunk = errHandle.availableData
                        if chunk.isEmpty { break }
                        stderrLock.withLock { buf in
                            if buf.count < 8192 {
                                buf.append(chunk.prefix(8192 - buf.count))
                            }
                        }
                    }
                }

                let handle = stdout.fileHandleForReading
                var buffer = Data()
                var sawTerminal = false

                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer[..<newline]
                        buffer.removeSubrange(...newline)
                        if let line = String(data: lineData, encoding: .utf8),
                           let event = DeepStreamParser.parse(line: line) {
                            if case .done = event { sawTerminal = true }
                            if case .error = event { sawTerminal = true }
                            continuation.yield(event)
                        }
                    }
                }
                if !buffer.isEmpty,
                   let line = String(data: buffer, encoding: .utf8),
                   let event = DeepStreamParser.parse(line: line) {
                    if case .done = event { sawTerminal = true }
                    if case .error = event { sawTerminal = true }
                    continuation.yield(event)
                }

                process.waitUntilExit()
                stderrGroup.wait()
                if !sawTerminal, !stateLock.withLock({ $0 }) {
                    let errData = stderrLock.withLock { $0 }
                    let errText = String(data: errData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let msg = errText.isEmpty
                        ? "Deep Search ended unexpectedly (status \(process.terminationStatus))."
                        : String(errText.prefix(240))
                    continuation.yield(.error(message: msg))
                }
                continuation.finish()
            }
        }
    }
}

// MARK: - Deep Search Views

struct DeepSearchContentView: View {
    @Bindable var search: SearchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !search.deepHasSubmitted {
            EmptyState(
                symbol: "point.3.connected.trianglepath.dotted",
                title: L10n.tr("Deep Search"),
                message: L10n.tr("Ask a multi-hop question across your files, then press Return to trace an evidence chain.")
            )
        } else if let error = search.deepErrorMessage, search.deepRows.isEmpty {
            DeepSearchFallbackView(
                message: error,
                onRetry: { search.submitDeepSearch() },
                onStandardSearch: { search.switchToStandardSearch() }
            )
        } else if search.deepIsRunning, search.deepRows.isEmpty, search.deepHops.isEmpty {
            VStack(spacing: PerglassesTokens.emptyStateSpacing) {
                DeepStageProgressBar(search: search)
                    .padding(.horizontal, PerglassesTokens.deepListPadding)
                Spacer(minLength: 0)
                ProgressView().controlSize(.small)
                Text(L10n.tr("Tracing evidence across your index…"))
                    .font(.system(size: PerglassesTokens.fontBody))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.top, PerglassesTokens.deepListPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !search.deepIsRunning, search.deepRows.isEmpty {
            EmptyState(
                symbol: "point.3.connected.trianglepath.dotted",
                title: L10n.fmt("No evidence found for “%@”", search.query.trimmingCharacters(in: .whitespaces)),
                message: L10n.tr("Try rephrasing your question or switch to standard single-hop search.")
            )
        } else {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: PerglassesTokens.deepListSpacing) {
                            DeepStageProgressBar(search: search)
                            if let synthesis = search.deepSynthesis {
                                DeepSynthesisCard(synthesis: synthesis) { citation in
                                    search.jumpToCitation(citation)
                                }
                            }
                            DeepRelationsHeader(search: search)
                            if let bannerMessage = search.deepFallbackMessage ?? search.deepErrorMessage {
                                DeepFallbackBanner(
                                    message: bannerMessage,
                                    onStandardSearch: { search.switchToStandardSearch() }
                                )
                            }
                            LazyVStack(alignment: .leading, spacing: PerglassesTokens.deepListSpacing) {
                                ForEach(Array(search.deepRows.enumerated()), id: \.element.id) { index, row in
                                    DeepEvidenceCard(
                                        rank: index + 1,
                                        row: row,
                                        selected: search.isSelected(row),
                                        open: { search.open(row) }
                                    )
                                    .id(row.id)
                                    .overlay(FileDragArea(
                                        url: row.url,
                                        openTitle: row.openTitle,
                                        canAct: { !search.deepIsRunning },
                                        onClick: { search.handleClick(row) },
                                        onOpen: { search.open(row) }
                                    ))
                                }
                            }
                        }
                        .padding(PerglassesTokens.deepListPadding)
                    }
                    .onChange(of: search.selection) { _, id in
                        guard let id else { return }
                        if reduceMotion {
                            proxy.scrollTo(id)
                        } else {
                            withAnimation(.easeOut(duration: PerglassesTokens.scrollRevealDuration)) {
                                proxy.scrollTo(id)
                            }
                        }
                    }
                    .onAppear { search.columns = 1 }
                }
                if !search.deepRows.isEmpty {
                    Divider()
                    SearchResultsActionBar(search: search)
                }
            }
        }
    }
}

private struct DeepRelationsHeader: View {
    @Bindable var search: SearchModel

    private var hopSummary: String {
        let count = search.deepHops.count
        if search.deepIsRunning {
            return count == 0 ? L10n.tr("Starting Deep Search…") : L10n.fmt("Hop %lld of 3…", count)
        }
        return count == 1 ? L10n.tr("1 hop") : L10n.fmt("%@ hops", count.formatted())
    }

    var body: some View {
        DisclosureGroup(isExpanded: $search.deepHeaderExpanded) {
            VStack(alignment: .leading, spacing: PerglassesTokens.deepHeaderSpacing) {
                if !search.deepHops.isEmpty {
                    VStack(alignment: .leading, spacing: PerglassesTokens.deepPillIconSpacing) {
                        ForEach(search.deepHops) { hop in
                            HStack(spacing: PerglassesTokens.deepPillSpacing) {
                                Text(L10n.fmt("Hop %lld", hop.id))
                                    .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Text(hop.query)
                                    .font(.system(size: PerglassesTokens.fontCaption))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(L10n.fmt("%@ hits", hop.hitCount.formatted()))
                                    .font(.system(size: PerglassesTokens.fontMicro))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                if !search.deepConfirmedRelations.isEmpty || !search.deepUnresolvedRelations.isEmpty {
                    FlowRow(spacing: PerglassesTokens.deepPillSpacing) {
                        ForEach(search.deepConfirmedRelations) { relation in
                            DeepRelationPill(
                                symbol: "checkmark.circle.fill",
                                text: relation.summary,
                                tint: .green,
                                fillOpacity: PerglassesTokens.deepConfirmedFillOpacity
                            )
                        }
                        ForEach(search.deepUnresolvedRelations, id: \.self) { unresolved in
                            DeepRelationPill(
                                symbol: "questionmark.circle",
                                text: unresolved,
                                tint: .orange,
                                fillOpacity: PerglassesTokens.deepUnresolvedFillOpacity
                            )
                        }
                    }
                }
            }
            .padding(.top, PerglassesTokens.deepHeaderSpacing)
        } label: {
            HStack(spacing: PerglassesTokens.deepHeaderSpacing) {
                if search.deepIsRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text(L10n.tr("Evidence Chain"))
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                Text(hopSummary)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if !search.deepConfirmedRelations.isEmpty {
                    Label(L10n.fmt("%@ Confirmed", search.deepConfirmedRelations.count.formatted()), systemImage: "checkmark.circle.fill")
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                }
                if !search.deepUnresolvedRelations.isEmpty {
                    Label(L10n.fmt("%@ Unresolved", search.deepUnresolvedRelations.count.formatted()), systemImage: "questionmark.circle")
                        .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                        .foregroundStyle(.orange)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, PerglassesTokens.deepHeaderHorizontalPadding)
        .padding(.vertical, PerglassesTokens.deepHeaderVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepHeaderCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(PerglassesTokens.deepHeaderFillOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: PerglassesTokens.deepHeaderCornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(PerglassesTokens.deepHeaderStrokeOpacity),
                                      lineWidth: PerglassesTokens.hairlineWidth)
                )
        )
    }
}

private struct DeepRelationPill: View {
    let symbol: String
    let text: String
    let tint: Color
    let fillOpacity: Double

    var body: some View {
        HStack(spacing: PerglassesTokens.deepPillIconSpacing) {
            Image(systemName: symbol)
                .font(.system(size: PerglassesTokens.fontMicro, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: PerglassesTokens.fontCaption))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, PerglassesTokens.deepPillHorizontalPadding)
        .padding(.vertical, PerglassesTokens.deepPillVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepPillCornerRadius, style: .continuous)
                .fill(tint.opacity(fillOpacity))
        )
    }
}

private struct DeepFallbackBanner: View {
    let message: String
    let onStandardSearch: () -> Void

    var body: some View {
        HStack(spacing: PerglassesTokens.deepHeaderSpacing) {
            Image(systemName: "wifi.slash")
                .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: PerglassesTokens.fontCaption))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button(L10n.tr("Standard Search"), action: onStandardSearch)
                .controlSize(.small)
        }
        .padding(.horizontal, PerglassesTokens.deepBannerHorizontalPadding)
        .padding(.vertical, PerglassesTokens.deepBannerVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepBannerCornerRadius, style: .continuous)
                .fill(Color.orange.opacity(PerglassesTokens.deepBannerFillOpacity))
        )
    }
}

private struct DeepEvidenceCard: View {
    let rank: Int
    let row: ResultRow
    let selected: Bool
    var open: () -> Void = {}
    @Environment(\.controlActiveState) private var controlActiveState

    private var isEmphasized: Bool { controlActiveState != .inactive }
    private var selectionFill: Color {
        Color(nsColor: isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
    }
    private var selectionText: Color {
        isEmphasized ? Color(nsColor: .alternateSelectedControlTextColor) : .primary
    }

    var body: some View {
        HStack(alignment: .top, spacing: PerglassesTokens.deepCardSpacing) {
            Text("\(rank)")
                .font(.system(size: PerglassesTokens.fontCaption, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(selected ? selectionText : .secondary)
                .frame(minWidth: PerglassesTokens.deepRankBadgeMinWidth, minHeight: PerglassesTokens.deepRankBadgeHeight)
                .background(
                    RoundedRectangle(cornerRadius: PerglassesTokens.deepRankBadgeCornerRadius, style: .continuous)
                        .fill(selected
                              ? Color.white.opacity(PerglassesTokens.deepRankBadgeFillOpacity)
                              : Color.primary.opacity(PerglassesTokens.deepRankBadgeFillOpacity))
                )
            ThumbnailView(url: row.url, side: PerglassesTokens.deepCardThumbSide, iconOnly: row.kind == .code)
            VStack(alignment: .leading, spacing: PerglassesTokens.deepCardTextSpacing) {
                HStack(spacing: PerglassesTokens.deepCardMetaSpacing) {
                    Text(row.title)
                        .font(.system(size: PerglassesTokens.fontBody, weight: .semibold))
                        .foregroundStyle(selected ? selectionText : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let place = row.place {
                        PlaceBadge(text: place)
                    }
                    Text(verbatim: row.folder)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(selected
                                         ? selectionText.opacity(PerglassesTokens.codeRowSelectedFolderOpacity)
                                         : .secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .ltrPinned()
                }
                if let excerpt = row.excerpt {
                    Text(highlighted(excerpt, size: PerglassesTokens.fontCaption))
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(selected
                                         ? selectionText.opacity(PerglassesTokens.codeRowSelectedExcerptOpacity)
                                         : .secondary)
                        .lineLimit(2)
                } else {
                    Text(row.reason)
                        .font(.system(size: PerglassesTokens.fontCaption))
                        .foregroundStyle(selected
                                         ? selectionText.opacity(PerglassesTokens.codeRowSelectedExcerptOpacity)
                                         : .secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PerglassesTokens.deepCardHorizontalPadding)
        .padding(.vertical, PerglassesTokens.deepCardVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepCardCornerRadius, style: .continuous)
                .fill(selected ? selectionFill : Color.clear)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.fmt("Evidence %lld, %@, %@, %@", rank, row.kind.localizedTitle, row.name, row.reason))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: row.openTitle, open)
    }
}

struct DeepSearchFallbackView: View {
    let message: String
    let onRetry: () -> Void
    let onStandardSearch: () -> Void

    var body: some View {
        VStack(spacing: PerglassesTokens.emptyStateSpacing) {
            Image(systemName: "wifi.slash")
                .font(.system(size: PerglassesTokens.fontAudioSymbol, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.tr("Deep Search Unavailable"))
                .font(.system(size: PerglassesTokens.fontTitle3, weight: .semibold))
            Text(message)
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: PerglassesTokens.deepFallbackMaxWidth)
            HStack(spacing: PerglassesTokens.deepFallbackActionsSpacing) {
                Button(L10n.tr("Switch to Standard Search"), action: onStandardSearch)
                    .keyboardShortcut(.defaultAction)
                Button(L10n.tr("Retry"), action: onRetry)
            }
            .padding(.top, PerglassesTokens.deepFallbackActionsTopPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Height-locked 4-stage monotonic progress strip for Deep Search (Planning → Retrieving → Verifying → Synthesizing).
private struct DeepStageProgressBar: View {
    @Bindable var search: SearchModel

    private static let stages: [DeepSearchStage] = [.planning, .retrieving, .verifying, .synthesizing]

    private var metricsSummary: String {
        let hops = search.deepHops.count
        let passages = search.deepRows.count
        let files = Set(search.deepRows.map(\.url.path)).count
        if search.deepIsRunning {
            if hops == 0 { return L10n.tr("Planning hops…") }
            return L10n.fmt("Hop %lld/3 · %@ passages · %@ files", hops, passages.formatted(), files.formatted())
        }
        return L10n.fmt("%@ passages across %@ files", passages.formatted(), files.formatted())
    }

    var body: some View {
        HStack(spacing: PerglassesTokens.deepStageSpacing) {
            ForEach(Self.stages, id: \.rawValue) { stage in
                let isDone = search.deepStage.rawValue > stage.rawValue
                let isCurrent = search.deepStage == stage
                HStack(spacing: PerglassesTokens.deepPillIconSpacing) {
                    Circle()
                        .fill(isDone ? Color.green : (isCurrent ? Color.accentColor : Color.secondary.opacity(PerglassesTokens.deepSynthesisStrokeOpacity)))
                        .frame(width: PerglassesTokens.deepStageDotSide, height: PerglassesTokens.deepStageDotSide)
                    Text(stage.localizedTitle)
                        .font(.system(size: PerglassesTokens.fontCaption, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? .primary : .secondary)
                }
            }
            Spacer(minLength: 0)
            Text(metricsSummary)
                .font(.system(size: PerglassesTokens.fontCaption))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, PerglassesTokens.deepHeaderHorizontalPadding)
        .frame(height: PerglassesTokens.deepStageBarHeight)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepStageCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(PerglassesTokens.deepStageFillOpacity))
        )
    }
}

/// Grounded synthesis answer card with clickable inline citations that jump directly to the matching evidence item.
private struct DeepSynthesisCard: View {
    let synthesis: DeepSynthesisResult
    let onSelectCitation: (DeepCitation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PerglassesTokens.deepSynthesisCardSpacing) {
            HStack(spacing: PerglassesTokens.deepCitationSpacing) {
                Image(systemName: "sparkles")
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(synthesis.sourceLabel)
                    .font(.system(size: PerglassesTokens.fontSubhead, weight: .semibold))
                Spacer(minLength: 0)
            }
            Text(synthesis.summary)
                .font(.system(size: PerglassesTokens.fontBody))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !synthesis.citations.isEmpty {
                FlowRow(spacing: PerglassesTokens.deepCitationSpacing) {
                    ForEach(synthesis.citations) { citation in
                        Button {
                            onSelectCitation(citation)
                        } label: {
                            Label(citation.label, systemImage: "doc.text.magnifyingglass")
                                .font(.system(size: PerglassesTokens.fontMicro, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, PerglassesTokens.deepCitationPaddingH)
                                .padding(.vertical, PerglassesTokens.deepCitationPaddingV)
                                .background(
                                    RoundedRectangle(cornerRadius: PerglassesTokens.deepCitationCornerRadius, style: .continuous)
                                        .fill(Color.accentColor.opacity(PerglassesTokens.deepCitationFillOpacity))
                                )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.fmt("Jump to %@", citation.label))
                    }
                }
            }
        }
        .padding(PerglassesTokens.deepSynthesisCardPadding)
        .background(
            RoundedRectangle(cornerRadius: PerglassesTokens.deepSynthesisCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(PerglassesTokens.deepSynthesisFillOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: PerglassesTokens.deepSynthesisCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(PerglassesTokens.deepSynthesisStrokeOpacity),
                                      lineWidth: PerglassesTokens.hairlineWidth)
                )
        )
    }
}

/// Native Liquid Glass action bar for Deep Search & multi-select results (Talk to Results + Save as AI Folder).
struct SearchResultsActionBar: View {
    @Bindable var search: SearchModel

    private var scopeLabel: String {
        let selectedCount = search.selectedRows.count
        let totalCount = search.rows.count
        if selectedCount > 1 {
            return L10n.fmt("Selected %@ of %@", selectedCount.formatted(), totalCount.formatted())
        }
        return L10n.fmt("All %@ results", totalCount.formatted())
    }

    var body: some View {
        HStack(spacing: PerglassesTokens.deepActionBarSpacing) {
            Text(scopeLabel)
                .font(.system(size: PerglassesTokens.fontCaption, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let notice = search.handoffNotice {
                Text(verbatim: "·")
                    .foregroundStyle(.tertiary)
                Text(notice)
                    .font(.system(size: PerglassesTokens.fontCaption))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: PerglassesTokens.deepActionBarSpacing) {
                saveAIFolderButton
                talkToResultsButton
            }
        }
        .padding(.horizontal, PerglassesTokens.deepActionBarPaddingH)
        .padding(.vertical, PerglassesTokens.deepActionBarPaddingV)
    }

    @ViewBuilder
    private var saveAIFolderButton: some View {
        Button {
            search.presentSaveAIFolderSheet()
        } label: {
            Label(L10n.tr("Save as AI Folder"), systemImage: "sparkles.rectangle.stack")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(L10n.tr("Save current results as an AI Folder (⇧⌘S)"))
    }

    @ViewBuilder
    private var talkToResultsButton: some View {
        Button {
            search.talkToResults()
        } label: {
            Label(L10n.tr("Talk to Results"), systemImage: "bubble.left.and.text.bubble.right")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .help(L10n.tr("Continue in Gravitas with selected results (⌘T)"))
    }
}
