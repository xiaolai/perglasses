import Foundation

/// Compiles untrusted JSON proposal payloads (from `PerglassesControl.StagedProposal`) into
/// strictly validated, unapproved `RecipeIR` instances inside `PerglassesLauncher`.
///
/// Security boundary:
/// - External principals NEVER approve recipes (`approvedDigest` is ALWAYS `nil` on compilation).
/// - External proposals may ONLY emit safe T0/T1 declarative `RecipeStep` primitives (zero `runSignedScript`,
///   zero shells, zero `brokerControlAction`).
/// - Keeps `PerglassesLauncher` completely decoupled from `PerglassesControl` and `PerglassesCLI`.
public nonisolated enum RecipeProposalCompiler {
    public struct UntrustedStepDTO: Codable, Equatable, Sendable {
        public let kind: String
        public let template: String?
        public let autoPaste: Bool?
        public let path: String?
        public let revealInFinder: Bool?
        public let source: String?
        public let destination: String?
        public let createParents: Bool?
        public let windowAction: String?
        public let query: String?
        public let fileKind: String?
        public let mode: String?
        public let input: String?
        public let title: String?
        public let body: String?
    }

    public struct UntrustedProposalDTO: Codable, Equatable, Sendable {
        public let id: String
        public let principalID: String
        public let title: String
        public let suggestedKeyword: String?
        public let suggestedHotkey: String?
        public let steps: [UntrustedStepDTO]
    }

    /// Compiles raw JSON bytes of a `StagedProposal` into a validated, UNAPPROVED `RecipeIR`.
    public static func compile(fromJSON data: Data) throws -> RecipeIR {
        let dto = try JSONDecoder().decode(UntrustedProposalDTO.self, from: data)
        return try compile(dto)
    }

    /// Compiles an `UntrustedProposalDTO` into a validated, UNAPPROVED `RecipeIR` (T0/T1 only).
    public static func compile(_ dto: UntrustedProposalDTO) throws -> RecipeIR {
        let trimmedTitle = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw RecipeValidationError.emptySteps
        }
        guard !dto.steps.isEmpty else {
            throw RecipeValidationError.emptySteps
        }

        var compiledSteps: [RecipeStep] = []
        var reqContext = Set<ContextRequirement>()
        var elevatesToExternalT2 = false

        for step in dto.steps {
            let kind = step.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch kind {
            case "paste_text":
                let template = step.template ?? ""
                if template.contains("{{clipboard}}") { reqContext.insert(.readClipboard) }
                if template.contains("{{selection}}") { reqContext.insert(.readSelection) }
                compiledSteps.append(.pasteText(template: template, autoPaste: step.autoPaste ?? false))
            case "open_path_or_app":
                let path = step.path ?? ""
                try RecipeValidator.validateSafePath(path)
                compiledSteps.append(.openPathOrApp(path: path, revealInFinder: step.revealInFinder ?? false))
            case "open_url":
                let template = step.template ?? ""
                if template.contains("{{clipboard}}") {
                    reqContext.insert(.readClipboard)
                    elevatesToExternalT2 = true
                }
                if template.contains("{{selection}}") {
                    reqContext.insert(.readSelection)
                    elevatesToExternalT2 = true
                }
                if template.contains("{{finder") {
                    reqContext.insert(.readFinderSelection)
                    elevatesToExternalT2 = true
                }
                compiledSteps.append(.openURL(template: template))
            case "move_or_rename_file":
                let src = step.source ?? ""
                let dst = step.destination ?? ""
                try RecipeValidator.validateSafePath(src)
                try RecipeValidator.validateSafePath(dst)
                if src.contains("{{finder") { reqContext.insert(.readFinderSelection) }
                compiledSteps.append(.moveOrRenameFile(source: src, destination: dst, createParents: step.createParents ?? true))
            case "window_action":
                guard let rawAct = step.windowAction, let act = WindowAction(rawValue: rawAct) else {
                    throw RecipeValidationError.invalidTransformMode("windowAction:\(step.windowAction ?? "")")
                }
                compiledSteps.append(.windowAction(action: act))
            case "dictionary_lookup":
                compiledSteps.append(.dictionaryLookup(query: step.query ?? "{{selection}}"))
            case "search_index":
                compiledSteps.append(.searchIndex(query: step.query ?? "", kind: step.fileKind))
            case "transform_text":
                let mode = step.mode ?? ""
                let input = step.input ?? "{{clipboard}}"
                if input.contains("{{clipboard}}") { reqContext.insert(.readClipboard) }
                if input.contains("{{selection}}") { reqContext.insert(.readSelection) }
                compiledSteps.append(.transformText(mode: mode, input: input))
            case "notify":
                compiledSteps.append(.notify(title: step.title ?? trimmedTitle, body: step.body ?? ""))
            default:
                throw RecipeValidationError.bannedShellExecutable("proposal-step-disallowed:\(step.kind)")
            }
        }

        let recipe = RecipeIR(
            schemaVersion: RecipeIR.currentSchemaVersion,
            id: "proposed-\(dto.id)",
            name: trimmedTitle,
            keyword: dto.suggestedKeyword,
            hotkey: dto.suggestedHotkey,
            requiredContext: reqContext,
            steps: compiledSteps,
            // Escalate external URL templates carrying private clipboard/selection/Finder context to T2 confirmation!
            declaredTier: elevatesToExternalT2 ? .t2DestructiveOrExternal : nil,
            approvedDigest: nil, // NEVER auto-approved; requires explicit native human approval!
            lastRunAt: nil
        )
        try RecipeValidator.validate(recipe)
        return recipe
    }
}
