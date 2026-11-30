import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 仅用于临时合成库；载荷含正文，不得作为普通日志或生产保护格式。
package enum TaskAggregateCoding {
    package static func encode(_ request: LocalTaskRequest) throws -> Data { try canonical(StoredLocalTaskRequest(request)) }
    package static func request(from data: Data) throws -> LocalTaskRequest {
        let value = try StoreCoding.decode(StoredLocalTaskRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    package static func encode(_ snapshot: TaskAggregateSnapshot) throws -> Data { try canonical(StoredTaskAggregate(snapshot)) }
    package static func snapshot(from data: Data) throws -> TaskAggregateSnapshot {
        let value = try StoreCoding.decode(StoredTaskAggregate.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredTaskAggregate: Codable {
    let definition: StoredDefinition
    let occurrence: StoredOccurrence
    let document: StoredDocument
    init(_ value: TaskAggregateSnapshot) {
        definition = StoredDefinition(value.definition); occurrence = StoredOccurrence(value.occurrence); document = StoredDocument(value.document)
    }
    func value() throws -> TaskAggregateSnapshot {
        try .init(definition: definition.value(), occurrence: occurrence.value(), document: document.value())
    }
}

private struct StoredLocalTaskRequest: Codable {
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let mutation: StoredTaskMutation
    let lifecycleRevision: String?
    init(_ value: LocalTaskRequest) {
        let encoded = StoredTaskMutation(value.mutation)
        format = encoded.requestFormat; library = value.reference.library.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString; request = value.reference.request.rawValue.uuidString
        mutation = encoded
        lifecycleRevision = value.lifecycleRevision?.rawValue.uuidString
    }
    func value() throws -> LocalTaskRequest {
        guard format == mutation.requestFormat else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)),
            invocation: .init(rawValue: StoreCoding.uuid(invocation)), request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value(),
            lifecycleRevision: lifecycleRevision.map { try .init(validating: $0) })
    }
}

private struct StoredOccurrenceReference: Codable {
    let library: String
    let task: String
    let occurrence: String
    init(_ value: OccurrenceRef) {
        library = value.task.library.rawValue.uuidString; task = value.task.object.rawValue.uuidString
        occurrence = value.occurrence.rawValue.uuidString
    }
    func value() throws -> OccurrenceRef {
        try .init(task: StoreCoding.object(library: library, object: task), occurrence: .init(rawValue: StoreCoding.uuid(occurrence)))
    }
}

private enum StoredTaskMutation: Codable {
    case create(StoredTaskAggregate), edit(StoredAggregateEdit), state(StoredAggregateState), timing(StoredAggregateTiming)
    case scheduleHistory(StoredScheduleHistory)
    case reminders(StoredTaskReminders), remindersHistory(StoredTaskReminders)
    case stateHistory(StoredAggregateHistory)
    case descriptionHistory(StoredDescriptionHistory)
    case priority(StoredTaskPriority), priorityHistory(StoredTaskPriority)
    var requestFormat: Int {
        switch self {
        case .scheduleHistory: return 8
        case .reminders(let edit), .remindersHistory(let edit): return edit.recurrenceTarget == nil ? 7 : 11
        case .priority, .priorityHistory: return 6
        case .create(let item) where item.definition.format == 2: return 6
        default: break
        }
        if case .descriptionHistory = self { return 5 }
        if case .stateHistory = self { return 4 }
        if case .timing(let edit) = self { return edit.isRecurrenceEdit ? 10 : 2 }
        if case .state(let edit) = self {
            if edit.recurrenceTarget != nil { return 9 }
            if edit.completionTarget != nil { return 3 }
        }
        return 1
    }
    init(_ value: LocalTaskMutation) {
        switch value {
        case .create(let item): self = .create(StoredTaskAggregate(item))
        case .edit(let item): self = .edit(StoredAggregateEdit(item))
        case .state(let item): self = .state(StoredAggregateState(item))
        case .timing(let edit): self = .timing(StoredAggregateTiming(edit))
        case .scheduleHistory(let edit): self = .scheduleHistory(.init(edit))
        case .reminders(let edit): self = .reminders(.init(edit))
        case .remindersHistory(let edit): self = .remindersHistory(.init(edit))
        case .stateHistory(let edit): self = .stateHistory(StoredAggregateHistory(edit))
        case .descriptionHistory(let edit): self = .descriptionHistory(StoredDescriptionHistory(edit))
        case .priority(let edit): self = .priority(.init(edit))
        case .priorityHistory(let edit): self = .priorityHistory(.init(edit))
        }
    }
    func value() throws -> LocalTaskMutation {
        switch self {
        case .create(let item): return try .create(item.value())
        case .edit(let item): return try .edit(item.value())
        case .state(let item): return try .state(item.value())
        case .timing(let edit): return try .timing(edit.value())
        case .scheduleHistory(let edit): return try .scheduleHistory(edit.value())
        case .reminders(let edit): return try .reminders(edit.value())
        case .remindersHistory(let edit): return try .remindersHistory(edit.value())
        case .stateHistory(let edit): return try .stateHistory(edit.value())
        case .descriptionHistory(let edit): return try .descriptionHistory(edit.value())
        case .priority(let edit): return try .priority(edit.value())
        case .priorityHistory(let edit): return try .priorityHistory(edit.value())
        }
    }
}

private struct StoredScheduleHistory: Codable {
    let target: StoredOccurrenceReference
    let expected: String
    let proposed: String
    let plan: StoredPlan
    let deadline: StoredDeadline?

    init(_ edit: TaskScheduleHistoryEdit) {
        target = .init(edit.reference)
        expected = edit.context.expectedRevision.rawValue.uuidString
        proposed = edit.context.newRevision.rawValue.uuidString
        plan = StoredPlan(edit.schedule.plan)
        deadline = edit.schedule.deadline.map(StoredDeadline.init)
    }

    func value() throws -> TaskScheduleHistoryEdit {
        try .init(reference: target.value(),
                  context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)),
                                 newRevision: .init(rawValue: StoreCoding.uuid(proposed))),
                  schedule: .init(plan: plan.value(), deadline: deadline?.value()))
    }
}

private struct StoredTaskReminders: Codable {
    let target: StoredOccurrenceReference
    let expected: String
    let proposed: String
    let reminders: [Double]
    let recurrenceTarget: StoredAggregateState.RecurrenceTarget?

    init(_ edit: TaskRemindersEdit) {
        target = .init(edit.reference)
        expected = edit.context.expectedRevision.rawValue.uuidString
        proposed = edit.context.newRevision.rawValue.uuidString
        reminders = edit.reminders.map { $0.value.timeIntervalSinceReferenceDate }
        recurrenceTarget = edit.recurrenceTarget.map(StoredAggregateState.RecurrenceTarget.init)
    }

    func value() throws -> TaskRemindersEdit {
        let reference = try target.value()
        return try .init(reference: reference,
                  context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)),
                                 newRevision: .init(rawValue: StoreCoding.uuid(proposed))),
                  reminders: reminders.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) },
                  recurrenceTarget: recurrenceTarget?.value(reference: reference))
    }
}

private struct StoredTaskPriority: Codable {
    let target: StoredOccurrenceReference
    let expected: String
    let proposed: String
    let priority: String

    init(_ edit: TaskPriorityEdit) {
        target = .init(edit.reference)
        expected = edit.expectedDefinition.rawValue.uuidString; proposed = edit.newDefinition.rawValue.uuidString
        priority = edit.priority.rawValue
    }

    func value() throws -> TaskPriorityEdit {
        guard let value = TaskPriority(rawValue: priority) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: target.value(), expectedDefinition: .init(rawValue: StoreCoding.uuid(expected)),
            newDefinition: .init(rawValue: StoreCoding.uuid(proposed)), priority: value)
    }
}

private struct StoredDescriptionHistory: Codable {
    let target: StoredOccurrenceReference
    let expected: String
    let proposed: String
    let title: String
    let document: StoredDocumentHistory

    init(_ edit: TaskDescriptionHistoryEdit) {
        target = .init(edit.reference); expected = edit.expectedDefinition.rawValue.uuidString
        proposed = edit.newDefinition.rawValue.uuidString; title = edit.title; document = .init(edit.document)
    }

    func value() throws -> TaskDescriptionHistoryEdit {
        try .init(reference: target.value(), expectedDefinition: .init(rawValue: StoreCoding.uuid(expected)),
            newDefinition: .init(rawValue: StoreCoding.uuid(proposed)), title: title, document: document.value())
    }
}

private struct StoredAggregateHistory: Codable {
    let target: StoredOccurrenceReference
    let expected: String
    let new: String
    let restoration: StoredOccurrenceHistory
    let time: Double

    init(_ edit: TaskAggregateHistoryEdit) {
        target = .init(edit.reference); expected = edit.context.expectedRevision.rawValue.uuidString
        new = edit.context.newRevision.rawValue.uuidString; restoration = .init(edit.restoration)
        time = edit.time.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> TaskAggregateHistoryEdit {
        try .init(reference: target.value(), context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)),
            newRevision: .init(rawValue: StoreCoding.uuid(new))), restoration: restoration.value(),
            time: Instant(Date(timeIntervalSinceReferenceDate: time)))
    }
}

/// 时间补丁有独立判别；未绑定搜索版本的状态载荷沿用 format 1。
private struct StoredAggregateTiming: Codable {
    private enum Field<Value: Codable>: Codable { case keep, set(Value), clear }
    private let target: StoredOccurrenceReference
    private let expected: String
    private let new: String
    private let plan: Field<StoredPlan>
    private let deadline: Field<StoredDeadline>
    private let recurrenceTarget: StoredAggregateState.RecurrenceTarget?
    private let fixesRecurrence: Bool?

    var isRecurrenceEdit: Bool { recurrenceTarget != nil || fixesRecurrence != nil }

    init(_ edit: TaskAggregateTimingEdit) {
        target = .init(edit.reference)
        expected = edit.context.expectedRevision.rawValue.uuidString
        new = edit.context.newRevision.rawValue.uuidString
        recurrenceTarget = edit.recurrenceTarget.map(StoredAggregateState.RecurrenceTarget.init)
        fixesRecurrence = edit.fixesRecurrence ? true : nil
        plan = switch edit.patch.plan {
        case .keep: .keep
        case .set(let interval): .set(StoredPlan(.interval(interval)))
        case .clear: .clear
        }
        deadline = switch edit.patch.deadline {
        case .keep: .keep
        case .set(let value): .set(StoredDeadline(value))
        case .clear: .clear
        }
    }

    func value() throws -> TaskAggregateTimingEdit {
        let newPlan: OccurrenceTimingPatch.Plan
        switch plan {
        case .keep: newPlan = .keep
        case .set(let value):
            guard case .interval(let interval) = try value.value() else { throw TaskPersistenceError.corruptRecord }
            newPlan = .set(interval)
        case .clear: newPlan = .clear
        }
        let newDeadline: OccurrenceTimingPatch.Deadline = switch deadline {
        case .keep: .keep
        case .set(let value): .set(try value.value())
        case .clear: .clear
        }
        let reference = try target.value()
        return try .init(reference: reference, patch: .init(plan: newPlan, deadline: newDeadline),
            context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(new))),
            recurrenceTarget: recurrenceTarget?.value(reference: reference), fixesRecurrence: fixesRecurrence ?? false)
    }
}

private struct StoredAggregateEdit: Codable {
    let target: StoredOccurrenceReference
    let title: String
    let expectedDefinition: String
    let newDefinition: String
    let ownerLibrary: String
    let ownerObject: String
    let ownerKind: String
    let expectedContent: String
    let newContent: String
    let edits: [StoredDocumentEdit]
    init(_ value: TaskAggregateEdit) {
        target = StoredOccurrenceReference(value.reference); title = value.title
        expectedDefinition = value.expectedDefinition.rawValue.uuidString; newDefinition = value.newDefinition.rawValue.uuidString
        ownerLibrary = value.documentContext.owner.object.library.rawValue.uuidString
        ownerObject = value.documentContext.owner.object.object.rawValue.uuidString
        ownerKind = value.documentContext.owner.kind == .taskDescription ? "taskDescription" : "record"
        expectedContent = value.documentContext.expectedRevision.rawValue.uuidString; newContent = value.documentContext.newRevision.rawValue.uuidString
        edits = value.documentEdits.map(StoredDocumentEdit.init)
    }
    func value() throws -> TaskAggregateEdit {
        guard ["taskDescription", "record"].contains(ownerKind) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: target.value(), title: title,
            expectedDefinition: .init(rawValue: StoreCoding.uuid(expectedDefinition)), newDefinition: .init(rawValue: StoreCoding.uuid(newDefinition)),
            documentContext: .init(owner: .init(object: StoreCoding.object(library: ownerLibrary, object: ownerObject),
                kind: ownerKind == "taskDescription" ? .taskDescription : .record),
                expectedRevision: .init(rawValue: StoreCoding.uuid(expectedContent)), newRevision: .init(rawValue: StoreCoding.uuid(newContent))),
            documentEdits: edits.map { try $0.value() })
    }
}

private struct StoredAggregateState: Codable {
    struct RecurrenceTarget: Codable {
        let slot: StoredRecurrenceSlot
        let unprotectedRevision: String?
        let application: Int
        let lifecycleRevision: String?

        init(_ value: TaskRecurrenceSelection) {
            slot = .init(value.slot)
            application = value.application
            lifecycleRevision = value.lifecycleRevision?.rawValue.uuidString
            if case .unprotected(let revision) = value.basis { unprotectedRevision = revision.rawValue.uuidString }
            else { unprotectedRevision = nil }
        }

        func value(reference: OccurrenceRef) throws -> TaskRecurrenceSelection {
            let basis = try unprotectedRevision.map { TaskRecurrenceSelection.Basis.unprotected(try .init(validating: $0)) } ?? .absent
            guard application >= 0 else { throw TaskPersistenceError.corruptRecord }
            return try .init(reference: reference, slot: slot.value(), basis: basis, application: application,
                lifecycleRevision: lifecycleRevision.map { try .init(validating: $0) })
        }
    }
    struct CompletionTarget: Codable {
        let definition: String
        let document: String

        init(_ value: TaskCompletionTargetRevision) {
            definition = value.definition.rawValue.uuidString; document = value.document.rawValue.uuidString
        }

        func value() throws -> TaskCompletionTargetRevision {
            try .init(definition: .init(rawValue: StoreCoding.uuid(definition)), document: .init(rawValue: StoreCoding.uuid(document)))
        }
    }

    let target: StoredOccurrenceReference
    let command: String
    let expected: String
    let new: String
    let occurred: Double?
    let recorded: Double
    let source: String
    let completionTarget: CompletionTarget?
    let recurrenceTarget: RecurrenceTarget?
    init(_ value: TaskAggregateStateEdit) {
        target = StoredOccurrenceReference(value.reference)
        switch value.command {
        case .complete: command = "complete"
        case .reopen: command = "reopen"
        case .start: command = "start"
        case .skip: command = "skip"
        case .cancel: command = "cancel"
        case .historyRestore: command = "historyRestore"
        }
        expected = value.context.expectedRevision.rawValue.uuidString; new = value.context.newRevision.rawValue.uuidString
        if case .known(let instant) = value.fact.occurredAt { occurred = instant.value.timeIntervalSinceReferenceDate } else { occurred = nil }
        recorded = value.fact.recordedAt.value.timeIntervalSinceReferenceDate; source = value.fact.source == .user ? "user" : "imported"
        completionTarget = value.completionTarget.map(CompletionTarget.init)
        recurrenceTarget = value.recurrenceTarget.map(RecurrenceTarget.init)
    }
    func value() throws -> TaskAggregateStateEdit {
        let action: OccurrenceCommand
        switch command {
        case "complete": action = .complete
        case "reopen": action = .reopen
        case "start": action = .start
        case "skip": action = .skip
        case "cancel": action = .cancel
        case "historyRestore": action = .historyRestore
        default: throw TaskPersistenceError.corruptRecord
        }
        guard ["user", "imported"].contains(source) else { throw TaskPersistenceError.corruptRecord }
        let reference = try target.value()
        return try .init(reference: reference, command: action,
            context: .init(expectedRevision: .init(rawValue: StoreCoding.uuid(expected)), newRevision: .init(rawValue: StoreCoding.uuid(new))),
            fact: .init(occurredAt: occurred.map { .known(try Instant(Date(timeIntervalSinceReferenceDate: $0))) } ?? .unknown,
                        recordedAt: Instant(Date(timeIntervalSinceReferenceDate: recorded)), source: source == "user" ? .user : .imported),
            completionTarget: completionTarget?.value(),
            recurrenceTarget: recurrenceTarget?.value(reference: reference))
    }
}
