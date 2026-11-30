import CoreContracts
import Foundation

public enum CollectionProtection: String, Sendable { case ordinary, `private` }
public enum CollectionValidation: Error, Equatable, Sendable {
    case emptyTitle, duplicateMemberID, duplicateTarget, invalidTime, unsupportedProtection
    case duplicateIdentity, missingCollection, deletedCollection, staleRevision, invalidMutation
    case requestIdentityMismatch
    case invalidQuery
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
public enum CollectionKind: String, Hashable, Sendable { case manual, smart }

public enum CollectionContents: Equatable, Sendable {
    case manual([CollectionMember])
    case smart(ContentSearchQuery)

    public var kind: CollectionKind {
        switch self {
        case .manual: .manual
        case .smart: .smart
        }
    }
}

/// 手动成员与智能查询互斥，只有手动成员具备持久关系和顺序。
public struct CollectionSnapshot: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let title: String
    public let createdAt: Instant
    public let modifiedAt: Instant
    public let protection: CollectionProtection
    public let isDeleted: Bool
    public let contents: CollectionContents
    public var kind: CollectionKind { contents.kind }
    public var members: [CollectionMember] {
        guard case .manual(let values) = contents else { return [] }
        return values
    }
    public var query: ContentSearchQuery? {
        guard case .smart(let value) = contents else { return nil }
        return value
    }
    public init(reference: ObjectRevisionRef, title: String, createdAt: Instant, modifiedAt: Instant,
                protection: CollectionProtection = .ordinary, isDeleted: Bool = false, members: [CollectionMember]) throws {
        try self.init(reference: reference, title: title, createdAt: createdAt, modifiedAt: modifiedAt,
            protection: protection, isDeleted: isDeleted, contents: .manual(members))
    }

    public init(reference: ObjectRevisionRef, title: String, createdAt: Instant, modifiedAt: Instant,
                protection: CollectionProtection = .ordinary, isDeleted: Bool = false, contents: CollectionContents) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CollectionValidation.emptyTitle }
        guard modifiedAt.value >= createdAt.value else { throw CollectionValidation.invalidTime }
        switch contents {
        case .manual(let members):
            guard Set(members.map(\.id)).count == members.count else { throw CollectionValidation.duplicateMemberID }
            guard Set(members.map(\.target)).count == members.count else { throw CollectionValidation.duplicateTarget }
            for member in members { try LibraryScope(library: reference.object.library).validate(member.target.object) }
            self.contents = contents
        case .smart(let query):
            self.contents = try .smart(Self.smartQuery(query, library: reference.object.library))
        }
        self.reference = reference; self.title = title; self.createdAt = createdAt; self.modifiedAt = modifiedAt
        self.protection = protection; self.isDeleted = isDeleted
    }
    public static let smartTypes: Set<ContentSearchObjectKind> = [.task, .record, .bookmark, .resource]

    public static func smartQuery(_ query: ContentSearchQuery, library: LibraryID) throws -> ContentSearchQuery {
        let types = query.types ?? smartTypes
        guard query.library == library, !types.isEmpty, types.isSubset(of: smartTypes),
              query.text.utf8.count <= 16 * 1024, (1...128).contains(query.localeIdentifier.utf8.count),
              !query.localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              query.directTags.count <= ContentSearchQuery.maximumDirectTags,
              query.directTags.allSatisfy({ $0.library == library }) else { throw CollectionValidation.invalidQuery }
        return .init(library: library, text: query.text, localeIdentifier: query.localeIdentifier, types: types, directTags: query.directTags)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.createdAt == rhs.createdAt &&
            lhs.modifiedAt == rhs.modifiedAt && lhs.protection == rhs.protection && lhs.isDeleted == rhs.isDeleted && lhs.contents == rhs.contents
    }
}
