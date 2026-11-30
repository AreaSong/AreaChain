import CoreContracts
import Domain

public struct TaskParentRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let child: ObjectRef
    public let parent: ObjectRef?
    public let context: HierarchyEditContext
    public let childLifecycle: ObjectRevision?
    public let parentLifecycle: ObjectRevision?

    public init(reference: CommitRequestRef, child: ObjectRef, parent: ObjectRef?, context: HierarchyEditContext,
                childLifecycle: ObjectRevision? = nil, parentLifecycle: ObjectRevision? = nil) {
        self.reference = reference; self.child = child; self.parent = parent; self.context = context
        self.childLifecycle = childLifecycle; self.parentLifecycle = parentLifecycle
    }
}

/// 请求回执只保留原归属事实，当前显示须另外读取。
public struct TaskParentAssignment: Equatable, Sendable {
    public let child: ObjectRef
    public let parent: ObjectRef?
    public let revision: ObjectRevision

    public init(child: ObjectRef, parent: ObjectRef?, revision: ObjectRevision) {
        self.child = child; self.parent = parent; self.revision = revision
    }
}

public struct TaskChildrenCursor: Equatable, Sendable {
    public let owner: ObjectRef
    public let revision: ObjectRevision
    public let after: ObjectID
    package let stamp: ListReadStamp?

    public init(owner: ObjectRef, revision: ObjectRevision, after: ObjectID) {
        self.init(owner: owner, revision: revision, after: after, stamp: nil)
    }

    package init(owner: ObjectRef, revision: ObjectRevision, after: ObjectID, stamp: ListReadStamp?) {
        self.owner = owner; self.revision = revision; self.after = after; self.stamp = stamp
    }
}

public struct TaskParentRelations: Equatable, Sendable {
    public let assignment: TaskParentAssignment
    public let parent: TaskDefinition?
    public let hasRecycledParent: Bool
    public let children: [TaskDefinition]
    public let next: TaskChildrenCursor?

    public init(assignment: TaskParentAssignment, parent: TaskDefinition?, children: [TaskDefinition], next: TaskChildrenCursor?, hasRecycledParent: Bool = false) {
        self.assignment = assignment; self.parent = parent; self.children = children; self.next = next
        self.hasRecycledParent = hasRecycledParent
    }
}

/// 一次性事项定义的直接归属，不读写执行成员关系或执行事实。
public protocol TaskParentPersistencePort: Sendable {
    func readTaskRelations(_ object: ObjectRef, limit: Int, after: TaskChildrenCursor?) throws -> TaskParentRelations
    func commitTaskParent(_ request: TaskParentRequest) throws -> CommitOutcome<TaskParentAssignment>
    func resolveTaskParent(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskParentAssignment>?
}
