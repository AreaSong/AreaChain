import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func document(_ owner: DocumentOwner, in db: Database) throws -> ContentDocument? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        try validateDocumentOwner(owner, in: db)
        guard let row = try Row.fetchOne(db, sql: "SELECT kind, revision, payload FROM documents WHERE library = ? AND object = ?",
            arguments: [owner.object.library.rawValue.uuidString, owner.object.object.rawValue.uuidString]) else {
            if owner.kind == .record, try objectKind(owner.object, in: db) != nil { throw TaskPersistenceError.corruptRecord }
            return nil
        }
        guard try objectKind(owner.object, in: db) == (owner.kind == .record ? "record" : "task") else {
            throw TaskPersistenceError.corruptRecord
        }
        do {
            let value = try TaskSnapshotCoding.document(from: row["payload"])
            guard value.owner == owner, value.revision.rawValue.uuidString == row["revision"],
                  row["kind"] as String == documentKind(owner) else { throw TaskPersistenceError.corruptRecord }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    func validateDocumentOwner(_ owner: DocumentOwner, in db: Database) throws {
        guard owner.kind != .bookmarkOffline else { throw DocumentPersistenceError.wrongOwnerKind }
        let expected = owner.kind == .record ? "record" : "task"
        if let kind = try objectKind(owner.object, in: db), kind != expected { throw DocumentPersistenceError.wrongOwnerKind }
        if owner.kind == .record, try objectKind(owner.object, in: db) != nil {
            guard try recordMetadata(owner.object, in: db) != nil else { throw TaskPersistenceError.corruptRecord }
        }
        if owner.kind == .taskDescription {
            guard try definition(owner.object, in: db) != nil else { throw DocumentPersistenceError.missingTask }
        }
    }

    func documentKind(_ owner: DocumentOwner) -> String { owner.kind.rawValue }
}
