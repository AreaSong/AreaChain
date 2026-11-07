import CoreContracts
import Domain

public struct CommandPreparationValues: Equatable, Sendable {
    public let expectedMembershipRevision: ObjectRevision
    public let revisionCandidates: [GroupCompletionEdit]
    public let fact: OccurrenceFactInput

    public init(expectedMembershipRevision: ObjectRevision, revisionCandidates: [GroupCompletionEdit], fact: OccurrenceFactInput) {
        self.expectedMembershipRevision = expectedMembershipRevision
        self.revisionCandidates = revisionCandidates; self.fact = fact
    }
}

public enum PreparedCommandAction: Equatable, Sendable {
    case occurrences(PreparedOccurrenceCompletion)
    case group(PreparedGroupCompletion)
}

public struct PreparedTextCommand: Equatable, Sendable {
    public let bound: BoundCommandPipeline
    public let action: PreparedCommandAction
}

public enum TextCommandPreparation: Equatable, Sendable {
    case search(String)
    case help([ActionDefinition])
    case prepared(PreparedTextCommand)
    case notPrepared(CommandIssue)
}

/// 文本入口只做解析、全链预检与纯值准备；没有 submit、系统服务或可执行字符串回调。
public struct TextCommandPreparer: Sendable {
    public let completion: CompletionPreparer
    public let targets: CommandTargetContext
    public let values: CommandPreparationValues

    public init(completion: CompletionPreparer, targets: CommandTargetContext, values: CommandPreparationValues) {
        self.completion = completion; self.targets = targets; self.values = values
    }

    public func prepare(_ source: String) -> TextCommandPreparation {
        do {
            switch try CommandParser.parse(source) {
            case .search(let text): return .search(text)
            case .help: return .help(CompletionActionCatalog.definitions)
            case .command(let syntax):
                let bound = try CommandBinder.bind(syntax, registrations: CompletionActionCatalog.commands)
                guard bound.steps.count == 1 else { throw CommandIssue.pipelineExecutionUnavailable }
                let action = try prepare(bound.steps[0])
                return .prepared(.init(bound: bound, action: action))
            }
        } catch let issue as CommandIssue { return .notPrepared(issue) }
        catch let issue as PreparationIssue { return .notPrepared(.preparation(issue)) }
        catch let issue as TaskTargetSelectionError { return .notPrepared(.preparation(.selection(issue))) }
        catch let issue as ContractViolation { return .notPrepared(.preparation(.scope(issue))) }
        catch let issue as GroupCompletionError { return .notPrepared(.preparation(.hierarchy(issue))) }
        catch let issue as HierarchyValidation { return .notPrepared(.preparation(.structure(issue))) }
        catch { return .notPrepared(.preparation(.unexpectedDomainFailure)) }
    }

    private func prepare(_ step: BoundCommandStep) throws -> PreparedCommandAction {
        let resolver = CommandTargetResolver(snapshot: completion.snapshot, context: targets)
        let candidates = try (step.parameters["target"] ?? []).flatMap { value -> [TaskTargetCandidate] in
            guard case .target(let word) = value else { throw CommandIssue.missingParameter("target") }
            return try resolver.resolve(word)
        }
        let version: UInt
        if case .unsignedInteger(let value) = step.parameters["version"]?.first { version = value }
        else { version = step.registration.contract.version }
        let contract = ActionContract(id: step.registration.contract.id, version: version)
        if contract.id == CompleteGroupAction.definition.contract.id {
            guard case .target(let word) = step.parameters["target"]?.first else {
                throw CommandIssue.missingParameter("target")
            }
            return try group(candidates, contract: contract, at: word.range)
        }
        guard contract.id == CompleteOccurrencesAction.definition.contract.id else {
            throw PreparationIssue.unknownAction(contract.id)
        }
        let selected = try FrozenOccurrenceSelection.freeze(candidates, in: completion.snapshot.scope)
        let input = CompleteOccurrencesInput(candidates: candidates, extent: extent(step),
            expectedMembershipRevision: values.expectedMembershipRevision, proposal: proposal(selected.targets))
        switch completion.prepare(IntentDraft<CompleteOccurrencesAction>(input: input, contract: contract)) {
        case .prepared(let plan): return .occurrences(plan)
        case .notPrepared(let issue): throw issue
        }
    }

    private func group(_ candidates: [TaskTargetCandidate], contract: ActionContract,
                       at range: CommandSourceRange) throws -> PreparedCommandAction {
        guard candidates.count == 1, let candidate = candidates.first else {
            throw CommandIssue.invalidValue("target cardinality", range)
        }
        let selected = try FrozenOccurrenceSelection.freeze(candidates, in: completion.snapshot.scope)
        guard let root = selected.targets.first else { throw TaskTargetSelectionError.emptySelection }
        let frozen = try GroupCompletionPlan.freeze(root: root.reference, in: completion.snapshot)
        let input = CompleteGroupInput(root: candidate, expectedMembershipRevision: values.expectedMembershipRevision,
                                      proposal: proposal(frozen.targets))
        switch completion.prepare(IntentDraft<CompleteGroupAction>(input: input, contract: contract)) {
        case .prepared(let plan): return .group(plan)
        case .notPrepared(let issue): throw issue
        }
    }

    private func extent(_ step: BoundCommandStep) -> CompletionSelectionExtent {
        switch step.parameters["scope"]?.first {
        case .choice("all-known"): return .allKnown
        case .choice("all-matching"): return .allMatching
        default: return .explicitTargets
        }
    }

    private func proposal(_ selected: [TaskOccurrence]) -> CompletionProposal {
        let changing = Set(selected.filter { $0.state == .pending || $0.state == .inProgress }.map(\.reference))
        return CompletionProposal(edits: values.revisionCandidates.filter { changing.contains($0.target) }, fact: values.fact)
    }
}
