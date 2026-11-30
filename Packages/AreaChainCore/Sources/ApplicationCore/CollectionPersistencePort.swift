import CoreContracts
import Domain

public struct CollectionDeletion: Equatable, Sendable {
    public let object: ObjectRef
    public let expectedRevision: ObjectRevision
    public let newRevision: ObjectRevision
    public let modifiedAt: Instant
    public let effectiveAt: Instant?

    public init(object: ObjectRef, expectedRevision: ObjectRevision, newRevision: ObjectRevision, modifiedAt: Instant, effectiveAt: Instant? = nil) {
        self.object = object; self.expectedRevision = expectedRevision; self.newRevision = newRevision; self.modifiedAt = modifiedAt
        self.effectiveAt = effectiveAt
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

public struct CollectionRestorationCheck: Hashable, Sendable {
    public let tombstone: ManualCollectionSnapshot
    public let current: ManualCollectionSnapshot

    public init(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) {
        self.tombstone = tombstone; self.current = current
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(tombstone.reference); hasher.combine(current.reference)
    }
}

public struct CollectionRestorationVerification: Equatable, Sendable {
    public let check: CollectionRestorationCheck
    public let verified: Bool

    public init(check: CollectionRestorationCheck, verified: Bool) {
        self.check = check; self.verified = verified
    }
}

/// 单个读事务核对全部候选当前值和恢复链，按输入顺序逐项返回原检查值及结论。
public protocol CollectionRestorationVerificationPort: Sendable {
    func verifyCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification]
}

extension CollectionRestorationVerificationPort {
    public func verifyCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification] {
        checks.map { .init(check: $0, verified: false) }
    }

    public func verifiesCollectionRestoration(from tombstone: ManualCollectionSnapshot, to current: ManualCollectionSnapshot) throws -> Bool {
        try confirmsCollectionRestorations([.init(from: tombstone, to: current)])
    }

    public func confirmsCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> Bool {
        guard !checks.isEmpty else { return true }
        var seen: Set<CollectionRestorationCheck> = []
        let distinct = checks.filter { seen.insert($0).inserted }
        let results = try verifyCollectionRestorations(distinct)
        return results.count == distinct.count && zip(distinct, results).allSatisfy { check, result in
            result.check == check && result.verified
        }
    }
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
