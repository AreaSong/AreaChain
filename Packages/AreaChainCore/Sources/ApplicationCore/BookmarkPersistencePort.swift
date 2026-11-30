import CoreContracts
import Domain

public enum BookmarkTargetLookup: Sendable { case object(ObjectRef), name(String) }

public struct BookmarkStatusEdit: Equatable, Sendable {
    public let object: ObjectRef
    public let expected: ObjectRevision
    public let revision: ObjectRevision
    public let modifiedAt: Instant
    public let recycled: Bool

    public let effectiveAt: Instant?

    public init(object: ObjectRef, expected: ObjectRevision, revision: ObjectRevision, modifiedAt: Instant, recycled: Bool, effectiveAt: Instant? = nil) {
        self.object = object; self.expected = expected; self.revision = revision; self.modifiedAt = modifiedAt; self.recycled = recycled
        self.effectiveAt = effectiveAt
    }
}

public enum BookmarkMutation: Equatable, Sendable {
    case create(BookmarkSnapshot)
    case replace(BookmarkSnapshot, expected: ObjectRevision)
    case setRecycled(BookmarkStatusEdit)

    public var target: ObjectRef {
        switch self {
        case .create(let value), .replace(let value, _): value.reference.object
        case .setRecycled(let edit): edit.object
        }
    }
}

public struct LocalBookmarkRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: BookmarkMutation
    public init(reference: CommitRequestRef, mutation: BookmarkMutation) { self.reference = reference; self.mutation = mutation }
}

public struct BookmarkPage: Equatable, Sendable {
    public let items: [BookmarkSnapshot]
    public let next: ObjectID?
    public init(items: [BookmarkSnapshot], next: ObjectID?) { self.items = items; self.next = next }
}

public struct BookmarkRestorationCheck: Equatable, Sendable {
    public let tombstone: BookmarkSnapshot
    public let current: BookmarkSnapshot
    public init(tombstone: BookmarkSnapshot, current: BookmarkSnapshot) { self.tombstone = tombstone; self.current = current }
}

public struct BookmarkRestorationResult: Equatable, Sendable {
    public let check: BookmarkRestorationCheck
    public let verified: Bool
    public init(check: BookmarkRestorationCheck, verified: Bool) { self.check = check; self.verified = verified }
}

/// 普通合成库中已保存的链接元数据。读取与提交均为本地操作。
public protocol BookmarkPersistencePort: Sendable {
    func readBookmark(_ object: ObjectRef) throws -> BookmarkSnapshot?
    func readBookmarkTarget(_ target: BookmarkTargetLookup, recycled: Bool) throws -> BookmarkSnapshot
    func listBookmarks(recycled: Bool, limit: Int, after: ObjectID?) throws -> BookmarkPage
    func commitBookmark(_ request: LocalBookmarkRequest) throws -> CommitOutcome<BookmarkSnapshot>
    func readBookmarkResult(_ reference: CommitRequestRef) throws -> BookmarkStoredResult?
    func verifyBookmarkRestorations(_ checks: [BookmarkRestorationCheck]) throws -> [BookmarkRestorationResult]
}
