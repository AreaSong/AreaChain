import CoreContracts
import Domain

public enum TaskGroupFailure: Error, Equatable, Sendable {
    case unsupportedRoot, incompleteTree, staleTree, invalidRequest
}

/// 根以内的真实定义边及其唯一实体执行。回收节点参与结构资格核对。
public struct TaskGroupNode: Equatable, Sendable {
    public let occurrence: TaskOccurrence
    public let parent: ObjectRef?
    public let lifecycle: TaskDefinition.Lifecycle?

    package init(occurrence: TaskOccurrence, parent: ObjectRef?, lifecycle: TaskDefinition.Lifecycle?) {
        self.occurrence = occurrence; self.parent = parent; self.lifecycle = lifecycle
    }
}

public struct TaskGroupSnapshot: Equatable, Sendable {
    public let root: OccurrenceRef
    public let graphRevision: ObjectRevision
    public let nodes: [TaskGroupNode]

    package init(root: OccurrenceRef, graphRevision: ObjectRevision, nodes: [TaskGroupNode]) throws {
        self.root = root; self.graphRevision = graphRevision; self.nodes = nodes
        _ = try rawHierarchy()
    }

    private func rawHierarchy() throws -> OccurrenceHierarchy {
        let objects = nodes.map { $0.occurrence.reference.task }
        guard Set(objects).count == objects.count,
              let rootNode = nodes.first(where: { $0.occurrence.reference == root }),
              rootNode.parent == nil, rootNode.lifecycle?.isRecycled != true,
              nodes.allSatisfy({ $0.occurrence.recurrence == nil }) else { throw TaskGroupFailure.incompleteTree }
        let byObject = Dictionary(uniqueKeysWithValues: nodes.map { ($0.occurrence.reference.task, $0.occurrence.reference) })
        let edges = try nodes.compactMap { node -> OccurrenceParentLink? in
            guard let parent = node.parent else { return nil }
            guard let source = byObject[parent] else { throw TaskGroupFailure.incompleteTree }
            return .init(parent: source, child: node.occurrence.reference)
        }
        let raw = try OccurrenceHierarchy(scope: .init(library: root.task.library), membershipRevision: graphRevision,
            coverage: .complete, members: nodes.map(\.occurrence), links: edges)
        guard try raw.descendantsIncluding(root).count == nodes.count else { throw TaskGroupFailure.incompleteTree }
        return raw
    }

    /// 压缩边只供活动执行规则使用。读票和提交核对仍使用 nodes 中的真实父边。
    package func activeHierarchy() throws -> OccurrenceHierarchy {
        let raw = try rawHierarchy()
        let byObject = Dictionary(uniqueKeysWithValues: nodes.map { ($0.occurrence.reference.task, $0) })
        var nearest: [ObjectRef: OccurrenceRef] = [:]
        var active: [TaskOccurrence] = []
        var edges: [OccurrenceParentLink] = []
        for occurrence in try raw.descendantsIncluding(root) {
            let object = occurrence.reference.task
            guard let node = byObject[object] else { throw TaskGroupFailure.incompleteTree }
            let ancestor = node.parent.flatMap { nearest[$0] }
            if node.lifecycle?.isRecycled == true {
                nearest[object] = ancestor
            } else {
                nearest[object] = occurrence.reference
                active.append(occurrence)
                if let ancestor { edges.append(.init(parent: ancestor, child: occurrence.reference)) }
            }
        }
        return try OccurrenceHierarchy(scope: raw.scope, membershipRevision: graphRevision, coverage: .complete, members: active, links: edges)
    }

    public func prepare(reference: CommitRequestRef, fact: OccurrenceFactInput) throws -> TaskGroupRequest {
        let edits = nodes.compactMap { node -> GroupCompletionEdit? in
            let value = node.occurrence
            guard node.lifecycle?.isRecycled != true, value.state == .pending || value.state == .inProgress else { return nil }
            return .init(target: value.reference, newRevision: .fresh())
        }
        let request = TaskGroupRequest(reference: reference, snapshot: self, proposal: .init(edits: edits, fact: fact))
        _ = try request.prepared()
        return request
    }
}

public struct TaskGroupRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let snapshot: TaskGroupSnapshot
    public let proposal: CompletionProposal

    package init(reference: CommitRequestRef, snapshot: TaskGroupSnapshot, proposal: CompletionProposal) {
        self.reference = reference; self.snapshot = snapshot; self.proposal = proposal
    }

    public func accepts(_ output: TaskGroupResult, changed: Bool) -> Bool {
        guard output.root == snapshot.root, let plan = try? prepared() else { return false }
        let expected = plan.preview.result.members
        let changes = expected.compactMap {
            if case .changed(_, let occurrence) = $0 { return occurrence }
            return nil as TaskOccurrence?
        }
        let retained = expected.compactMap {
            if case .retained(let occurrence, _) = $0 { return occurrence }
            return nil as TaskOccurrence?
        }
        let lifecycle = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.occurrence.reference, $0.lifecycle) })
        return changed == !changes.isEmpty && output.changed.map(\.occurrence) == changes && output.retained == retained &&
            output.changed.allSatisfy {
                $0.definition.kind == .oneTime && !$0.definition.isRecycled &&
                    $0.definition.lifecycle == (lifecycle[$0.occurrence.reference] ?? nil)
            }
    }

    package func prepared() throws -> PreparedGroupCompletion {
        guard reference.library == snapshot.root.task.library, proposal.fact.source == .user else { throw TaskGroupFailure.invalidRequest }
        let active = try snapshot.activeHierarchy()
        guard let root = active.members.first(where: { $0.reference == snapshot.root }) else { throw TaskGroupFailure.invalidRequest }
        let input = CompleteGroupInput(root: .occurrence(root), expectedMembershipRevision: snapshot.graphRevision, proposal: proposal)
        switch CompletionPreparer(snapshot: active).prepare(IntentDraft<CompleteGroupAction>(input: input)) {
        case .prepared(let value): return value
        case .notPrepared(let issue): throw issue
        }
    }
}

public struct TaskGroupResult: Equatable, Sendable {
    public let root: OccurrenceRef
    public let changed: [TaskAggregateSnapshot]
    public let retained: [TaskOccurrence]

    package init(root: OccurrenceRef, changed: [TaskAggregateSnapshot], retained: [TaskOccurrence]) {
        self.root = root; self.changed = changed; self.retained = retained
    }
}

public protocol TaskGroupPersistencePort: Sendable {
    func readTaskGroup(_ root: OccurrenceRef, cancellation: ContentSearchCancellation?) throws -> TaskGroupSnapshot
    func commitTaskGroup(_ request: TaskGroupRequest, requiring selection: TaskListFilterSelection?,
                         cancellation: ContentSearchCancellation?) throws -> CommitOutcome<TaskGroupResult>
    func resolveTaskGroup(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskGroupResult>?
}

public extension TaskGroupPersistencePort {
    func commitTaskGroup(_ request: TaskGroupRequest, requiring selection: TaskListFilterSelection?) throws -> CommitOutcome<TaskGroupResult> {
        try commitTaskGroup(request, requiring: selection, cancellation: nil)
    }
}
