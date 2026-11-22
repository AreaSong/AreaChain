import CoreContracts
import Domain

/// 正文导航的只读投影，不复制正文模型或将摘要持久化为独立标题。
public struct ObjectDocumentSnapshot: Equatable, Sendable {
    public let owner: DocumentOwner
    public let title: String?
    public let document: ContentDocument
    public init(owner: DocumentOwner, title: String?, document: ContentDocument) {
        self.owner = owner; self.title = title; self.document = document
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && RecordMetadata.literalTitleEqual(lhs.title, rhs.title) && lhs.document == rhs.document
    }
}

public struct LocatedDocumentSnapshot: Equatable, Sendable {
    public let object: ObjectDocumentSnapshot
    public let location: BodyLocation
    public init(object: ObjectDocumentSnapshot, location: BodyLocation) { self.object = object; self.location = location }
}

public enum DocumentObjectReadError: Error, Equatable, Sendable { case missingObject, versionUnavailable, missingLocation }
public enum ContentObjectRead: Equatable, Sendable {
    case document(LocatedDocumentSnapshot)
    case resource(ResourceRead)
    case bookmark(BookmarkSnapshot)
    case bookmarkOffline(BookmarkOfflineSnapshot)
}

public protocol DocumentObjectPersistencePort: Sendable {
    func readContentObject(_ reference: ContentReference, position: BodyLocation.Position) throws -> ContentObjectRead
    func readObjectDocument(_ reference: ObjectRef) throws -> ObjectDocumentSnapshot?
    func readLocation(_ target: ContentReference, position: BodyLocation.Position) throws -> LocatedDocumentSnapshot
    /// 仅当前正文的实际出现关系；请求历史和旧回执不能增加反向引用计数。
    func readBacklinks(to reference: ObjectRef) throws -> [RelationRef]
}

extension DocumentObjectPersistencePort {
    public func readContentObject(_ reference: ContentReference, position: BodyLocation.Position) throws -> ContentObjectRead {
        .document(try readLocation(reference, position: position))
    }
}
