import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func objectDocument(_ reference: ObjectRef, in db: Database) throws -> ObjectDocumentSnapshot? {
        switch try objectKind(reference, in: db) {
        case "task":
            guard let task = try definition(reference, in: db),
                  let document = try document(.init(object: reference, kind: .taskDescription), in: db) else {
                throw TaskAggregateError.incompleteAggregate
            }
            return .init(owner: document.owner, title: task.title, document: document)
        case "record":
            guard let record = try recordAggregate(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
            return .init(owner: record.document.owner, title: record.metadata.title, document: record.document)
        case nil, "resource", "collection": return nil
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    func locatedDocument(_ target: ContentReference, position: BodyLocation.Position, in db: Database) throws -> LocatedDocumentSnapshot {
        try validate(target.object)
        guard let object = try objectDocument(target.object, in: db) else { throw DocumentObjectReadError.missingObject }
        if case .fixed(let version) = target, version.contentRevision != object.document.revision {
            throw DocumentObjectReadError.versionUnavailable
        }
        let location = BodyLocation(owner: target.object, position: position)
        guard object.document.contains(location) else { throw DocumentObjectReadError.missingLocation }
        return .init(object: object, location: location)
    }

    func currentBacklinks(to reference: ObjectRef, in db: Database) throws -> [RelationRef] {
        var result: [RelationRef] = []
        let cursor = try Row.fetchCursor(db, sql: "SELECT payload FROM documents WHERE library=? ORDER BY object",
                                        arguments: [scope.library.rawValue.uuidString])
        while let row = try cursor.next() {
            let document = try TaskSnapshotCoding.document(from: row["payload"])
            result += document.relations.filter { $0.target.object == reference }
        }
        return result
    }
}
