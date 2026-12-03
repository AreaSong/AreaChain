import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum BusinessHistoryWrite {
    case collection(CollectionSnapshot, LocalCollectionRequest)
    case occurrence(TaskAggregateSnapshot, LocalTaskRequest)
    case taskReminders(TaskAggregateSnapshot, LocalTaskRequest)
    case taskSchedule(TaskAggregateSnapshot, LocalTaskRequest)
    case taskDescription(TaskAggregateSnapshot, LocalTaskRequest)
    case taskPriority(TaskAggregateSnapshot, LocalTaskRequest)
    case taskDefinition(TaskDefinitionContent, TaskDefinitionRequest)
    case recordContent(RecordAggregateSnapshot, LocalRecordRequest)
}

/// 由事实重建当前分支。每个对象的当前物理头只从依次核验过的写入推进。
struct BusinessHistoryProjection {
    private var events: [BusinessHistoryEvent] = []
    private var undo: [BusinessHistoryEvent] = []
    private var redo: [BusinessHistoryEvent] = []
    private var heads: [ObjectRef: CollectionSnapshot] = [:]
    private var collectionEdits: [Int64: CollectionRequestRecord] = [:]
    private var tasks = OccurrenceBusinessHistory()
    private var parentHistory = TaskParentBusinessHistory()
    private var editorial = DocumentBusinessHistory()

    var count: Int { events.count }
    var hasEmptyRedo: Bool { redo.isEmpty }
    var snapshot: BusinessHistorySnapshot {
        .init(events: Array(events.suffix(1000).reversed()), total: events.count, undo: available(.undo), redo: available(.redo))
    }

    func validateCollectionHeads(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT payload FROM collections WHERE library=?",
            arguments: [scope.library.rawValue.uuidString])
        var remaining = heads
        while let row = try rows.next() {
            try cancellation?.check()
            let value = try CollectionSnapshotCoding.snapshot(from: row["payload"])
            guard remaining.removeValue(forKey: value.reference.object) == value else { throw TaskPersistenceError.corruptRecord }
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }

    func validateOccurrences(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        try tasks.validate(db, scope: scope, cancellation: cancellation)
        try editorial.validateRecords(db, scope: scope, cancellation: cancellation)
        try editorial.validateDefinitions(db, scope: scope, cancellation: cancellation)

    }

    func appendable(_ command: BusinessHistoryCommand) throws -> BusinessHistoryWrite {
        guard case .ready(let candidate) = available(command.direction), candidate == command.candidate else {
            throw CollectionValidation.staleRevision
        }
        switch candidate.current {
        case .occurrence(let reference):
            guard command.newContentRevision == nil else { throw CollectionValidation.invalidMutation }
            return try tasks.prepare(command, target: reference, lineage: editorial.lineage)
        case .taskReminders(let reference):
            guard command.newContentRevision == nil else { throw CollectionValidation.invalidMutation }
            return try tasks.prepareReminders(command, target: reference)
        case .taskSchedule(let reference):
            guard command.newContentRevision == nil else { throw CollectionValidation.invalidMutation }
            return try tasks.prepareSchedule(command, target: reference)
        case .taskDescription(let occurrence, let target):
            guard let actual = tasks.head(occurrence.occurrence) else { throw TaskPersistenceError.staleRevision }
            return try editorial.prepareTask(command, occurrence: occurrence, target: target, actual: actual)
        case .taskPriority(let reference):
            guard let occurrence = editorial.priorityOccurrence(candidate.source), let actual = tasks.head(occurrence) else {
                throw TaskPersistenceError.staleRevision
            }
            return try editorial.preparePriority(command, target: reference, actual: actual)
        case .taskDefinition(let reference): return try editorial.prepareDefinition(command, target: reference)
        case .recordContent(let reference): return try editorial.prepareRecord(command, target: reference)
        case .collection: break
        }
        guard command.newContentRevision == nil else { throw CollectionValidation.invalidMutation }
        guard case .collection(let reference) = candidate.current,
              let original = collectionEdits[candidate.source], let baseline = original.baseline,
              let current = heads[reference.object], current.reference == reference else {
            throw CollectionValidation.staleRevision
        }
        let expected = command.direction == .undo ? original.output : baseline
        let target = command.direction == .undo ? baseline : original.output
        guard Self.sameContent(current, expected), command.newRevision != current.reference.revision else {
            throw CollectionValidation.staleRevision
        }
        let changed = try CollectionSnapshot(reference: .init(object: current.reference.object, revision: command.newRevision),
            title: target.title, createdAt: current.createdAt, modifiedAt: max(command.time, current.modifiedAt),
            protection: current.protection, isDeleted: current.isDeleted, contents: target.contents)
        return .collection(current, .init(reference: command.reference, mutation: .replace(changed, expectedRevision: current.reference.revision)))
    }

    func appendable(_ command: TaskGroupHistoryCommand) throws -> (before: [TaskAggregateSnapshot], after: [TaskAggregateSnapshot]) {
        guard case .readyTaskGroup(let candidate) = available(command.direction), candidate == command.candidate else {
            throw TaskPersistenceError.staleRevision
        }
        return try tasks.prepareGroup(command, lineage: editorial.lineage)
    }

    func requireTaskParentCandidate(_ command: TaskParentHistoryCommand) throws {
        guard case .readyTaskParent(let candidate) = available(command.direction), candidate == command.candidate,
              command.newGraphRevision != candidate.assignment.revision else { throw TaskPersistenceError.staleRevision }
    }

    func requireGroupOccurrences(_ record: TaskGroupRequestRecord) throws {
        try tasks.requireGroupOccurrences(record)
    }

    func requireTaskParentEndpoints(_ record: TaskParentRequestRecord) throws {
        guard tasks.isRelationshipEndpoint(record.request.child),
              record.request.parent.map(tasks.isRelationshipEndpoint) ?? true else { throw TaskPersistenceError.corruptRecord }
    }

    mutating func append(_ fact: BusinessEffectRecord, evidence: BusinessEffectEvidence?) throws {
        let event = fact.event(evidence)
        guard event.id == (events.last?.id ?? 0) + 1 else { throw TaskPersistenceError.corruptRecord }
        if case .taskParentHistory(let record)? = evidence {
            try requireTaskParentCandidate(record.command)
            try moveHistory(record.command.direction)
        } else if case .taskGroupHistory(let record)? = evidence {
            let expected = try appendable(record.command)
            guard try TaskGroupCoding.encodeBaselines(expected.before) == TaskGroupCoding.encodeBaselines(record.baseline),
                  try TaskGroupCoding.encodeBaselines(expected.after) == TaskGroupCoding.encodeBaselines(record.output) else {
                throw TaskPersistenceError.corruptRecord
            }
            try moveHistory(record.command.direction)
        } else if let command = fact.command {
            try validateControl(command, evidence: evidence)
            try moveHistory(command.direction)
        } else {
            if case .collection(let collection)? = evidence {
                guard collection.baseline == heads[collection.output.reference.object],
                      Self.isReversibleCollectionEdit(event.kind) == Self.isReversibleCollectionEdit(Self.collectionKind(collection))
                else { throw TaskPersistenceError.corruptRecord }
                if Self.isReversibleCollectionEdit(event.kind) { collectionEdits[event.id] = collection }
            }
            undo.append(event)
            redo.removeAll()
        }
        switch evidence {
        case .collection(let value): heads[value.output.reference.object] = value.output
        case .task(let value):
            try editorial.observe(fact, task: value)
            try tasks.observe(fact, task: value)
        case .taskGroup(let record): try tasks.observeGroup(fact, record: record)
        case .taskGroupHistory(let record): try tasks.observeGroupHistory(record)
        case .taskParent(let record):
            try requireTaskParentEndpoints(record)
            try parentHistory.observe(record, at: fact.id)
        case .taskParentHistory(let record): try parentHistory.observe(record)
        case .taskDefinition(let value):
            try editorial.observe(fact, definition: value)
            try tasks.updateSharedContent(from: value.baseline, to: value.output)
        case .taskLifecycle(let record):
            parentHistory.observeLifecycle(record.output.definition)
            try editorial.observeLifecycle(record)
            try tasks.updateSharedContent(from: record.baseline, to: record.output)
        case .recurringDefinition(let value):
            try editorial.observeCreation(value)
            tasks.observeGroupEndpoint(value)
        case .record(let value): try editorial.observe(fact, record: value)
        case .tag: break
        case nil:
            try tasks.observePrimitive(fact)
            editorial.observePrimitive(fact)
        }
        events.append(event)
    }

    private mutating func moveHistory(_ direction: BusinessHistoryDirection) throws {
        if direction == .undo, let original = undo.popLast() { redo.append(original) }
        else if direction == .redo, let original = redo.popLast() { undo.append(original) }
        else { throw TaskPersistenceError.corruptRecord }
    }

    private func validateControl(_ command: BusinessHistoryCommand, evidence: BusinessEffectEvidence?) throws {
        switch (try appendable(command), evidence) {
        case (.collection(let current, let expected), .collection(let value)):
            guard value.request == expected, value.baseline == current, Self.isReversibleCollectionEdit(Self.collectionKind(value)) else {
                throw TaskPersistenceError.corruptRecord
            }
        case (.occurrence(let current, let expected), .task(let value)),
             (.taskReminders(let current, let expected), .task(let value)),
             (.taskSchedule(let current, let expected), .task(let value)):
            guard value.request == expected, value.baseline == current else { throw TaskPersistenceError.corruptRecord }
        case (.taskDescription(let current, let expected), .task(let value)):
            guard value.request == expected, value.baseline == current, value.output.occurrence == current.occurrence else {
                throw TaskPersistenceError.corruptRecord
            }
        case (.taskPriority(let current, let expected), .task(let value)):
            guard value.request == expected, value.baseline == current, value.output.occurrence == current.occurrence,
                  value.output.document == current.document else { throw TaskPersistenceError.corruptRecord }
        case (.taskDefinition(let current, let expected), .taskDefinition(let value)):
            guard value.request == expected, value.baseline == current else { throw TaskPersistenceError.corruptRecord }
        case (.recordContent(let current, let expected), .record(let value)):
            guard value.request == expected, value.baseline == current else { throw TaskPersistenceError.corruptRecord }
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    static func collectionKind(_ record: CollectionRequestRecord) -> BusinessEffectKind {
        guard case .replace = record.request.mutation, let before = record.baseline, !before.isDeleted else { return .collection }
        let after = record.output
        if let query = before.query, let updated = after.query, query != updated { return .collectionQueryEdit }
        if sameFields(before, after), !before.title.utf8.elementsEqual(after.title.utf8) { return .collectionRename }
        return .collection
    }

    private static func isReversibleCollectionEdit(_ kind: BusinessEffectKind) -> Bool {
        kind == .collectionRename || kind == .collectionQueryEdit
    }

    private func available(_ direction: BusinessHistoryDirection) -> BusinessHistoryAvailability {
        guard let top = direction == .undo ? undo.last : redo.last else { return .empty }
        if top.kind == .taskGroup {
            guard let target = tasks.groupCandidate(head: events.last?.id ?? 0, source: top.id) else { return .blocked(top) }
            return .readyTaskGroup(target)
        }
        if top.kind == .taskParent {
            guard let target = parentHistory.candidate(for: top, head: events.last?.id ?? 0, direction: direction),
                  tasks.isRelationshipEndpoint(target.assignment.child),
                  target.assignment.parent.map(tasks.isRelationshipEndpoint) ?? true,
                  target.destination.map(tasks.isRelationshipEndpoint) ?? true else {
                return .blocked(top)
            }
            return .readyTaskParent(target)
        }
        let target: BusinessHistoryTarget
        if Self.isReversibleCollectionEdit(top.kind), let object = top.object, let current = heads[object] { target = .collection(current.reference) }
        else if top.kind == .taskState, let occurrence = top.occurrence, let current = tasks.current(occurrence) { target = .occurrence(current) }
        else if top.kind == .taskReminders, let occurrence = top.occurrence, let current = tasks.current(occurrence) {
            target = .taskReminders(current)
        } else if top.kind == .taskSchedule, let occurrence = top.occurrence, let current = tasks.current(occurrence) {
            target = .taskSchedule(current)
        } else if top.kind == .taskEdit, let occurrence = top.occurrence, let current = tasks.current(occurrence), let actual = tasks.head(occurrence) {
            target = .taskDescription(current, DocumentBusinessHistory.reference(actual))
        } else if top.kind == .taskPriority, let occurrence = editorial.priorityOccurrence(top.id), let actual = tasks.head(occurrence) {
            target = .taskPriority(actual.definition.reference)
        } else if top.kind == .taskDefinitionEdit, let object = top.object, let current = editorial.definition(object) {
            target = .taskDefinition(current)
        } else if top.kind == .recordEdit, let object = top.object, let current = editorial.record(object) { target = .recordContent(current) }
        else { return .blocked(top) }
        return .ready(.init(head: events.last?.id ?? 0, source: top.id, current: target))
    }

    private static func sameContent(_ left: CollectionSnapshot, _ right: CollectionSnapshot) -> Bool {
        sameFields(left, right) && left.title.utf8.elementsEqual(right.title.utf8)
    }

    private static func sameFields(_ left: CollectionSnapshot, _ right: CollectionSnapshot) -> Bool {
        left.reference.object == right.reference.object && left.createdAt == right.createdAt && left.contents == right.contents &&
            left.isDeleted == right.isDeleted && left.protection == right.protection
    }
}
