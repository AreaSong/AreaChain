import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore {
    /// 创建真正的初始修订并接回原执行提交。调用者负责在同一写事务完成状态、请求和历史。
    func materializeRecurrence(_ selected: TaskRecurrenceSelection, revision: ObjectRevision,
                               changingStateWith command: OccurrenceCommand? = nil, in db: Database) throws
        -> TaskAggregateSnapshot {
        let source = try validateRecurrenceSelection(selected, in: db)
        if let command, try command.resultingState(from: .pending, allowsSkipping: source.definition.allowsSkipping) == .pending {
            throw TaskRecurrenceValidation.invalidSlot
        }
        let initial = try TaskOccurrence(definition: source.definition, id: selected.reference.occurrence, revision: revision,
            slot: selected.slot, application: selected.application)
        if let previous = source.previous { try writePrimitiveOccurrence(initial, expected: previous.revision, in: db) }
        else { try insertTaskOccurrence(initial, in: db) }
        return try .init(definition: source.definition, occurrence: initial, document: source.document)
    }

    func validateRecurrenceSelection(_ selected: TaskRecurrenceSelection, in db: Database) throws
        -> (definition: TaskDefinition, document: ContentDocument, previous: TaskOccurrence?) {
        let ref = selected.reference, key = selected.slot.key
        try validate(ref.task)
        guard ref == RecurrenceOccurrenceIdentity.reference(task: ref.task, key: key),
              let application = try TaskRecurrenceRows.application(selected.application, task: ref.task, in: db),
              application.contains(key.coordinate), application.rule.track == key.track else { throw TaskPersistenceError.staleRevision }
        let rule = application.rule
        guard
              rule.revision == selected.slot.ruleRevision, try rule.slot(at: key.coordinate) == selected.slot,
              let definition = try definition(ref.task, in: db), definition.kind == .repeating, !definition.isRecycled,
              definition.lifecycle?.revision == selected.lifecycleRevision,
              let document = try document(.init(object: ref.task, kind: .taskDescription), in: db) else {
            throw TaskPersistenceError.staleRevision
        }
        if definition.lifecycle != nil, try wasRecycled(at: selected.slot, rule: rule, task: ref.task, in: db) {
            throw TaskPersistenceError.staleRevision
        }
        let existing = try occurrence(ref, in: db)
        switch (selected.basis, existing) {
        case (.unprotected(let expected), .some(let saved)):
            guard saved.recurrence?.origin.key == key else { throw TaskPersistenceError.corruptRecord }
            guard saved.revision == expected, !saved.isProtectedFromRecurrenceChanges else { throw TaskPersistenceError.staleRevision }
        case (.absent, nil): break
        default: throw TaskPersistenceError.staleRevision
        }
        return (definition, document, existing)
    }
}
