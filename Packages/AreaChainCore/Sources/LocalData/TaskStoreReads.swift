import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func definition(_ reference: ObjectRef, in db: Database) throws -> TaskDefinition? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        if let kind = try objectKind(reference, in: db), kind != "task" { throw DocumentPersistenceError.wrongOwnerKind }
        let arguments: StatementArguments = [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString]
        guard let row = try Row.fetchOne(db, sql: "SELECT revision, payload, recycled FROM tasks WHERE library = ? AND object = ?",
            arguments: arguments) else {
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM occurrences WHERE library = ? AND task = ? LIMIT 1", arguments: arguments) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            guard try objectKind(reference, in: db) == nil else { throw TaskPersistenceError.corruptRecord }
            return nil
        }
        guard try objectKind(reference, in: db) == "task" else { throw TaskPersistenceError.corruptRecord }
        return try TaskStoreRowValidation.definition(row, reference: reference)
    }

    func objectKind(_ reference: ObjectRef, in db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library = ? AND object = ?",
                            arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString])
    }

    func occurrence(_ reference: OccurrenceRef, in db: Database) throws -> TaskOccurrence? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        let parent = try definition(reference.task, in: db)
        guard let row = try Row.fetchOne(db, sql: """
            SELECT revision, payload FROM occurrences WHERE library = ? AND task = ? AND occurrence = ?
            """, arguments: keys(reference)) else { return nil }
        guard parent != nil else { throw TaskPersistenceError.corruptRecord }
        let value = try TaskStoreRowValidation.occurrence(row, reference: reference)
        try OccurrenceRestorationProof.require(value, in: db, scope: scope)
        return value
    }

    func keys(_ reference: OccurrenceRef) -> StatementArguments {
        [reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString]
    }
}

enum TaskStoreRowValidation {
    static func definition(_ row: Row, reference: ObjectRef) throws -> TaskDefinition {
        do {
            let value = try TaskSnapshotCoding.definition(from: row["payload"])
            guard value.reference.object == reference, value.reference.revision.rawValue.uuidString == row["revision"],
                  (row["recycled"] as Int?).map({ $0 == (value.isRecycled ? 1 : 0) }) ?? true else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func occurrence(_ row: Row, reference: OccurrenceRef) throws -> TaskOccurrence {
        do {
            let value = try TaskSnapshotCoding.occurrence(from: row["payload"], allowsHistory: true)
            guard value.reference == reference, value.revision.rawValue.uuidString == row["revision"] else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func validateCurrent(_ db: Database, scope: LibraryScope) throws {
        let tasks = try Row.fetchCursor(db, sql: "SELECT * FROM tasks")
        while let row = try tasks.next() {
            let reference = try taskReference(row, field: "object", scope: scope)
            _ = try definition(row, reference: reference)
        }
        let occurrences = try Row.fetchCursor(db, sql: "SELECT * FROM occurrences")
        while let row = try occurrences.next() {
            let task = try taskReference(row, field: "task", scope: scope)
            let key: String = row["occurrence"]
            guard let id = UUID(uuidString: key), id.uuidString == key else { throw TaskPersistenceError.corruptRecord }
            _ = try occurrence(row, reference: .init(task: task, occurrence: .init(rawValue: id)))
        }
    }

    private static func taskReference(_ row: Row, field: String, scope: LibraryScope) throws -> ObjectRef {
        let key: String = row[field]
        guard row["library"] as String == scope.library.rawValue.uuidString,
              let id = UUID(uuidString: key), id.uuidString == key else { throw TaskPersistenceError.corruptRecord }
        return .init(library: scope.library, object: .init(rawValue: id))
    }
}
