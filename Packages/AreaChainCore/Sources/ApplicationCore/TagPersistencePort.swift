import CoreContracts
import Domain
import Foundation

public enum TagLookup: Equatable, Sendable {
    case reference(ObjectRef), name(String), recycledName(String)
}

public struct TagRename: Equatable, Sendable {
    public let expected: ObjectRevisionRef
    public let newRevision: ObjectRevision
    public let name: String
    public init(expected: ObjectRevisionRef, newRevision: ObjectRevision, name: String) {
        self.expected = expected; self.newRevision = newRevision; self.name = name
    }
}

public struct TagMembershipEdit: Equatable, Sendable {
    public let tag: ObjectRevisionRef
    public let expectedRevision: ObjectRevision?
    public let proposed: TagMembership
    public init(tag: ObjectRevisionRef, expectedRevision: ObjectRevision?, proposed: TagMembership) {
        self.tag = tag; self.expectedRevision = expectedRevision; self.proposed = proposed
    }
}

public struct TagLifecycleEdit: Equatable, Sendable {
    public let expected: ObjectRevisionRef
    public let newRevision: ObjectRevision
    public let isRecycled: Bool
    public let effectiveAt: Instant?

    public init(expected: ObjectRevisionRef, newRevision: ObjectRevision, isRecycled: Bool, effectiveAt: Instant? = nil) {
        self.expected = expected; self.newRevision = newRevision; self.isRecycled = isRecycled
        self.effectiveAt = effectiveAt
    }
}

public enum TagMutation: Equatable, Sendable {
    case create(LibraryTag), rename(TagRename), membership(TagMembershipEdit), lifecycle(TagLifecycleEdit)
    public var tag: ObjectRef {
        switch self {
        case .create(let value): value.reference.object
        case .rename(let value): value.expected.object
        case .membership(let value): value.tag.object
        case .lifecycle(let value): value.expected.object
        }
    }
}

public struct LocalTagRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: TagMutation
    public init(reference: CommitRequestRef, mutation: TagMutation) { self.reference = reference; self.mutation = mutation }
}

public struct TagStoredValue: Equatable, Sendable {
    public let tag: LibraryTag
    public let membership: TagMembership?
    public init(tag: LibraryTag, membership: TagMembership? = nil) { self.tag = tag; self.membership = membership }
}

public struct TagPage: Equatable, Sendable {
    public let items: [LibraryTag]
    public let next: TagCursor?
    public let memberships: [TagMembership]
    package init(items: [LibraryTag], next: TagCursor?, memberships: [TagMembership] = []) {
        self.items = items; self.next = next; self.memberships = memberships
    }
}

/// 活列表位置绑定原查询与资料库。后续页仍读取当时的当前关系。
public struct TagCursor: Equatable, Sendable {
    package enum Scope: Equatable, Sendable { case catalog(LibraryID, recycled: Bool), member(TagMemberRef), tag(ObjectRef) }
    package let scope: Scope
    package let after: ObjectID
    package init(scope: Scope, after: ObjectID) { self.scope = scope; self.after = after }
}

public struct TagMember: Equatable, Sendable {
    public let relationship: TagMembership
    public let object: ObjectRevisionRef
    public let title: String?
    package init(relationship: TagMembership, object: ObjectRevisionRef, title: String?) {
        self.relationship = relationship; self.object = object; self.title = title
    }
}

public struct TagMemberPage: Equatable, Sendable {
    public let tag: LibraryTag
    public let items: [TagMember]
    public let next: TagCursor?
    package init(tag: LibraryTag, items: [TagMember], next: TagCursor?) { self.tag = tag; self.items = items; self.next = next }
}

public protocol TagPersistencePort: Sendable {
    func readTag(_ target: TagLookup) throws -> LibraryTag?
    func listTags(recycled: Bool, limit: Int, after: TagCursor?) throws -> TagPage
    func tags(on member: TagMemberRef, limit: Int, after: TagCursor?) throws -> TagPage
    func tagMembers(_ tag: ObjectRef, limit: Int, after: TagCursor?) throws -> TagMemberPage
    func readTagTaskDefinition(name: String) throws -> ObjectRef?
    func readTagMembership(_ tag: ObjectRef, member: TagMemberRef) throws -> TagMembership?
    func readTaggedMember(_ tag: ObjectRevisionRef, member: TagMemberRef) throws -> TagMember?
    func commitTag(_ request: LocalTagRequest) throws -> CommitOutcome<TagStoredValue>
    func resolveTag(_ reference: CommitRequestRef) throws -> CommitOutcome<TagStoredValue>?
}
