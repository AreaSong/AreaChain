import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore: CollectionSearchPort {
    public func searchCollection(_ collection: ObjectRevisionRef, budget: ContentSearchBudget,
                                 cancellation: ContentSearchCancellation) throws -> CollectionSearchSnapshot {
        try scope.validate(collection.object)
        guard budget.maxObjects >= 0, budget.maxMatches >= 0 else { throw ContentSearchError.invalidBudget }
        return try taskDefinitionStore.queue.read { db in
            try cancellation.check()
            try validateAggregateRead(db)
            let query = try currentCollectionQuery(collection, in: db)
            let result = try searchSnapshot(.init(query: query, budget: budget), cancellation: cancellation, in: db, collection: collection)
            return .init(collection: collection, search: result)
        }
    }

    public func collectionSearchPage(_ snapshot: CollectionSearchSnapshot, after cursor: ContentSearchCursor,
                                     limit: Int) throws -> ContentSearchPage {
        try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            try validateCollectionSearch(snapshot, in: db)
            try validateSearchCriteria(snapshot.search.query, in: db)
            guard snapshot.search.readStamp == (try listReadStamp(in: db)) else { throw ContentSearchError.cursorMismatch }
            return try snapshot.search.page(query: snapshot.search.query, after: cursor, limit: limit)
        }
    }

    public func openCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef,
                                        location: ContentSearchLocation) throws -> ContentSearchOpened {
        try scope.validate(object)
        return try readResourceScope { db, bytes in
            try validateCollectionSearch(snapshot, in: db)
            return try openedSearchHit(snapshot.search, object: object, location: location, bytes: bytes, in: db)
        }
    }

    public func verifyCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef,
                                          location: ContentSearchLocation) throws {
        try scope.validate(object)
        try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            try validateCollectionSearch(snapshot, in: db)
            _ = try qualifiedSearchHit(snapshot.search, object: object, location: location, in: db)
        }
    }

    private func validateCollectionSearch(_ snapshot: CollectionSearchSnapshot, in db: Database) throws {
        guard snapshot.search.collectionOrigin == snapshot.collection,
              try currentCollectionQuery(snapshot.collection, in: db) == snapshot.search.query else {
            throw ContentSearchError.staleHit
        }
    }

    private func currentCollectionQuery(_ reference: ObjectRevisionRef, in db: Database) throws -> ContentSearchQuery {
        guard let value = try CollectionStoreValidation.read(reference.object, in: db, scope: scope),
              value.reference == reference, !value.isDeleted, let query = value.query else { throw ContentSearchError.staleHit }
        return query
    }
}
