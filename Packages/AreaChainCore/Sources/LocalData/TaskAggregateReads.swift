import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    func aggregate(_ reference: OccurrenceRef, in db: Database) throws -> TaskAggregateSnapshot? {
        guard let occurrence = try occurrence(reference, in: db) else { return nil }
        guard let definition = try definition(reference.task, in: db),
              let document = try document(.init(object: reference.task, kind: .taskDescription), in: db) else {
            throw TaskAggregateError.incompleteAggregate
        }
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    func validateAggregateRead(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db)
        try TaskStoreSchema.validateExisting(db, scope: scope)
    }

    func occurrenceReference(_ row: Row) throws -> OccurrenceRef {
        guard let task = UUID(uuidString: row["task"]), let occurrence = UUID(uuidString: row["occurrence"]) else {
            throw TaskPersistenceError.corruptRecord
        }
        return .init(task: .init(library: scope.library, object: .init(rawValue: task)), occurrence: .init(rawValue: occurrence))
    }
}
