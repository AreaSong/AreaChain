import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore {
    func nextPlanOccurrence(after: OccurrenceRef?, in db: Database) throws -> TaskOccurrence? {
        let task = after?.task.object.rawValue.uuidString ?? "", occurrence = after?.occurrence.rawValue.uuidString ?? ""
        guard let row = try Row.fetchOne(db, sql: """
            SELECT task,occurrence,revision,payload FROM occurrences
            WHERE library=? AND (task>? OR (task=? AND occurrence>?)) ORDER BY task,occurrence LIMIT 1
            """, arguments: [scope.library.rawValue.uuidString, task, task, occurrence]) else { return nil }
        return try TaskStoreRowValidation.occurrence(row, reference: occurrenceReference(row))
    }

    func planDefinition(for occurrence: TaskOccurrence, in db: Database) throws -> TaskDefinition? {
        guard let definition = try definition(occurrence.reference.task, in: db) else {
            throw TaskPersistenceError.corruptRecord
        }
        guard !definition.isRecycled,
              definition.kind != .repeating || occurrence.isProtectedFromRecurrenceChanges else { return nil }
        return definition
    }

    func planApplication(task: ObjectRef?, ordinal: Int?, continuing: Bool,
                         in db: Database) throws -> (ObjectRef, TaskRecurrenceApplication)? {
        let library = scope.library.rawValue.uuidString
        let row: Row?
        if let task, let ordinal, continuing {
            row = try Row.fetchOne(db, sql: TaskRecurrenceRows.applications + " WHERE a.library=? AND a.task=? AND a.ordinal=?",
                arguments: [library, task.object.rawValue.uuidString, ordinal])
            guard row != nil else { throw TaskPersistenceError.corruptRecord }
        } else {
            let object = task?.object.rawValue.uuidString ?? ""
            row = try Row.fetchOne(db, sql: TaskRecurrenceRows.applications + """
                 WHERE a.library=? AND (a.task>? OR (a.task=? AND a.ordinal>?)) ORDER BY a.task,a.ordinal LIMIT 1
                """, arguments: [library, object, object, ordinal ?? -1])
        }
        guard let row else { return nil }
        let object = try ObjectRef(library: scope.library, object: .init(validating: row["task"]))
        return (object, try TaskRecurrenceRows.application(row))
    }

    func planDefinition(for object: ObjectRef, in db: Database) throws -> TaskDefinition? {
        guard let value = try definition(object, in: db), value.kind == .repeating else { throw TaskPersistenceError.corruptRecord }
        return value.isRecycled ? nil : value
    }

    func plannedSelection(_ slot: DerivedTaskRecurrenceSlot, definition: TaskDefinition,
                          application: TaskRecurrenceApplication, in db: Database) throws -> TaskRecurrenceSelection? {
        let object = definition.reference.object
        if definition.lifecycle != nil, try wasRecycled(at: slot, rule: application.rule, task: object, in: db) { return nil }
        let occurrence = RecurrenceOccurrenceIdentity.reference(task: object, key: slot.key)
        let basis: TaskRecurrenceSelection.Basis
        if let existing = try self.occurrence(occurrence, in: db) {
            guard existing.recurrence?.origin.key == slot.key else { throw TaskPersistenceError.corruptRecord }
            if existing.isProtectedFromRecurrenceChanges { return nil }
            basis = .unprotected(existing.revision)
        } else { basis = .absent }
        return .init(reference: occurrence, slot: slot, basis: basis, application: application.ordinal,
            lifecycleRevision: definition.lifecycle?.revision)
    }
}
