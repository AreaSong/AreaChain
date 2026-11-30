import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct SearchObjectValue {
    let revision: ObjectRevisionRef
    let kind: ContentSearchObjectKind
    let title: String?
    let document: ContentDocument?
    var resource: ResourceSnapshot?
    var bookmark: BookmarkSnapshot?
    var offline: BookmarkOfflineSnapshot?
}

enum StoredContentSearchLane { case active, recycled }

private struct SearchPredicate {
    let sql: String
    let arguments: StatementArguments

    init(_ query: ContentSearchQuery, in db: Database, scope: LibraryScope) throws {
        guard query.directTags.count <= ContentSearchQuery.maximumDirectTags else { throw ContentSearchError.invalidQuery }
        var clauses: [String] = [], arguments = StatementArguments()
        if let types = query.types {
            guard !types.isEmpty else { throw ContentSearchError.invalidQuery }
            let kinds = types.map(\.rawValue).sorted()
            clauses.append("o.kind IN (" + Array(repeating: "?", count: kinds.count).joined(separator: ",") + ")")
            arguments += StatementArguments(kinds)
        }
        for tag in query.directTags.sorted(by: { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }) {
            try scope.validate(tag)
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM tags WHERE library=? AND object=?", arguments: TagRows.objectKey(tag)),
                  try !TagRows.tag(row, scope: scope).isRecycled else { throw ContentSearchError.unavailableTag }
            clauses.append("""
                EXISTS (SELECT 1 FROM tag_memberships m
                WHERE m.library=o.library AND m.tag=? AND m.member=o.object AND m.member_kind=o.kind AND m.linked=1)
                """)
            arguments += [tag.object.rawValue.uuidString]
        }
        sql = clauses.map { " AND " + $0 }.joined()
        self.arguments = arguments
    }

    func contains(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM objects o WHERE o.library=? AND o.object=?" + sql,
            arguments: TagRows.objectKey(object) + arguments) != nil
    }
}

extension TemporaryTaskStore {
    func validateSearchCriteria(_ query: ContentSearchQuery, in db: Database) throws {
        _ = try SearchPredicate(query, in: db, scope: scope)
    }

    public func searchPage(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage {
        guard snapshot.query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        guard snapshot.collectionOrigin == nil else { throw ContentSearchError.cursorMismatch }
        if snapshot.query.hasFilters {
            try taskDefinitionStore.queue.read { db in
                try validateAggregateRead(db)
                _ = try SearchPredicate(snapshot.query, in: db, scope: scope)
                let stamp = try listReadStamp(in: db)
                guard snapshot.readStamp == stamp else { throw ContentSearchError.cursorMismatch }
            }
        }
        return try snapshot.page(query: snapshot.query, after: cursor, limit: limit)
    }

    public func verifySearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws {
        guard snapshot.query.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        guard snapshot.collectionOrigin == nil else { throw ContentSearchError.staleHit }
        try validate(object)
        try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            _ = try qualifiedSearchHit(snapshot, object: object, location: location, in: db)
        }
    }

    func searchSnapshot(_ request: ContentSearchRequest, cancellation: ContentSearchCancellation, in db: Database,
                        collection: ObjectRevisionRef? = nil) throws -> ContentSearchSnapshot {
        var hits: [ContentSearchHit] = [], scanned = 0
        let readStamp = try request.query.hasFilters ? listReadStamp(in: db) : nil
        func snapshot(_ status: ContentSearchStatus) -> ContentSearchSnapshot {
            .init(query: request.query, hits: status == .cancelled ? [] : hits, status: status,
                scannedObjects: scanned, readStamp: readStamp, collectionOrigin: collection)
        }
        do {
            try cancellation.check()
            let predicate = try SearchPredicate(request.query, in: db, scope: scope)
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT o.library,o.object,o.kind FROM objects o LEFT JOIN collections c ON c.library=o.library AND c.object=o.object
                LEFT JOIN bookmarks b ON b.library=o.library AND b.object=o.object
                LEFT JOIN tags t ON t.library=o.library AND t.object=o.object
                LEFT JOIN records r ON r.library=o.library AND r.object=o.object
                LEFT JOIN tasks a ON a.library=o.library AND a.object=o.object
                LEFT JOIN resources f ON f.library=o.library AND f.object=o.object
                WHERE o.library=? AND (o.kind!='collection' OR c.deleted=0) AND (o.kind!='bookmark' OR b.recycled=0)
                  AND (o.kind!='tag' OR t.recycled=0) AND (o.kind!='record' OR r.recycled=0)
                  AND (o.kind!='resource' OR f.recycled=0) AND (o.kind!='task' OR a.recycled=0)
                \(predicate.sql)
                ORDER BY o.object
                """,
                arguments: [scope.library.rawValue.uuidString] + predicate.arguments)
            while let row = try cursor.next() {
                try cancellation.check()
                guard scanned < request.budget.maxObjects else { return snapshot(.partial(.objectBudget)) }
                let reference = try searchReference(row)
                guard let value = try searchObject(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
                let hit = try searchHit(value, query: request.query, cancellation: cancellation)
                scanned += 1
                if let hit {
                    guard hits.count < request.budget.maxMatches else { return snapshot(.partial(.matchBudget)) }
                    hits.append(hit)
                }
            }
            try cancellation.check()
            return snapshot(.complete)
        } catch ContentSearchError.cancelled { return snapshot(.cancelled) }
    }

    func tagMemberProjection(_ member: TagMemberRef, in db: Database) throws -> (reference: ObjectRevisionRef, title: String?)? {
        let object = member.object
        guard try objectKind(object, in: db) == member.kind.rawValue else { return nil }
        switch member.kind {
        case .task:
            guard let value = try definition(object, in: db), !value.isRecycled else { return nil }
            return (value.reference, value.title)
        case .record:
            guard let value = try recordMetadata(object, in: db), !value.isRecycled else { return nil }
            return (value.reference, value.title)
        case .resource:
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resources WHERE library=? AND object=?",
                arguments: TagRows.objectKey(object)) else { throw TaskPersistenceError.corruptRecord }
            let value = try ResourceStoreValidation.metadata(row, scope: scope)
            return value.isRecycled ? nil : (value.reference, value.name)
        case .bookmark:
            guard let value = try BookmarkStoreRows.read(object, in: db, scope: scope), !value.isRecycled else { return nil }
            return (value.reference, value.title)
        case .collection:
            guard let row = try Row.fetchOne(db, sql: "SELECT payload FROM collections WHERE library=? AND object=?",
                arguments: TagRows.objectKey(object)) else { throw TaskPersistenceError.corruptRecord }
            let value = try CollectionSnapshotCoding.header(from: row["payload"])
            return value.deleted ? nil : (value.reference, value.title)
        }
    }

    func qualifiedSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef,
                            location: ContentSearchLocation, in db: Database) throws -> (ContentSearchHit, SearchObjectValue) {
        guard snapshot.status != .cancelled else { throw ContentSearchError.cancelled }
        guard let hit = snapshot.hit(for: object) else { throw ContentSearchError.unknownHit }
        guard hit.locations.contains(location) else { throw ContentSearchError.invalidLocation }
        let predicate = try snapshot.query.hasFilters ? SearchPredicate(snapshot.query, in: db, scope: scope) : nil
        if predicate != nil, snapshot.readStamp != (try listReadStamp(in: db)) { throw ContentSearchError.staleHit }
        return (hit, try qualifiedSearchValue(hit, query: snapshot.query, predicate: predicate, in: db))
    }

    func validatePipelineSearchHit(_ hit: ContentSearchHit, query: ContentSearchQuery, in db: Database) throws {
        let predicate = try SearchPredicate(query, in: db, scope: scope)
        _ = try qualifiedSearchValue(hit, query: query, predicate: predicate, in: db)
    }

    private func qualifiedSearchValue(_ hit: ContentSearchHit, query: ContentSearchQuery,
                                      predicate: SearchPredicate?, in db: Database) throws -> SearchObjectValue {
        let object = hit.object.object
        guard try predicate?.contains(object, in: db) != false else { throw ContentSearchError.staleHit }
        guard let value = try searchObject(object, in: db), value.revision == hit.object, value.kind == hit.kind,
              RecordMetadata.literalTitleEqual(value.title, hit.title), value.document?.version == hit.documentVersion,
              value.resource?.content.reference == hit.resourceVersion else {
            throw ContentSearchError.staleHit
        }
        if query.hasFilters,
           try searchHit(value, query: query, cancellation: .init()) != hit { throw ContentSearchError.staleHit }
        if let bookmark = value.bookmark, !query.hasFilters,
           try bookmarkHit(bookmark, offline: value.offline, query: query, cancellation: .init()) != hit {
            throw ContentSearchError.staleHit
        }
        return value
    }

    func openedSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef,
                         location: ContentSearchLocation, bytes: ResourceByteStore, in db: Database) throws -> ContentSearchOpened {
        let (hit, value) = try qualifiedSearchHit(snapshot, object: object, location: location, in: db)
        if let resource = value.resource {
            return try .init(hit: hit, location: nil,
                resource: .init(snapshot: resource, content: resource.content, bytes: bytes.read(resource.content)))
        }
        if let bookmark = value.bookmark {
            if case .body(let body) = location {
                guard let offline = value.offline, offline.document.contains(body) else { throw ContentSearchError.staleHit }
                let projection = ObjectDocumentSnapshot(owner: offline.document.owner, title: bookmark.title, document: offline.document)
                return .init(hit: hit, location: .init(object: projection, location: body), bookmark: bookmark, bookmarkOffline: offline)
            }
            return .init(hit: hit, location: nil, bookmark: bookmark)
        }
        guard let document = value.document else {
            guard location == .title || location == .object, value.kind == .task || value.kind == .collection || value.kind == .tag else {
                throw ContentSearchError.staleHit
            }
            return .init(hit: hit, location: nil)
        }
        let position: BodyLocation.Position
        switch location {
        case .title, .object: position = .object
        case .notes, .url: throw ContentSearchError.invalidLocation
        case .body(let body):
            guard body.owner == object, document.contains(body) else { throw ContentSearchError.staleHit }
            position = body.position
        }
        let projection = ObjectDocumentSnapshot(owner: document.owner, title: value.title, document: document)
        return .init(hit: hit, location: .init(object: projection, location: .init(owner: object, position: position)))
    }

    func searchObject(_ reference: ObjectRef, lane: StoredContentSearchLane = .active, in db: Database) throws -> SearchObjectValue? {
        let recycled = lane == .recycled
        switch try objectKind(reference, in: db) {
        case "task":
            guard let value = try definition(reference, in: db), value.isRecycled == recycled else { throw ContentSearchError.staleHit }
            return try .init(revision: value.reference, kind: .task, title: value.title,
                             document: document(.init(object: reference, kind: .taskDescription), in: db))
        case "record":
            guard let metadata = try recordMetadata(reference, in: db), metadata.isRecycled == recycled else {
                throw ContentSearchError.staleHit
            }
            return try .init(revision: metadata.reference, kind: .record, title: metadata.title,
                document: document(.init(object: reference, kind: .record), in: db))
        case "resource":
            guard let value = try resource(reference, in: db), value.metadata.isRecycled == recycled else { throw ContentSearchError.staleHit }
            return .init(revision: value.metadata.reference, kind: .resource, title: value.metadata.name, document: nil, resource: value)
        case "collection":
            guard let value = try CollectionStoreValidation.read(reference, in: db, scope: scope), value.isDeleted == recycled else {
                throw ContentSearchError.staleHit
            }
            return .init(revision: value.reference, kind: .collection, title: value.title, document: nil)
        case "bookmark":
            guard let value = try BookmarkStoreRows.read(reference, in: db, scope: scope), value.isRecycled == recycled else {
                throw ContentSearchError.staleHit
            }
            let offline = try BookmarkOfflineRows.latest(reference, in: db)
            return .init(revision: value.reference, kind: .bookmark, title: value.title, document: offline?.document, bookmark: value, offline: offline)
        case "tag":
            let row = try Row.fetchOne(db, sql: "SELECT * FROM tags WHERE library=? AND object=?", arguments: TagRows.objectKey(reference))
            guard let row else { throw TaskPersistenceError.corruptRecord }
            let tag = try TagRows.tag(row, scope: scope)
            guard tag.isRecycled == recycled else { throw ContentSearchError.staleHit }
            return .init(revision: tag.reference, kind: .tag, title: tag.name, document: nil)
        case nil: return nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    func searchHit(_ value: SearchObjectValue, query: ContentSearchQuery, cancellation: ContentSearchCancellation) throws -> ContentSearchHit? {
        if !query.hasText {
            try cancellation.check()
            guard query.hasFilters else { return nil }
            return .init(object: value.revision, kind: value.kind, title: value.title, documentVersion: value.document?.version,
                locations: [.object], preview: "", resourceVersion: value.resource?.content.reference)
        }
        if let resource = value.resource { return resourceHit(resource, query: query) }
        if let bookmark = value.bookmark {
            return try bookmarkHit(bookmark, offline: value.offline, query: query, cancellation: cancellation)
        }
        return try ContentSearchMatching.hit(object: value.revision, kind: value.kind, title: value.title,
            document: value.document, query: query, cancellation: cancellation)
    }

    private func resourceHit(_ value: ResourceSnapshot, query: ContentSearchQuery) -> ContentSearchHit? {
        var locations: [ContentSearchLocation] = []
        if ContentSearchMatching.contains(value.metadata.name, query: query) { locations.append(.title) }
        if ContentSearchMatching.contains(value.metadata.notes, query: query) { locations.append(.notes) }
        guard !locations.isEmpty else { return nil }
        let preview = locations.first == .title ? value.metadata.name : value.metadata.notes
        return .init(object: value.metadata.reference, kind: .resource, title: value.metadata.name, documentVersion: nil,
            locations: locations, preview: String(preview.prefix(160)), resourceVersion: value.content.reference)
    }

    private func bookmarkHit(_ value: BookmarkSnapshot, offline: BookmarkOfflineSnapshot?, query: ContentSearchQuery,
                             cancellation: ContentSearchCancellation) throws -> ContentSearchHit? {
        var locations: [ContentSearchLocation] = []
        if let title = value.title, ContentSearchMatching.contains(title, query: query) { locations.append(.title) }
        if ContentSearchMatching.contains(value.url, query: query) { locations.append(.url) }
        if ContentSearchMatching.contains(value.notes, query: query) { locations.append(.notes) }
        let body = try ContentSearchMatching.hit(object: value.reference, kind: .bookmark, title: nil, document: offline?.document,
            query: query, cancellation: cancellation)
        locations += body?.locations ?? []
        guard !locations.isEmpty else { return nil }
        let preview = body?.preview ?? String(value.displayTitle.prefix(160))
        return .init(object: value.reference, kind: .bookmark, title: value.title, documentVersion: offline?.version,
            locations: locations, preview: preview)
    }

    private func searchReference(_ row: Row) throws -> ObjectRef {
        let object = try ObjectID(validating: row["object"])
        guard row["library"] as String == scope.library.rawValue.uuidString, row["object"] as String == object.rawValue.uuidString else {
            throw TaskPersistenceError.corruptRecord
        }
        return .init(library: scope.library, object: object)
    }
}
