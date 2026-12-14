import AppKit
import PerglassesCore
import Foundation

/// One clickable inline citation linking a Deep Search synthesized answer back to a specific evidence row.
struct DeepCitation: Identifiable, Equatable, Sendable {
    let rowID: String
    let label: String
    let segmentID: Int64
    let loc: Double?

    var id: String { "\(rowID)|\(label)" }
}

/// Synthesized grounded answer shown above Deep Search evidence cards.
struct DeepSynthesisResult: Equatable, Sendable {
    let summary: String
    let citations: [DeepCitation]
    let sourceLabel: String
}

/// Coordinates the live `active-search-context.json` bridge, Gravitas handoff (`⌘T`), and Deep Search cited synthesis.
enum GravitasHandoff {
    /// Builds a deterministic extractive grounded summary with clickable citations from top evidence rows.
    static func extractiveSynthesis(question: String, rows: [ResultRow], relations: [DeepRelation]) -> DeepSynthesisResult? {
        let topRows = Array(rows.prefix(4))
        guard !topRows.isEmpty else { return nil }

        var citations: [DeepCitation] = []
        var parts: [String] = []

        if !relations.isEmpty {
            let confirmedText = relations.prefix(3).map(\.summary).joined(separator: "; ")
            parts.append(confirmedText)
        }

        for row in topRows {
            let placeSuffix = row.place.map { " · \($0)" } ?? ""
            let label = "\(row.title)\(placeSuffix)"
            citations.append(DeepCitation(
                rowID: row.id,
                label: label,
                segmentID: row.segmentID,
                loc: row.loc
            ))
            if let excerpt = row.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !excerpt.isEmpty {
                let snippet = String(excerpt.prefix(180))
                parts.append("\(row.title): \(snippet)")
            }
        }

        let summary: String
        if parts.isEmpty {
            summary = L10n.fmt("Found %@ grounded evidence items matching “%@”.", rows.count.formatted(), question)
        } else {
            summary = parts.prefix(3).joined(separator: " — ")
        }
        return DeepSynthesisResult(
            summary: summary,
            citations: citations,
            sourceLabel: L10n.tr("Grounded Evidence Summary")
        )
    }

    /// Writes `active-search-context.json` (`0600`) with metadata + paths/segment IDs only (zero raw file bodies).
    @discardableResult
    static func publishContext(
        indexDirectory: URL,
        sessionID: String,
        surface: String,
        query: String,
        indexGenID: UInt64,
        selectedRows: [ResultRow],
        allRows: [ResultRow],
        deepRelations: [DeepRelation] = []
    ) -> ActiveSearchContext {
        let context = ActiveSearchContext(
            sessionID: sessionID,
            surface: surface,
            query: query,
            indexGenID: indexGenID,
            selectedItems: selectedRows.map(Self.item(from:)),
            allResultItems: Array(allRows.prefix(60)).map(Self.item(from:)),
            deepRelations: deepRelations.map {
                ActiveSearchRelation(
                    subject: $0.subject,
                    relation: $0.relation,
                    object: $0.object,
                    evidenceIDs: $0.evidenceIDs
                )
            }
        )
        try? ActiveSearchContextStore.write(context, to: indexDirectory)
        return context
    }

    /// Locks the current selection snapshot and hands off to Gravitas (or copies a ready-to-paste grounded context reference).
    @MainActor
    static func handoffToGravitas(
        indexDirectory: URL,
        sessionID: String,
        surface: String,
        query: String,
        indexGenID: UInt64,
        selectedRows: [ResultRow],
        allRows: [ResultRow],
        deepRelations: [DeepRelation] = []
    ) -> String {
        let chosen = selectedRows.isEmpty ? allRows : selectedRows
        let context = publishContext(
            indexDirectory: indexDirectory,
            sessionID: sessionID,
            surface: surface,
            query: query,
            indexGenID: indexGenID,
            selectedRows: chosen,
            allRows: allRows,
            deepRelations: deepRelations
        )
        let count = chosen.count
        let names = chosen.prefix(5).map(\.title).joined(separator: ", ")
        let prompt = "Use perglasses_get_selection(session_id: \"\(context.sessionID)\", scope: \"selected\") to inspect \(count) Perglasses result(s) for query \"\(query)\" [gen #\(indexGenID)]: \(names)"

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)

        // If Gravitas.app is installed locally, bring it forward cleanly.
        if let gravitasURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.lixiaolai.gravitas")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.lixiaolai.Gravitas")
            ?? (FileManager.default.fileExists(atPath: "/Applications/Gravitas.app")
                ? URL(fileURLWithPath: "/Applications/Gravitas.app")
                : nil) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: gravitasURL, configuration: config)
        }
        return L10n.fmt("Ready for Gravitas (%@ items · gen #%@)", count.formatted(), indexGenID.formatted())
    }

    private static func item(from row: ResultRow) -> ActiveSearchItem {
        ActiveSearchItem(
            path: row.url.path,
            fileKind: row.kind.rawValue,
            segmentID: row.segmentID,
            loc: row.loc,
            locEnd: row.locEnd,
            modified: row.modified.timeIntervalSince1970,
            size: row.size,
            excerpt: row.excerpt
        )
    }
}
