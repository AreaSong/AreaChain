import CoreContracts
import Domain

/// 绑定同次查得的集合修订与内容搜索，结果不具备成员关系身份。
public struct CollectionSearchSnapshot: Equatable, Sendable {
    public let collection: ObjectRevisionRef
    public let search: ContentSearchSnapshot

    public init(collection: ObjectRevisionRef, search: ContentSearchSnapshot) {
        self.collection = collection
        self.search = search
    }
}

public protocol CollectionSearchPort: Sendable {
    func searchCollection(_ collection: ObjectRevisionRef, budget: ContentSearchBudget,
                          cancellation: ContentSearchCancellation) throws -> CollectionSearchSnapshot
    func collectionSearchPage(_ snapshot: CollectionSearchSnapshot, after cursor: ContentSearchCursor,
                              limit: Int) throws -> ContentSearchPage
    func openCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef,
                                 location: ContentSearchLocation) throws -> ContentSearchOpened
    func verifyCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef,
                                   location: ContentSearchLocation) throws
}
