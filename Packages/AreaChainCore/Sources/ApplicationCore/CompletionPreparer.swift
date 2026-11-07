import CoreContracts
import Domain

/// 只依赖已经读取的值，不接收写入/权限/系统服务；覆盖和资料库绑定均不是授权证明。
public struct CompletionPreparer: Sendable {
    public let snapshot: OccurrenceHierarchy

    public init(snapshot: OccurrenceHierarchy) { self.snapshot = snapshot }

    public func prepare(_ draft: CompletionDraft) -> CompletionPreparation {
        switch draft {
        case .occurrences(let draft): .occurrences(prepare(draft))
        case .group(let draft): .group(prepare(draft))
        }
    }

    public func prepare(_ draft: IntentDraft<CompleteOccurrencesAction>) -> Preparation<PreparedOccurrenceCompletion> {
        capture {
            let action = try definition(draft.contract, expected: CompleteOccurrencesAction.definition.contract)
            let input = draft.input
            try requireRevision(input.expectedMembershipRevision)
            try requireCoverage(for: input.extent)
            let frozen = try select(input.candidates)
            try validateTargets(frozen.targets)
            try validateExtent(frozen.targets, extent: input.extent)
            let preview = try preview(frozen.targets, proposal: input.proposal)
            return PreparedOccurrenceCompletion(action: action, targets: frozen.targets,
                membershipRevision: snapshot.membershipRevision, extent: input.extent, coverage: snapshot.coverage,
                preview: preview, proposal: input.proposal, scope: snapshot.scope)
        }
    }

    public func prepare(_ draft: IntentDraft<CompleteGroupAction>) -> Preparation<PreparedGroupCompletion> {
        capture {
            let action = try definition(draft.contract, expected: CompleteGroupAction.definition.contract)
            let input = draft.input
            try requireRevision(input.expectedMembershipRevision)
            let selection = try select([input.root])
            try validateTargets(selection.targets)
            guard let root = selection.targets.first else { throw TaskTargetSelectionError.emptySelection }
            let frozen = try GroupCompletionPlan.freeze(root: root.reference, in: snapshot)
            let preview = try frozen.applying(to: snapshot, edits: input.proposal.edits, fact: input.proposal.fact)
            return PreparedGroupCompletion(action: action, frozen: frozen, preview: preview, proposal: input.proposal)
        }
    }

    /// 纯值重核供后续执行边界使用；返回 nil 也不代表获得授权或可以跳过原子提交检查。
    public func issue(revalidating plan: PreparedOccurrenceCompletion) -> PreparationIssue? {
        let checked: Preparation<PreparedOccurrenceCompletion> = capture {
            guard plan.scope == snapshot.scope else { throw PreparationIssue.staleMembership }
            try requireRevision(plan.membershipRevision)
            try requireCoverage(for: plan.extent)
            guard plan.coverage == snapshot.coverage else { throw PreparationIssue.staleMembership }
            try validateTargets(plan.targets)
            try validateExtent(plan.targets, extent: plan.extent)
            return plan
        }
        if case .notPrepared(let issue) = checked { return issue }
        return nil
    }

    public func issue(revalidating plan: PreparedGroupCompletion) -> PreparationIssue? {
        let checked: Preparation<PreparedGroupCompletion> = capture {
            _ = try plan.frozen.applying(to: snapshot, edits: plan.proposal.edits, fact: plan.proposal.fact)
            return plan
        }
        if case .notPrepared(let issue) = checked { return issue }
        return nil
    }

    private func definition(_ requested: ActionContract, expected: ActionContract) throws -> ActionDefinition {
        let definition = try CompletionActionCatalog.resolve(requested).get()
        guard requested == expected else {
            throw PreparationIssue.inputActionMismatch(expected: expected, actual: requested)
        }
        return definition
    }

    private func requireRevision(_ expected: ObjectRevision) throws {
        guard snapshot.membershipRevision == expected else { throw PreparationIssue.staleMembership }
    }

    private func requireCoverage(for extent: CompletionSelectionExtent) throws {
        if extent == .allMatching && snapshot.coverage != .complete {
            throw PreparationIssue.insufficientCoverage(snapshot.coverage)
        }
    }

    private func select(_ candidates: [TaskTargetCandidate]) throws -> FrozenOccurrenceSelection {
        let byTask = Dictionary(grouping: snapshot.members, by: { $0.reference.task })
        let bound = try candidates.map { candidate -> TaskTargetCandidate in
            guard case .definition(let definition, _) = candidate else { return candidate }
            let object = definition.reference.object
            try snapshot.scope.validate(object)
            // 候选自带列表可能被截断；只有完整绑定快照能参与“事项只有一次执行”的判断。
            guard snapshot.coverage == .complete else { throw PreparationIssue.insufficientCoverage(snapshot.coverage) }
            let current = try FrozenOccurrenceSelection.freeze([
                .definition(definition, occurrences: byTask[object] ?? [])
            ], in: snapshot.scope)
            let supplied = try FrozenOccurrenceSelection.freeze([candidate], in: snapshot.scope)
            guard supplied == current else { throw PreparationIssue.definitionCandidatesMismatch(object) }
            guard let target = current.targets.first else { throw TaskTargetSelectionError.emptySelection }
            return .occurrence(target)
        }
        return try FrozenOccurrenceSelection.freeze(bound, in: snapshot.scope)
    }

    private func validateTargets(_ targets: [TaskOccurrence]) throws {
        let current = Dictionary(uniqueKeysWithValues: snapshot.members.map { ($0.reference, $0) })
        for target in targets {
            guard current[target.reference] == target else { throw PreparationIssue.staleTarget(target.reference) }
        }
    }

    private func validateExtent(_ targets: [TaskOccurrence], extent: CompletionSelectionExtent) throws {
        guard extent != .explicitTargets else { return }
        guard Set(targets.map(\.reference)) == Set(snapshot.members.map(\.reference)) else {
            throw PreparationIssue.selectionScopeMismatch
        }
    }

    private func preview(_ targets: [TaskOccurrence], proposal: CompletionProposal) throws -> [OccurrenceMutation] {
        var revisions: [OccurrenceRef: ObjectRevision] = [:]
        for edit in proposal.edits {
            guard revisions[edit.target] == nil else { throw GroupCompletionError.duplicateEdit(edit.target) }
            revisions[edit.target] = edit.newRevision
        }
        let required = Set(targets.filter { $0.state == .pending || $0.state == .inProgress }.map(\.reference))
        guard Set(revisions.keys) == required else { throw GroupCompletionError.targetScopeMismatch }
        return try targets.map { target in
            try target.applying(.complete, context: .init(expectedRevision: target.revision,
                newRevision: revisions[target.reference] ?? target.revision), fact: proposal.fact)
        }
    }

    private func capture<Plan>(_ operation: () throws -> Plan) -> Preparation<Plan> {
        do { return .prepared(try operation()) }
        catch let issue as PreparationIssue { return .notPrepared(issue) }
        catch let issue as TaskTargetSelectionError { return .notPrepared(.selection(issue)) }
        catch let issue as ContractViolation { return .notPrepared(.scope(issue)) }
        catch let issue as GroupCompletionError { return .notPrepared(.hierarchy(issue)) }
        catch let issue as HierarchyValidation { return .notPrepared(.structure(issue)) }
        catch let issue as DomainValidation { return .notPrepared(.domain(issue)) }
        catch { return .notPrepared(.unexpectedDomainFailure) }
    }
}
