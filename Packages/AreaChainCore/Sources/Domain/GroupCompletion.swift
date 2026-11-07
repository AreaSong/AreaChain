import CoreContracts

public enum GroupCompletionError: Error, Equatable, Sendable {
    case incompleteCoverage, unknownCoverage, membershipChanged, targetScopeMismatch
    case staleTarget(OccurrenceRef)
    case duplicateEdit(OccurrenceRef)
}

public struct GroupCompletionEdit: Hashable, Sendable {
    public let target: OccurrenceRef
    public let newRevision: ObjectRevision

    public init(target: OccurrenceRef, newRevision: ObjectRevision) {
        self.target = target
        self.newRevision = newRevision
    }
}

public enum GroupCompletionRetention: Hashable, Sendable {
    case alreadyCompleted, skipped, cancelled
}

public enum GroupCompletionMemberResult: Equatable, Sendable {
    case changed(before: TaskOccurrence, after: TaskOccurrence)
    case retained(TaskOccurrence, GroupCompletionRetention)
}

public struct GroupCompletionResult: Equatable, Sendable {
    public let hierarchy: OccurrenceHierarchy
    public let members: [GroupCompletionMemberResult]
}

public enum GroupCompletionOutcome: Equatable, Sendable {
    case changed(GroupCompletionResult)
    case noChange(GroupCompletionResult)

    public var result: GroupCompletionResult {
        switch self {
        case .changed(let result), .noChange(let result): result
        }
    }
}

public struct GroupCompletionPlan: Equatable, Sendable {
    public let root: OccurrenceRef
    public let membershipRevision: ObjectRevision
    public let targets: [TaskOccurrence]
    private let scope: LibraryScope
    private let links: Set<OccurrenceParentLink>

    public static func freeze(root: OccurrenceRef, in hierarchy: OccurrenceHierarchy) throws -> Self {
        try requireComplete(hierarchy.coverage)
        let targets = try hierarchy.descendantsIncluding(root)
        let references = Set(targets.map(\.reference))
        let links = Set(hierarchy.links.filter { references.contains($0.parent) && references.contains($0.child) })
        return Self(root: root, membershipRevision: hierarchy.membershipRevision, targets: targets,
                    scope: hierarchy.scope, links: links)
    }

    /// 只计算完整候选值；没有数据库写入，耐久原子性仍须提交端再次检查并保证。
    public func applying(to current: OccurrenceHierarchy, edits: [GroupCompletionEdit],
                         fact: OccurrenceFactInput) throws -> GroupCompletionOutcome {
        try validate(current)
        let revisions = try validatedEdits(edits)
        var replacements: [OccurrenceRef: TaskOccurrence] = [:]
        var outcomes: [GroupCompletionMemberResult] = []
        for target in targets {
            let outcome = try complete(target, revision: revisions[target.reference], fact: fact)
            outcomes.append(outcome)
            if case .changed(_, let after) = outcome { replacements[target.reference] = after }
        }
        let updated = try OccurrenceHierarchy(scope: current.scope, membershipRevision: current.membershipRevision,
            coverage: current.coverage, members: current.members.map { replacements[$0.reference] ?? $0 }, links: current.links)
        let result = GroupCompletionResult(hierarchy: updated, members: outcomes)
        return replacements.isEmpty ? .noChange(result) : .changed(result)
    }

    private static func requireComplete(_ coverage: MembershipCoverage) throws {
        switch coverage {
        case .complete: return
        case .incomplete: throw GroupCompletionError.incompleteCoverage
        case .unknown: throw GroupCompletionError.unknownCoverage
        }
    }

    private func validate(_ current: OccurrenceHierarchy) throws {
        try Self.requireComplete(current.coverage)
        guard current.scope == scope, current.membershipRevision == membershipRevision else {
            throw GroupCompletionError.membershipChanged
        }
        let actual = try current.descendantsIncluding(root)
        let references = Set(targets.map(\.reference))
        let actualLinks = Set(current.links.filter { references.contains($0.parent) && references.contains($0.child) })
        guard Set(actual.map(\.reference)) == references, actualLinks == links else {
            throw GroupCompletionError.membershipChanged
        }
        let actualByReference = Dictionary(uniqueKeysWithValues: actual.map { ($0.reference, $0) })
        for target in targets where actualByReference[target.reference] != target {
            throw GroupCompletionError.staleTarget(target.reference)
        }
    }

    private func validatedEdits(_ edits: [GroupCompletionEdit]) throws -> [OccurrenceRef: ObjectRevision] {
        var revisions: [OccurrenceRef: ObjectRevision] = [:]
        for edit in edits {
            guard revisions[edit.target] == nil else { throw GroupCompletionError.duplicateEdit(edit.target) }
            revisions[edit.target] = edit.newRevision
        }
        let required = Set(targets.filter { $0.state == .pending || $0.state == .inProgress }.map(\.reference))
        guard Set(revisions.keys) == required else { throw GroupCompletionError.targetScopeMismatch }
        return revisions
    }

    private func complete(_ target: TaskOccurrence, revision: ObjectRevision?,
                          fact: OccurrenceFactInput) throws -> GroupCompletionMemberResult {
        switch target.state {
        case .pending, .inProgress:
            guard let revision else { throw GroupCompletionError.targetScopeMismatch }
            let mutation = try target.applying(.complete,
                context: .init(expectedRevision: target.revision, newRevision: revision), fact: fact)
            return .changed(before: target, after: mutation.occurrence)
        case .completed:
            _ = try target.applying(.complete,
                context: .init(expectedRevision: target.revision, newRevision: target.revision), fact: fact)
            return .retained(target, .alreadyCompleted)
        case .skipped: return .retained(target, .skipped)
        case .cancelled: return .retained(target, .cancelled)
        }
    }
}
