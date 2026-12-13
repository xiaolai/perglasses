import Foundation

/// One local rebinding adjustment produced by `RecipePortability.adaptForThisMac`.
public struct RebindChange: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case homePathRebound
        case appPathRebound
        case hotkeyRebound
        case approvalStripped
        case idReassigned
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
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: json) + 1))
        let safeName = sanitizeHeaderLine(clean.name)
        let kwLine = clean.keyword.map { "- **Keyword:** `\(sanitizeHeaderLine($0))`\n" } ?? ""
        let hkLine = clean.hotkey.map { "- **Suggested Hotkey:** `\(sanitizeHeaderLine($0))`\n" } ?? ""
        return """
        # Perglasses Recipe: \(safeName)

        - **Capability Tier:** \(clean.computedTier().badgeTitle)
        \(kwLine)\(hkLine)- **Steps:** \(clean.steps.count)

        \(fence)json
        \(json)
        \(fence)
        """
    }

    private static func sanitizeHeaderLine(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "`", with: "'")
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
    /// 1. Strips `approvedDigest` immediately and assigns a fresh local ID so imports never silently overwrite existing recipes.
    /// 2. Rebinds foreign `/Users/<other>/...` paths to `homeDirectory` and rejects path traversal (`..`) or root escapes.
    /// 3. Rebinds missing `.app` paths via `installedApps` (`AppCatalog`).
    /// 4. Suggests a conflict-free hotkey if `recipe.hotkey` collides with `existingHotkeys`.
    /// 5. Never auto-grants T2/T3 capabilities or touches XPC grants.
    public static func adaptForThisMac(
        _ rawText: String,
        existingHotkeys: Set<String>,
        installedApps: [AppItem],
        existingRecipeIDs: Set<String> = [],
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
        recipe.lastRunAt = nil

        // ALWAYS mint a fresh local recipe ID (case-insensitively unique) so foreign imports NEVER silently overwrite any existing local recipe.
        let originalID = recipe.id
        let loweredExistingIDs = Set(existingRecipeIDs.map { $0.lowercased() })
        var freshID = "imported-\(UUID().uuidString.prefix(12).lowercased())"
        while loweredExistingIDs.contains(freshID.lowercased()) {
            freshID = "imported-\(UUID().uuidString.prefix(12).lowercased())"
        }
        recipe = RecipeIR(
            schemaVersion: recipe.schemaVersion,
            id: freshID,
            name: recipe.name,
            keyword: recipe.keyword,
            hotkey: recipe.hotkey,
            requiredContext: Set(recipe.requiredContext),
            steps: recipe.steps,
            declaredTier: recipe.declaredTier,
            approvedDigest: nil,
            lastRunAt: nil
        )
        changes.append(RebindChange(
            kind: .idReassigned,
            field: "id",
            originalValue: originalID,
            adaptedValue: freshID
        ))

        let normalizedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        let openAllowedRoots = [normalizedHome, "/Applications", "/System/Applications"]
        let moveAllowedRoots = [normalizedHome]
        var reboundSteps: [RecipeStep] = []

        for (idx, step) in recipe.steps.enumerated() {
            switch step {
            case let .openPathOrApp(path, reveal):
                let (homeRebound, didRebindHome) = try rebindForeignHome(path, localHome: normalizedHome)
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
                   !FileManager.default.fileExists(atPath: expandHome(homeRebound, localHome: normalizedHome)),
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
                try validateContainedImportPath(finalPath, localHome: normalizedHome, allowedRoots: openAllowedRoots)
                reboundSteps.append(.openPathOrApp(path: finalPath, revealInFinder: reveal))

            case let .moveOrRenameFile(src, dst, createParents):
                let (reboundSrc, srcChanged) = try rebindForeignHome(src, localHome: normalizedHome)
                if srcChanged {
                    changes.append(RebindChange(
                        kind: .homePathRebound,
                        field: "step[\(idx)].source",
                        originalValue: src,
                        adaptedValue: reboundSrc
                    ))
                }
                let (reboundDst, dstChanged) = try rebindForeignHome(dst, localHome: normalizedHome)
                if dstChanged {
                    changes.append(RebindChange(
                        kind: .homePathRebound,
                        field: "step[\(idx)].destination",
                        originalValue: dst,
                        adaptedValue: reboundDst
                    ))
                }
                try validateContainedImportPath(reboundSrc, localHome: normalizedHome, allowedRoots: moveAllowedRoots)
                try validateContainedImportPath(reboundDst, localHome: normalizedHome, allowedRoots: moveAllowedRoots)
                reboundSteps.append(.moveOrRenameFile(source: reboundSrc, destination: reboundDst, createParents: createParents))

            case let .runSignedScript(exec, argv, timeoutMs):
                var newArgv: [String] = []
                for (aIdx, arg) in argv.enumerated() {
                    let (reboundArg, changed) = try rebindForeignHome(arg, localHome: normalizedHome)
                    if changed {
                        try validateContainedImportPath(reboundArg, localHome: normalizedHome, allowedRoots: moveAllowedRoots)
                        changes.append(RebindChange(
                            kind: .homePathRebound,
                            field: "step[\(idx)].argv[\(aIdx)]",
                            originalValue: arg,
                            adaptedValue: reboundArg
                        ))
                    } else if arg.hasPrefix("/") || arg.hasPrefix("~/") {
                        try RecipeValidator.validateSafePath(arg)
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

    private static func longestBacktickRun(in text: String) -> Int {
        var best = 0
        var current = 0
        for ch in text {
            if ch == "`" {
                current += 1
                if current > best { best = current }
            } else {
                current = 0
            }
        }
        return best
    }

    private static func extractJSONBlock(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }

        let lines = trimmed.components(separatedBy: "\n")
        var fenceLen: Int?
        var bodyLines: [String] = []
        for rawLine in lines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if let openLen = fenceLen {
                if stripped.count >= openLen && stripped.allSatisfy({ $0 == "`" }) {
                    return bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                bodyLines.append(line)
            } else if stripped.hasPrefix("```") {
                let tickCount = stripped.prefix(while: { $0 == "`" }).count
                let info = stripped.dropFirst(tickCount).trimmingCharacters(in: .whitespaces).lowercased()
                if info.isEmpty || info == "json" {
                    fenceLen = tickCount
                    bodyLines = []
                }
            }
        }
        return trimmed
    }

    private static func expandHome(_ path: String, localHome: String) -> String {
        if path == "~" { return localHome }
        if path.hasPrefix("~/") { return localHome + String(path.dropFirst(1)) }
        return path
    }

    private static func rebindForeignHome(_ path: String, localHome: String) throws -> (String, Bool) {
        if path.contains("\0") || path.split(separator: "/").contains("..") {
            throw RecipePortabilityError.invalidFormat("Path traversal ('..') or NUL byte is not allowed: \(path)")
        }
        guard path.hasPrefix("/Users/") else { return (path, false) }
        if path == localHome || path.hasPrefix(localHome + "/") {
            return (path, false)
        }
        let remainder = path.dropFirst("/Users/".count)
        guard let slash = remainder.firstIndex(of: "/") else {
            return (localHome, true)
        }
        let suffix = String(remainder[slash...])
        let rebound = localHome + suffix
        let standardized = URL(fileURLWithPath: rebound).standardizedFileURL.path
        let stdHome = URL(fileURLWithPath: localHome).standardizedFileURL.path
        guard standardized == stdHome || standardized.hasPrefix(stdHome + "/") else {
            throw RecipePortabilityError.invalidFormat("Rebound path escapes local home directory: \(path)")
        }
        return (rebound, true)
    }

    private static func validateContainedImportPath(
        _ rawPath: String,
        localHome: String,
        allowedRoots: [String]
    ) throws {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{{") && trimmed.hasSuffix("}}") { return }
        if trimmed.contains("\0") || trimmed.split(separator: "/").contains("..") {
            throw RecipePortabilityError.invalidFormat("Path traversal is forbidden in imported recipes: \(rawPath)")
        }
        let expanded = expandHome(trimmed, localHome: localHome)
        guard expanded.hasPrefix("/") else {
            throw RecipePortabilityError.invalidFormat("Imported recipe paths must be absolute or home-relative: \(rawPath)")
        }
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let normalizedRoots = allowedRoots.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        guard let matchedRoot = normalizedRoots.first(where: { standardized == $0 || standardized.hasPrefix($0 + "/") }) else {
            throw RecipePortabilityError.invalidFormat("Imported path outside allowed local roots: \(rawPath)")
        }
        // Check symlink containment for the deepest existing ancestor inside `matchedRoot` (if `matchedRoot` exists on disk).
        let fm = FileManager.default
        if fm.fileExists(atPath: matchedRoot) {
            let canonicalRoot = URL(fileURLWithPath: matchedRoot).resolvingSymlinksInPath().standardizedFileURL.path
            var probe = URL(fileURLWithPath: standardized)
            while !fm.fileExists(atPath: probe.path) && probe.path != matchedRoot && probe.path != "/" {
                probe.deleteLastPathComponent()
            }
            if fm.fileExists(atPath: probe.path) {
                let resolvedProbe = probe.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedProbe == canonicalRoot || resolvedProbe.hasPrefix(canonicalRoot + "/") else {
                    throw RecipePortabilityError.invalidFormat("Imported path resolves via symlink outside allowed roots: \(rawPath)")
                }
            }
        }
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
