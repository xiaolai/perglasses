import Foundation
import PerglassesCore

/// Converts read-only `EstateHygieneReport` findings into a dry-run, unapproved, **T1-undoable `RecipeIR`**
/// archive plan (`moveOrRenameFile`) so humans inspect every move before execution and can undo 100% safely
/// via `RecipeUndoJournal` (with intervening-edit protection).
public nonisolated enum EstateHygienePlanner {
    /// Default reversible archive directory inside the user's home Documents folder (never permanently deletes!).
    public static func defaultArchiveDirectory(homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: Date())
        return URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Perglasses Archive", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
            .path
    }

    /// Builds a validated, unapproved, T1-reversible archive `RecipeIR` for selected estate hygiene findings.
    /// Returns `nil` when there are no selected findings to archive.
    public static func buildArchiveRecipe(
        from report: EstateHygieneReport,
        selectedIDs: Set<String>? = nil,
        archiveDirectory: String? = nil,
        recipeName: String = "Archive Stale & Duplicate Files"
    ) throws -> RecipeIR? {
        let chosen: [EstateHygieneFinding]
        if let selectedIDs {
            chosen = report.findings.filter { selectedIDs.contains($0.id) }
        } else {
            chosen = report.findings
        }
        guard !chosen.isEmpty else { return nil }

        let targetDir = (archiveDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? defaultArchiveDirectory()
        let dirWithSlash = targetDir.hasSuffix("/") ? targetDir : targetDir + "/"
        try RecipeValidator.validateSafePath(targetDir)

        var steps: [RecipeStep] = []
        steps.reserveCapacity(chosen.count)
        for finding in chosen {
            try RecipeValidator.validateSafePath(finding.path)
            steps.append(.moveOrRenameFile(
                source: finding.path,
                destination: dirWithSlash,
                createParents: true
            ))
        }

        let recipe = RecipeIR(
            schemaVersion: RecipeIR.currentSchemaVersion,
            id: "estate-hygiene-\(report.indexGenID)-\(UUID().uuidString.prefix(6).lowercased())",
            name: recipeName,
            keyword: nil,
            hotkey: nil,
            requiredContext: [],
            steps: steps,
            declaredTier: .t1ReversibleLocal,
            approvedDigest: nil, // Always unapproved: requires explicit human dry-run review + HumanGestureToken
            lastRunAt: nil
        )
        try RecipeValidator.validate(recipe)
        return recipe
    }
}
