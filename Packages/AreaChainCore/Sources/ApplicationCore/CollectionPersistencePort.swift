import CoreContracts
import Domain

public struct CollectionDeletion: Equatable, Sendable {
    public let object: ObjectRef
    public let expectedRevision: ObjectRevision
    public let newRevision: ObjectRevision
    public let modifiedAt: Instant
    public init(object: ObjectRef, expectedRevision: ObjectRevision, newRevision: ObjectRevision, modifiedAt: Instant) {
        self.object = object; self.expectedRevision = expectedRevision; self.newRevision = newRevision; self.modifiedAt = modifiedAt
    }
}
public typealias CollectionRestoration = CollectionDeletion

public enum LocalCollectionMutation: Equatable, Sendable {
    case create(ManualCollectionSnapshot)
    case replace(ManualCollectionSnapshot, expectedRevision: ObjectRevision)
    case delete(CollectionDeletion)
    case restore(CollectionRestoration)
    public var target: ObjectRef {
        switch self {
        case .create(let value), .replace(let value, _): value.reference.object
        case .delete(let value), .restore(let value): value.object
        }
    }
}
public struct LocalCollectionRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: LocalCollectionMutation
    public init(reference: CommitRequestRef, mutation: LocalCollectionMutation) { self.reference = reference; self.mutation = mutation }
}
public enum CollectionTargetLookup: Equatable, Sendable {
    case reference(ObjectRef), name(String)
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.reference(let left), .reference(let right)): left == right
        case (.name(let left), .name(let right)): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }
}
public struct CollectionPage: Equatable, Sendable {
    public let items: [ManualCollectionSnapshot]
    public let next: ObjectID?
    public init(items: [ManualCollectionSnapshot], next: ObjectID?) { self.items = items; self.next = next }
}

/// 在一个读事务中确认候选当前值及从已知墓碑到活动头的已提交历史。
public protocol CollectionRestorationVerificationPort: Sendable {
    func verifiesCollectionRestoration(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) throws -> Bool
}

extension CollectionRestorationVerificationPort {
    public func verifiesCollectionRestoration(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) throws -> Bool { false }
}

/// 普通合成集合：删除只停止活动组织，保留成员关系、顺序与墓碑供后续显式恢复，不删除源对象。
public protocol CollectionPersistencePort: CollectionRestorationVerificationPort {
    func readCollection(_ reference: ObjectRef) throws -> ManualCollectionSnapshot?
    func readCollectionTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot
    func listCollections(limit: Int, after: ObjectID?) throws -> CollectionPage
    func listRecycledCollections(limit: Int, after: ObjectID?) throws -> CollectionPage
    func readCollectionRestoreTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot
    func commitCollection(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot>
    func resolveCollection(_ reference: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>?
    /// 只核对已保存的完整结果；nil不授予重建未提交意图或再次提交的资格。
    func readCollectionResult(_ reference: CommitRequestRef) throws -> CollectionStoredResult?
}

extension CollectionPersistencePort {
    public func listRecycledCollections(limit: Int, after: ObjectID?) throws -> CollectionPage { throw CollectionValidation.invalidMutation }
    public func readCollectionRestoreTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot {
        throw CollectionValidation.invalidMutation
    }
}
