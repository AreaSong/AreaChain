import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    public func createTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws {
        try validate(definition.reference.object)
        try validate(occurrence.reference.task)
        guard occurrence.reference.task == definition.reference.object, occurrence.definitionRevision == definition.reference,
              occurrence.allowsSkipping == definition.allowsSkipping, occurrence.state == .pending, occurrence.facts.isEmpty,
              definition.availability == .active else { throw TaskPersistenceError.invalidOccurrence }
        _ = try TaskOccurrence(restoring: occurrence.snapshot)
        do {
            try queue.write { db in
                try TaskStoreSchema.validateRelations(db, scope: scope)
                try db.execute(sql: "INSERT INTO objects(library, object, kind) VALUES (?, ?, 'task')",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString])
                try db.execute(sql: "INSERT INTO tasks(library, object, revision, payload) VALUES (?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, definition.reference.object.object.rawValue.uuidString,
                                definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
                try db.execute(sql: "INSERT INTO occurrences(library, task, occurrence, revision, payload) VALUES (?, ?, ?, ?, ?)",
                    arguments: [scope.library.rawValue.uuidString, occurrence.reference.task.object.rawValue.uuidString,
                                occurrence.reference.occurrence.rawValue.uuidString, occurrence.revision.rawValue.uuidString,
                                TaskSnapshotCoding.encode(occurrence)])
                try TaskStoreSchema.validateRelations(db, scope: scope)
            }
        } catch { throw Self.mapped(error) }
    }

    public func updateDefinition(_ replacement: TaskDefinition, expectedRevision: ObjectRevision) throws {
        try validate(replacement.reference.object)
        guard replacement.reference.revision != expectedRevision else { throw DomainValidation.unchangedRevision }
        do {
            try queue.write { db in
                try TaskStoreSchema.validateRelations(db, scope: scope)
                let reference = replacement.reference.object
                guard let current = try definition(reference, in: db) else { throw TaskPersistenceError.missingObject }
                guard current.reference.revision == expectedRevision else { throw TaskPersistenceError.staleRevision }
                try db.execute(sql: "UPDATE tasks SET revision = ?, payload = ? WHERE library = ? AND object = ? AND revision = ?",
                    arguments: [replacement.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(replacement),
                                scope.library.rawValue.uuidString, reference.object.rawValue.uuidString, expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                try TaskStoreSchema.validateRelations(db, scope: scope)
            }
        } catch { throw Self.mapped(error) }
    }

    public func applyOccurrence(_ reference: OccurrenceRef, command: OccurrenceCommand,
                                context: OccurrenceEditContext, fact: OccurrenceFactInput) throws -> OccurrenceMutation {
        try validate(reference.task)
        do {
            return try queue.write { db in
                try TaskStoreSchema.validateRelations(db, scope: scope)
                guard let current = try occurrence(reference, in: db) else { throw TaskPersistenceError.missingObject }
                guard current.revision == context.expectedRevision else { throw TaskPersistenceError.staleRevision }
                let result = try current.applying(command, context: context, fact: fact)
                guard case .changed(let changed) = result else { return result }
                try db.execute(sql: """
                    UPDATE occurrences SET revision = ?, payload = ?
                    WHERE library = ? AND task = ? AND occurrence = ? AND revision = ?
                    """, arguments: [changed.revision.rawValue.uuidString, TaskSnapshotCoding.encode(changed),
                        reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                        reference.occurrence.rawValue.uuidString, context.expectedRevision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                try TaskStoreSchema.validateRelations(db, scope: scope)
                return result
            }
        } catch { throw Self.mapped(error) }
    }
}
