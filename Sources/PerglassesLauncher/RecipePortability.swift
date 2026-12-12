import Foundation

/// One local rebinding adjustment produced by `RecipePortability.adaptForThisMac`.
public struct RebindChange: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case homePathRebound
        case appPathRebound
        case hotkeyRebound
        case approvalStripped
    }

    public let id: String
    public let kind: Kind
    public let field: String
    public let originalValue: String
    public let adaptedValue: String

    public init(kind: Kind, field: String, originalValue: String, adaptedValue: String) {
        self.id = "\(kind.rawValue):\(field):\(adaptedValue)"
        self.kind = kind
        self.field = field
        self.originalValue = originalValue
        self.adaptedValue = adaptedValue
    }
}

/// Preview diff returned by 3-second local adaptive recipe import before human 1-click "Approve & Pin".
public struct AdaptationDiff: Equatable, Sendable {
    public let adaptedRecipe: RecipeIR
    public let changes: [RebindChange]
    public let warnings: [String]
    public let capabilityTier: CapabilityTier
}

public enum RecipePortabilityError: Error, Equatable, Sendable, LocalizedError {
    case invalidFormat(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidFormat(msg): "Could not parse Perglasses recipe: \(msg)"
        }
    }
}

/// Plain-text `.perglasses.md` / `.json` export and 3-second local Mac adaptive rebinding.
/// Always strips `approvedDigest`, never auto-widens T2/T3 capabilities or XPC grants, and requires
/// explicit human 1-click "Approve & Pin" before pinning the local SHA-256 digest.
public nonisolated enum RecipePortability {
    /// Exports a clean, single-screen human+AI readable `.perglasses.md` document (without local `approvedDigest`).
    public static func exportMarkdown(_ recipe: RecipeIR) -> String {
        var clean = recipe.strippingApproval()
        clean.lastRunAt = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(clean)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let kwLine = clean.keyword.map { "- **Keyword:** `\($0)`\n" } ?? ""
        let hkLine = clean.hotkey.map { "- **Suggested Hotkey:** `\($0)`\n" } ?? ""
        return """
        # Perglasses Recipe: \(clean.name)

        - **Capability Tier:** \(clean.computedTier().badgeTitle)
        \(kwLine)\(hkLine)- **Steps:** \(clean.steps.count)

        ```json
        \(json)
        ```
        """
    }

    /// Parses a `RecipeIR` from either raw JSON or a `.perglasses.md` document containing a fenced `json` block.
    public static func parseRecipe(from rawText: String) throws -> RecipeIR {
        let jsonText = extractJSONBlock(from: rawText)
        guard let data = jsonText.data(using: .utf8) else {
            throw RecipePortabilityError.invalidFormat("Input is not valid UTF-8")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let recipe = try decoder.decode(RecipeIR.self, from: data)
            try RecipeValidator.validate(recipe)
            return recipe
        } catch let validation as RecipeValidationError {
            throw RecipePortabilityError.invalidFormat(validation.localizedDescription)
        } catch {
            throw RecipePortabilityError.invalidFormat(error.localizedDescription)
        }
    }

    /// Adapts a foreign `.perglasses.md` or `.json` recipe for this Mac in `<5ms`:
    /// 1. Strips `approvedDigest` immediately.
    /// 2. Rebinds foreign `/Users/<other>/...` paths to `homeDirectory`.
    /// 3. Rebinds missing `.app` paths via `installedApps` (`AppCatalog`).
    /// 4. Suggests a conflict-free hotkey if `recipe.hotkey` collides with `existingHotkeys`.
    /// 5. Never auto-grants T2/T3 capabilities or touches XPC grants.
    public static func adaptForThisMac(
        _ rawText: String,
        existingHotkeys: Set<String>,
        installedApps: [AppItem],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) throws -> AdaptationDiff {
        var recipe = try parseRecipe(from: rawText)
        var changes: [RebindChange] = []
        var warnings: [String] = []

        if let prevDigest = recipe.approvedDigest, !prevDigest.isEmpty {
            changes.append(RebindChange(
                kind: .approvalStripped,
                field: "approvedDigest",
                originalValue: String(prevDigest.prefix(12)) + "…",
                adaptedValue: "unapproved (requires local review)"
            ))
        }
        recipe = recipe.strippingApproval()

        let normalizedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        var reboundSteps: [RecipeStep] = []

        for (idx, step) in recipe.steps.enumerated() {
            switch step {
            case let .openPathOrApp(path, reveal):
                let (homeRebound, didRebindHome) = rebindForeignHome(path, localHome: normalizedHome)
                if didRebindHome {
                    changes.append(RebindChange(
                        kind: .homePathRebound,
                        field: "step[\(idx)].path",
                        originalValue: path,
                        adaptedValue: homeRebound
                    ))
                }
                let finalPath: String
                if homeRebound.lowercased().hasSuffix(".app"),
                   !FileManager.default.fileExists(atPath: (homeRebound as NSString).expandingTildeInPath),
                   let localApp = matchInstalledApp(forMissingPath: homeRebound, installedApps: installedApps) {
                    changes.append(RebindChange(
                        kind: .appPathRebound,
                        field: "step[\(idx)].app",
                        originalValue: homeRebound,
                        adaptedValue: localApp.url.path
                    ))
                    finalPath = localApp.url.path
                } else {
                    finalPath = homeRebound
                }
                reboundSteps.append(.openPathOrApp(path: finalPath, revealInFinder: reveal))

            case let .moveOrRenameFile(src, dst, createParents):
                let (reboundSrc, srcChanged) = rebindForeignHome(src, localHome: normalizedHome)
                if srcChanged {
                    changes.append(RebindChange(
                        kind: .homePathRebound,
                        field: "step[\(idx)].source",
                        originalValue: src,
                        adaptedValue: reboundSrc
                    ))
                }
                let (reboundDst, dstChanged) = rebindForeignHome(dst, localHome: normalizedHome)
                if dstChanged {
                    changes.append(RebindChange(
                        kind: .homePathRebound,
                        field: "step[\(idx)].destination",
                        originalValue: dst,
                        adaptedValue: reboundDst
                    ))
                }
                reboundSteps.append(.moveOrRenameFile(source: reboundSrc, destination: reboundDst, createParents: createParents))

            case let .runSignedScript(exec, argv, timeoutMs):
                var newArgv: [String] = []
                for (aIdx, arg) in argv.enumerated() {
                    let (reboundArg, changed) = rebindForeignHome(arg, localHome: normalizedHome)
                    if changed {
                        changes.append(RebindChange(
                            kind: .homePathRebound,
                            field: "step[\(idx)].argv[\(aIdx)]",
                            originalValue: arg,
                            adaptedValue: reboundArg
                        ))
                    }
                    newArgv.append(reboundArg)
                }
                reboundSteps.append(.runSignedScript(executablePath: exec, argv: newArgv, timeoutMs: timeoutMs))

            default:
                reboundSteps.append(step)
            }
        }
        recipe.steps = reboundSteps

        // Conflict-free hotkey suggestion
        let loweredExisting = Set(existingHotkeys.map { $0.lowercased() })
        if let hk = recipe.hotkey, loweredExisting.contains(hk.lowercased()) {
            let replacement = suggestFreeHotkey(avoiding: loweredExisting, preferredKey: hk.split(separator: "+").last.map(String.init))
            changes.append(RebindChange(
                kind: .hotkeyRebound,
                field: "hotkey",
                originalValue: hk,
                adaptedValue: replacement ?? "(none)"
            ))
            recipe.hotkey = replacement
        }

        let tier = recipe.computedTier()
        recipe.declaredTier = max(recipe.declaredTier, tier)
        if tier >= .t2DestructiveOrExternal {
            warnings.append("Tier \(tier.badgeTitle) recipe: explicit confirmation will remain required; security permissions are never auto-expanded.")
        }

        return AdaptationDiff(
            adaptedRecipe: recipe,
            changes: changes,
            warnings: warnings,
            capabilityTier: tier
        )
    }

    // MARK: - Internal Helpers

    private static func extractJSONBlock(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }
        if let start = trimmed.range(of: "```json") ?? trimmed.range(of: "```JSON") ?? trimmed.range(of: "```") {
            let afterFence = trimmed[start.upperBound...]
            if let newline = afterFence.firstIndex(of: "\n") {
                let body = afterFence[afterFence.index(after: newline)...]
                if let end = body.range(of: "```") {
                    return String(body[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return trimmed
    }

    private static func rebindForeignHome(_ path: String, localHome: String) -> (String, Bool) {
        guard path.hasPrefix("/Users/") else { return (path, false) }
        if path == localHome || path.hasPrefix(localHome + "/") {
            return (path, false)
        }
        let remainder = path.dropFirst("/Users/".count)
        guard let slash = remainder.firstIndex(of: "/") else {
            return (localHome, true)
        }
        let suffix = String(remainder[slash...])
        return (localHome + suffix, true)
    }

    private static func matchInstalledApp(forMissingPath path: String, installedApps: [AppItem]) -> AppItem? {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        if let exact = installedApps.first(where: { $0.name.lowercased() == base }) {
            return exact
        }
        if let contains = installedApps.first(where: { $0.name.lowercased().contains(base) || base.contains($0.name.lowercased()) }) {
            return contains
        }
        // Fallback browser mapping (Chrome/Arc/Brave -> installed browser such as Safari)
        let browsers = ["google chrome", "chrome", "arc", "brave browser", "firefox", "safari"]
        if browsers.contains(base) {
            return installedApps.first(where: { browsers.contains($0.name.lowercased()) })
        }
        return nil
    }

    private static func suggestFreeHotkey(avoiding existing: Set<String>, preferredKey: String?) -> String? {
        let candidateKeys = ([preferredKey].compactMap { $0 } + ["r", "e", "t", "y", "u", "i", "o", "p", "1", "2", "3", "4", "5", "6", "7", "8", "9"])
        for prefix in ["opt+cmd+", "ctrl+opt+cmd+"] {
            for key in candidateKeys {
                let spec = "\(prefix)\(key.lowercased())"
                if !existing.contains(spec) { return spec }
            }
        }
        return nil
    }
}
