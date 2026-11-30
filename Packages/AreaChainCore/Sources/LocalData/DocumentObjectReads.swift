import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func objectDocument(_ reference: ObjectRef, in db: Database) throws -> ObjectDocumentSnapshot? {
        switch try objectKind(reference, in: db) {
        case "task":
            guard let task = try definition(reference, in: db), !task.isRecycled else { return nil }
            guard let document = try document(.init(object: reference, kind: .taskDescription), in: db) else {
                throw TaskAggregateError.incompleteAggregate
            }
            return .init(owner: document.owner, title: task.title, document: document)
        case "record":
            guard let record = try activeRecordAggregate(reference, in: db) else { return nil }
            return .init(owner: record.document.owner, title: record.metadata.title, document: record.document)
        case nil, "resource", "collection", "bookmark", "tag": return nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    func contentObject(_ reference: ContentReference, position: BodyLocation.Position, bytes: ResourceByteStore,
                       in db: Database) throws -> ContentObjectRead {
        switch try objectKind(reference.object, in: db) {
        case "resource":
            guard position == .object else { throw DocumentObjectReadError.missingLocation }
            return .resource(try resourceRead(reference, bytes: bytes, in: db))
        case "bookmark":
            guard let value = try BookmarkStoreRows.read(reference.object, in: db, scope: scope), !value.isRecycled else {
                throw DocumentObjectReadError.missingObject
            }
            if case .fixed(let version) = reference {
                guard let archived = try BookmarkOfflineRows.version(version, in: db) else { throw DocumentObjectReadError.versionUnavailable }
                guard archived.document.contains(.init(owner: version.object, position: position)) else { throw DocumentObjectReadError.missingLocation }
                return .bookmarkOffline(archived)
            }
            guard position == .object else { throw DocumentObjectReadError.missingLocation }
            return .bookmark(value)
        default: return .document(try locatedDocument(reference, position: position, in: db))
        }
    }

    func locatedDocument(_ target: ContentReference, position: BodyLocation.Position, in db: Database) throws -> LocatedDocumentSnapshot {
        try validate(target.object)
        guard let current = try objectDocument(target.object, in: db) else { throw DocumentObjectReadError.missingObject }
        let object: ObjectDocumentSnapshot
        if case .fixed(let version) = target {
            guard let document = try ContentRevisionHistory.document(version, owner: current.owner, in: db) else {
                throw DocumentObjectReadError.versionUnavailable
            }
            object = .init(owner: current.owner, title: current.title, document: document)
        } else { object = current }
        let location = BodyLocation(owner: target.object, position: position)
        guard object.document.contains(location) else { throw DocumentObjectReadError.missingLocation }
        return .init(object: object, location: location)
    }

    func currentBacklinks(to reference: ObjectRef, in db: Database) throws -> [RelationRef] {
        if try recordIsRecycled(reference, in: db) || taskIsRecycled(reference, in: db) { throw DocumentObjectReadError.missingObject }
        if try objectKind(reference, in: db) == "resource", try activeResource(reference, in: db) == nil { throw DocumentObjectReadError.missingObject }
        var result: [RelationRef] = []
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT d.payload FROM documents d LEFT JOIN records r ON r.library=d.library AND r.object=d.object
            LEFT JOIN tasks t ON t.library=d.library AND t.object=d.object
            WHERE d.library=? AND (d.kind!='record' OR r.recycled=0)
              AND (d.kind!='taskDescription' OR t.recycled=0) ORDER BY d.object
            """, arguments: [scope.library.rawValue.uuidString])
        while let row = try cursor.next() {
            let document = try TaskSnapshotCoding.document(from: row["payload"])
            result += document.relations.filter { $0.target.object == reference }
        }
        return result
    }
}
