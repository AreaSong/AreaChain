import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    public func readDefinition(_ reference: ObjectRef) throws -> TaskDefinition? {
        try validate(reference)
        do { return try queue.read { try definition(reference, in: $0) } }
        catch { throw Self.mapped(error) }
    }

    public func readOccurrence(_ reference: OccurrenceRef) throws -> TaskOccurrence? {
        try validate(reference.task)
        do { return try queue.read { try occurrence(reference, in: $0) } }
        catch { throw Self.mapped(error) }
    }

    func definition(_ reference: ObjectRef, in db: Database) throws -> TaskDefinition? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        let arguments: StatementArguments = [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString]
        guard let row = try Row.fetchOne(db, sql: "SELECT revision, payload FROM tasks WHERE library = ? AND object = ?",
            arguments: arguments) else {
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM occurrences WHERE library = ? AND task = ? LIMIT 1", arguments: arguments) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            return nil
        }
        do {
            let value = try StoreCoding.decode(StoredDefinition.self, from: row["payload"]).value()
            guard value.reference.object == reference, value.reference.revision.rawValue.uuidString == row["revision"] else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    func occurrence(_ reference: OccurrenceRef, in db: Database) throws -> TaskOccurrence? {
        try TaskStoreSchema.validateScope(db, scope: scope)
        guard let row = try Row.fetchOne(db, sql: """
            SELECT revision, payload FROM occurrences WHERE library = ? AND task = ? AND occurrence = ?
            """, arguments: keys(reference)) else { return nil }
        guard try definition(reference.task, in: db) != nil else { throw TaskPersistenceError.corruptRecord }
        do {
            let value = try StoreCoding.decode(StoredOccurrence.self, from: row["payload"]).value()
            guard value.reference == reference, value.revision.rawValue.uuidString == row["revision"] else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    func keys(_ reference: OccurrenceRef) -> StatementArguments {
        [reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString]
    }
}
