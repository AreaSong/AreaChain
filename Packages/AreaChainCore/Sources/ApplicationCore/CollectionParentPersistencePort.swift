import CoreContracts
import Domain

public struct CollectionParentRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let child: ObjectRevisionRef
    public let parent: ObjectRevisionRef?
    public let context: HierarchyEditContext

    public init(reference: CommitRequestRef, child: ObjectRevisionRef, parent: ObjectRevisionRef?, context: HierarchyEditContext) {
        self.reference = reference
        self.child = child
        self.parent = parent
        self.context = context
    }
}

/// 归属回执固定原图状态，不作为当前集合或其成员状态的依据。
public struct CollectionParentAssignment: Equatable, Sendable {
    public let child: ObjectRef
    public let parent: ObjectRef?
    public let revision: ObjectRevision

    public init(child: ObjectRef, parent: ObjectRef?, revision: ObjectRevision) {
        self.child = child
        self.parent = parent
        self.revision = revision
    }
}

public struct CollectionChildCursor: Equatable, Sendable {
    public let owner: ObjectRef
    public let revision: ObjectRevision
    public let after: ObjectID
    package let stamp: ListReadStamp

    package init(owner: ObjectRef, revision: ObjectRevision, after: ObjectID, stamp: ListReadStamp) {
        self.owner = owner
        self.revision = revision
        self.after = after
        self.stamp = stamp
    }
}

public struct CollectionParentRelations: Equatable, Sendable {
    public let owner: ManualCollectionSnapshot
    public let assignment: CollectionParentAssignment
    /// 父已回收也保留权威值；children 仅列当前活动的直接子集合。
    public let parent: ManualCollectionSnapshot?
    public let children: [ManualCollectionSnapshot]
    public let next: CollectionChildCursor?

    public init(owner: ManualCollectionSnapshot, assignment: CollectionParentAssignment, parent: ManualCollectionSnapshot?,
                children: [ManualCollectionSnapshot], next: CollectionChildCursor?) {
        self.owner = owner
        self.assignment = assignment
        self.parent = parent
        self.children = children
        self.next = next
    }
}

public struct CollectionParentHistoryCursor: Equatable, Sendable {
    public let owner: ObjectRef
    package let before: Int64
    package let stamp: ListReadStamp

    package init(owner: ObjectRef, before: Int64, stamp: ListReadStamp) {
        self.owner = owner
        self.before = before
        self.stamp = stamp
    }
}

public struct CollectionParentHistoryEntry: Equatable, Sendable {
    public let request: CommitRequestRef
    public let assignment: CollectionParentAssignment

    public init(request: CommitRequestRef, assignment: CollectionParentAssignment) {
        self.request = request
        self.assignment = assignment
    }
}

public struct CollectionParentHistoryPage: Equatable, Sendable {
    public let entries: [CollectionParentHistoryEntry]
    public let next: CollectionParentHistoryCursor?

    public init(entries: [CollectionParentHistoryEntry], next: CollectionParentHistoryCursor?) {
        self.entries = entries
        self.next = next
    }
}

/// 同库普通集合的直接归属，与有序成员编辑及集合回收分开。
public protocol CollectionParentPersistencePort: Sendable {
    func readCollectionRelations(_ object: ObjectRef, limit: Int, after: CollectionChildCursor?) throws -> CollectionParentRelations
    func commitCollectionParent(_ request: CollectionParentRequest) throws -> CommitOutcome<CollectionParentAssignment>
    func resolveCollectionParent(_ reference: CommitRequestRef) throws -> CommitOutcome<CollectionParentAssignment>?
    func listCollectionParentHistory(_ object: ObjectRef, limit: Int, after: CollectionParentHistoryCursor?) throws -> CollectionParentHistoryPage
}
