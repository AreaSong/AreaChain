import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore {
    func validate(_ reference: ObjectRef) throws {
        guard scope.library == reference.library else { throw TaskPersistenceError.wrongLibrary }
    }
    func resource(_ reference: ObjectRef, in db: Database) throws -> ResourceSnapshot? {
        let kind = try objectKind(reference, in: db)
        if let kind, kind != "resource" { throw DocumentPersistenceError.wrongOwnerKind }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resources WHERE library=? AND object=?",
            arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString]) else {
            guard kind == nil else { throw TaskPersistenceError.corruptRecord }; return nil
        }
        let metadata = try ResourceStoreValidation.metadata(row, scope: scope)
        guard let version = try resourceVersion(.init(object: reference,
            contentRevision: .init(validating: row["current_revision"])), in: db) else { throw TaskPersistenceError.corruptRecord }
        return try .init(metadata: metadata, content: version)
    }
    func resourceWitness(_ reference: ObjectRef, in db: Database) throws -> ResourceLifecycleWitness {
        guard let value = try ResourceStoreValidation.currentMetadata(reference, in: db, scope: scope) else {
            throw DocumentObjectReadError.missingObject
        }
        guard !value.isRecycled else { throw ResourceValidation.unavailableLifecycle }
        return .init(value)
    }

    func activeResource(_ reference: ObjectRef, in db: Database) throws -> ResourceSnapshot? {
        guard let value = try resource(reference, in: db), !value.metadata.isRecycled else { return nil }
        return value
    }

    func resourceVersion(_ reference: ContentVersionRef, in db: Database) throws -> ResourceContentVersion? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
            arguments: [reference.object.library.rawValue.uuidString, reference.object.object.rawValue.uuidString,
                reference.contentRevision.rawValue.uuidString]) else { return nil }
        return try ResourceStoreValidation.version(row, scope: scope)
    }
    func resourceRead(_ reference: ContentReference, bytes: ResourceByteStore, in db: Database) throws -> ResourceRead {
        guard let snapshot = try activeResource(reference.object, in: db) else { throw DocumentObjectReadError.missingObject }
        return try resourceRead(snapshot, reference: reference, bytes: bytes, in: db)
    }

    func resourceRead(_ snapshot: ResourceSnapshot, reference: ContentReference, bytes: ResourceByteStore, in db: Database) throws -> ResourceRead {
        let content: ResourceContentVersion
        if case .fixed(let version) = reference {
            guard let value = try resourceVersion(version, in: db) else { throw ResourceValidation.versionUnavailable }
            content = value
        } else { content = snapshot.content }
        return try .init(snapshot: snapshot, content: content, bytes: bytes.read(content))
    }
    func resourceTarget(_ lookup: ResourceTargetLookup, recycled: Bool = false, in db: Database) throws -> ResourceSnapshot {
        switch lookup {
        case .reference(let reference):
            try validate(reference)
            guard let value = try resource(reference, in: db), value.metadata.isRecycled == recycled else { throw TaskTargetLookupError.missingTarget }
            return value
        case .name(let name):
            let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM resources WHERE library=? AND recycled=? ORDER BY object",
                arguments: [scope.library.rawValue.uuidString, recycled])
            var found: ObjectRef?
            while let row = try cursor.next() {
                let value = try ResourceStoreValidation.metadata(row, scope: scope)
                if value.name == name {
                    guard found == nil else { throw TaskTargetLookupError.ambiguousName }; found = value.reference.object
                }
            }
            guard let found, let value = try resource(found, in: db) else { throw TaskTargetLookupError.missingTarget }; return value
        }
    }
    func resourcePage(limit: Int, after: ObjectID?, recycled: Bool = false, in db: Database) throws -> ResourcePage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        let rows = try Row.fetchAll(db, sql: "SELECT object FROM resources WHERE library=? AND recycled=? AND object>? ORDER BY object LIMIT ?",
            arguments: [scope.library.rawValue.uuidString, recycled, after?.rawValue.uuidString ?? "", limit + 1])
        let items = try rows.prefix(limit).map { row -> ResourceSnapshot in
            let reference = try ObjectRef(library: scope.library, object: ObjectID(validating: row["object"]))
            guard let value = try resource(reference, in: db) else { throw TaskPersistenceError.corruptRecord }; return value
        }
        return .init(items: items, next: rows.count > limit ? items.last?.metadata.reference.object.object : nil)
    }
}
