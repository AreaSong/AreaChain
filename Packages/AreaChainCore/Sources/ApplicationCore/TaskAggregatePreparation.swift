import CoreContracts
import Domain

package struct PreparedLocalTaskChange: Equatable, Sendable {
    package let snapshot: TaskAggregateSnapshot
    package let changed: Bool
}

/// 提交与落盘结果校验使用同一领域规则；不执行 IO 或建立访问能力。
package enum TaskAggregatePreparation {
    package static func apply(_ mutation: LocalTaskMutation, current: TaskAggregateSnapshot?) throws -> PreparedLocalTaskChange {
        switch mutation {
        case .create(let value):
            guard current == nil else { throw TaskPersistenceError.duplicateIdentity }
            guard value.definition.kind == .oneTime, value.definition.availability == .active, value.occurrence.state == .pending,
                  value.occurrence.facts.isEmpty, value.occurrence.definitionRevision == value.definition.reference,
                  value.occurrence.allowsSkipping == value.definition.allowsSkipping else { throw TaskAggregateError.invalidAggregate }
            _ = try TaskOccurrence(restoring: value.occurrence.snapshot)
            return .init(snapshot: value, changed: true)
        case .edit(let edit):
            let current = try required(current, reference: edit.reference)
            return try editing(title: edit.title, expected: edit.expectedDefinition, proposed: edit.newDefinition, current: current) {
                guard edit.documentContext.owner == current.document.owner else { throw TaskAggregateError.invalidAggregate }
                return try current.document.applying(edit.documentEdits, context: edit.documentContext)
            }
        case .descriptionHistory(let edit):
            let current = try required(current, reference: edit.reference)
            return try editing(title: edit.title, expected: edit.expectedDefinition, proposed: edit.newDefinition, current: current) {
                try current.document.restoringHistory(from: edit.document.source, context: edit.document.context)
            }
        case .priority(let edit), .priorityHistory(let edit):
            let current = try required(current, reference: edit.reference)
            let prior = current.definition
            guard prior.reference.revision == edit.expectedDefinition else { throw DomainValidation.staleRevision }
            let replacement = try TaskDefinitionPreparation.replaceFields(prior, title: nil, priority: edit.priority,
                revision: edit.newDefinition)
            return .init(snapshot: try .init(definition: replacement, occurrence: current.occurrence, document: current.document),
                changed: replacement.reference != prior.reference)
        case .state(let edit):
            let current = try required(current, reference: edit.reference)
            guard edit.command != .historyRestore else { throw TaskAggregateError.invalidAggregate }
            if let recurrence = edit.recurrenceTarget {
                guard edit.command != .reopen, edit.completionTarget == nil, recurrence.reference == edit.reference,
                      current.occurrence.recurrence?.origin == recurrence.slot,
                      current.occurrence.recurrence?.application == recurrence.application, current.occurrence.state == .pending,
                      !current.occurrence.isProtectedFromRecurrenceChanges else {
                    throw TaskRecurrenceValidation.invalidSlot
                }
            }
            if let target = edit.completionTarget {
                guard edit.command == .complete else { throw TaskAggregateError.invalidAggregate }
                guard current.definition.reference.revision == target.definition, current.document.revision == target.document else {
                    throw DomainValidation.staleRevision
                }
            }
            let result = try current.occurrence.applying(edit.command, context: edit.context, fact: edit.fact)
            return try changingOccurrence(result, current: current)
        case .reminders(let edit), .remindersHistory(let edit):
            let current = try required(current, reference: edit.reference)
            if let selection = edit.recurrenceTarget {
                guard case .reminders = mutation, selection.reference == edit.reference, !edit.reminders.isEmpty,
                      current.occurrence.recurrence?.origin == selection.slot,
                      current.occurrence.recurrence?.application == selection.application,
                      current.occurrence.state == .pending, !current.occurrence.isProtectedFromRecurrenceChanges else {
                    throw TaskRecurrenceValidation.invalidSlot
                }
            }
            return try changingOccurrence(current.occurrence.updatingReminders(edit.reminders, context: edit.context), current: current)
        case .scheduleHistory(let edit):
            let current = try required(current, reference: edit.reference)
            return try changingOccurrence(current.occurrence.restoringSchedule(edit.schedule, context: edit.context), current: current)
        case .timing(let edit):
            let current = try required(current, reference: edit.reference)
            if let selection = edit.recurrenceTarget {
                guard selection.reference == edit.reference, current.occurrence.recurrence?.origin == selection.slot,
                      current.occurrence.recurrence?.application == selection.application,
                      !current.occurrence.isProtectedFromRecurrenceChanges else { throw TaskRecurrenceValidation.invalidSlot }
            }
            if edit.fixesRecurrence {
                guard edit.recurrenceTarget != nil, edit.patch == OccurrenceTimingPatch() else { throw TaskRecurrenceValidation.invalidSlot }
                return try changingOccurrence(current.occurrence.fixingRecurrence(context: edit.context), current: current)
            }
            if edit.recurrenceTarget != nil, edit.patch.applying(to: current.occurrence.timing) == current.occurrence.timing {
                throw TaskRecurrenceValidation.invalidSlot
            }
            return try changingOccurrence(current.occurrence.updatingTiming(edit.patch, context: edit.context), current: current)
        case .stateHistory(let edit):
            let current = try required(current, reference: edit.reference)
            return try changingOccurrence(current.occurrence.restoringHistory(edit.restoration, context: edit.context, at: edit.time), current: current)
        }
    }

    private static func changingOccurrence(_ result: OccurrenceMutation, current: TaskAggregateSnapshot) throws -> PreparedLocalTaskChange {
        let snapshot = try TaskAggregateSnapshot(definition: current.definition, occurrence: result.occurrence, document: current.document)
        if case .changed = result { return .init(snapshot: snapshot, changed: true) }
        return .init(snapshot: snapshot, changed: false)
    }

    private static func required(_ current: TaskAggregateSnapshot?, reference: OccurrenceRef) throws -> TaskAggregateSnapshot {
        guard let current else { throw TaskPersistenceError.missingObject }
        guard current.occurrence.reference == reference else { throw TaskAggregateError.invalidAggregate }
        return current
    }

    private static func editing(title: String, expected: ObjectRevision, proposed: ObjectRevision, current: TaskAggregateSnapshot,
                                document: () throws -> DocumentMutation) throws -> PreparedLocalTaskChange {
        guard current.definition.reference.revision == expected else { throw DomainValidation.staleRevision }
        let definition = try TaskDefinitionPreparation.replaceFields(current.definition, title: title, priority: nil, revision: proposed)
        let document = try document()
        let snapshot = try TaskAggregateSnapshot(definition: definition, occurrence: current.occurrence, document: document.document)
        if case .changed = document { return .init(snapshot: snapshot, changed: true) }
        return .init(snapshot: snapshot, changed: definition.reference != current.definition.reference)
    }
}

extension LocalTaskMutation {
    package var recurrenceSelection: TaskRecurrenceSelection? {
        switch self {
        case .state(let edit): edit.recurrenceTarget
        case .timing(let edit): edit.recurrenceTarget
        case .reminders(let edit), .remindersHistory(let edit): edit.recurrenceTarget
        default: nil
        }
    }

    public var target: OccurrenceRef {
        switch self {
        case .create(let value): value.occurrence.reference
        case .edit(let value): value.reference
        case .state(let value): value.reference
        case .timing(let value): value.reference
        case .scheduleHistory(let value): value.reference
        case .reminders(let value), .remindersHistory(let value): value.reference
        case .stateHistory(let value): value.reference
        case .descriptionHistory(let value): value.reference
        case .priority(let value), .priorityHistory(let value): value.reference
        }
    }
}
