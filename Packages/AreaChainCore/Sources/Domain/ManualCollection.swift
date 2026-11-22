import CoreContracts
import Foundation

public enum CollectionProtection: String, Sendable { case ordinary, `private` }
public enum CollectionValidation: Error, Equatable, Sendable {
    case emptyTitle, duplicateMemberID, duplicateTarget, invalidTime, unsupportedProtection
    case duplicateIdentity, missingCollection, deletedCollection, staleRevision, invalidMutation
    case requestIdentityMismatch
}
/// 首个手动集合只引用已有对象；类型不是访问资格，不复制源正文或资源。
public enum CollectionMemberTarget: Hashable, Sendable {
    case task(ObjectRef), record(ObjectRef), resource(ContentReference), bookmark(ObjectRef)
    public var reference: ContentReference {
        switch self {
        case .task(let object), .record(let object), .bookmark(let object): .current(object)
        case .resource(let value): value
        }
    }
    public var object: ObjectRef { reference.object }
}
public struct CollectionMember: Equatable, Sendable {
    public let id: RelationID
    public let target: CollectionMemberTarget
    public init(id: RelationID, target: CollectionMemberTarget) { self.id = id; self.target = target }
}
/// members数组就是直接成员顺序；相同对象及版本引用不重复，去重操作保留原成员身份和位置。
public struct ManualCollectionSnapshot: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let title: String
    public let createdAt: Instant
    public let modifiedAt: Instant
    public let protection: CollectionProtection
    public let isDeleted: Bool
    public let members: [CollectionMember]
    public init(reference: ObjectRevisionRef, title: String, createdAt: Instant, modifiedAt: Instant,
                protection: CollectionProtection = .ordinary, isDeleted: Bool = false, members: [CollectionMember]) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CollectionValidation.emptyTitle }
        guard modifiedAt.value >= createdAt.value else { throw CollectionValidation.invalidTime }
        guard Set(members.map(\.id)).count == members.count else { throw CollectionValidation.duplicateMemberID }
        guard Set(members.map(\.target)).count == members.count else { throw CollectionValidation.duplicateTarget }
        for member in members { try LibraryScope(library: reference.object.library).validate(member.target.object) }
        self.reference = reference; self.title = title; self.createdAt = createdAt; self.modifiedAt = modifiedAt
        self.protection = protection; self.isDeleted = isDeleted; self.members = members
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.createdAt == rhs.createdAt &&
            lhs.modifiedAt == rhs.modifiedAt && lhs.protection == rhs.protection && lhs.isDeleted == rhs.isDeleted && lhs.members == rhs.members
    }
}
