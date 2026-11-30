import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore: TaskRecurrencePersistencePort {
    public func checkTaskRecurrenceSelection(_ selection: TaskRecurrenceSelection) throws {
        try taskRecurrenceStore.check(selection)
    }

    public func createRecurringTask(_ request: TaskRecurrenceCreation) throws -> CommitOutcome<TaskRecurrenceDefinition> {
        try taskRecurrenceStore.create(request)
    }

    public func resolveRecurringTaskCreation(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceDefinition>? {
        try taskRecurrenceStore.resolveCreation(ref)
    }
}

struct TaskRecurrenceStore {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState

    func check(_ selection: TaskRecurrenceSelection) throws {
        try queue.read { db in
            try store.validateAggregateRead(db)
            _ = try store.validateRecurrenceSelection(selection, in: db)
        }
    }

    func create(_ request: TaskRecurrenceCreation) throws -> CommitOutcome<TaskRecurrenceDefinition> {
        let ref = request.reference
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        let input = try TaskRecurrenceCoding.encode(request)
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false
            var outcome: CommitOutcome<TaskRecurrenceDefinition>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    if let bound = try TaskRecurrenceRows.request(ref, in: db) {
                        if bound["input"] as Data == input {
                            outcome = try .alreadyCommitted(TaskRecurrenceRows.creation(bound, in: db, scope: store.scope))
                        } else { outcome = .rejected(.requestIdentityMismatch) }
                        return .rollback
                    }
                    guard try LocalRequestLedger.kind(ref, in: db) == nil else {
                        outcome = .rejected(.requestIdentityMismatch)
                        return .rollback
                    }
                    let object = request.input.definition.reference.object
                    guard request.input.definition.availability == .active,
                          try OCRStoreValidation.allowsCapture([ref], creating: [object], in: db, scope: store.scope),
                          try !TagRows.reservesObject(object, in: db),
                          try !LocalRequestLedger.clipboardRecordReserves(object, in: db),
                          try !FileImportBatchJournal.reserves(object, in: db),
                          try store.objectKind(object, in: db) == nil else {
                        outcome = .rejected(.expectedStateMismatch)
                        return .rollback
                    }
                    try store.insertTaskDefinition(request.input.definition, in: db)
                    try store.insertTaskDocument(request.input.document, in: db)
                    let commit = CommitID.fresh()
                    try TaskRecurrenceRows.insertCreation(request, payload: input, commit: commit, in: db)
                    try BusinessEffectLedger.recordRequest(ref, kind: .taskRecurrence, commit: commit, in: db)
                    try store.validateAggregateRead(db)
                    outcome = .committed(.init(request: ref, commit: commit, output: request.input))
                    attempted = true
                    return .commit
                }
                guard let outcome else { throw TaskPersistenceError.corruptRecord }
                return outcome
            } catch {
                if attempted || db.isInsideTransaction { return .indeterminate(ref) }
                if let rejection = store.aggregateRejection(error) { return .rejected(rejection) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    func resolveCreation(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceDefinition>? {
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            if let row = try TaskRecurrenceRows.request(ref, in: db) {
                return try .alreadyCommitted(TaskRecurrenceRows.creation(row, in: db, scope: store.scope))
            }
            return try LocalRequestLedger.kind(ref, in: db).map { _ in .rejected(.requestIdentityMismatch) }
        }
    }
}

extension TemporaryTaskStore {
    public func readRecurringTask(_ lookup: TaskTargetLookup) throws -> TaskRecurrenceHead {
        try taskRecurrenceStore.read(lookup)
    }

    public func changeRecurringTask(_ request: TaskRecurrenceChange) throws -> CommitOutcome<TaskRecurrenceHead> {
        try taskRecurrenceStore.change(request)
    }

    public func resolveRecurringTaskChange(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceHead>? {
        try taskRecurrenceStore.resolveChange(ref)
    }
}

extension TaskRecurrenceStore {
    func read(_ lookup: TaskTargetLookup) throws -> TaskRecurrenceHead {
        try queue.read { db in
            try store.validateAggregateRead(db)
            let object: ObjectRef?
            switch lookup {
            case .name(let name): object = try store.uniqueDefinition(named: name, in: db)?.reference.object
            case .definition(let ref): try store.validate(ref); object = ref
            case .occurrence: object = nil
            }
            guard let object, let definition = try store.definition(object, in: db), !definition.isRecycled,
                  let head = try TaskRecurrenceRows.head(object, in: db, scope: store.scope) else {
                throw TaskTargetLookupError.missingTarget
            }
            return .init(task: head.task, commit: head.commit, rule: head.rule, availability: head.availability, ordinal: head.ordinal,
                boundary: head.boundary, activeApplication: head.activeApplication, lifecycleRevision: definition.lifecycle?.revision)
        }
    }

    func change(_ request: TaskRecurrenceChange) throws -> CommitOutcome<TaskRecurrenceHead> {
        let ref = request.reference
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        let input = try TaskRecurrenceCoding.encode(request)
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false
            var outcome: CommitOutcome<TaskRecurrenceHead>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    if let stored = try TaskRecurrenceRows.request(ref, kind: .taskRecurrenceChange, in: db) {
                        outcome = stored["input"] as Data == input
                            ? try .alreadyCommitted(changeReceipt(stored)) : .rejected(.requestIdentityMismatch)
                        return .rollback
                    }
                    guard try LocalRequestLedger.kind(ref, in: db) == nil,
                          try OCRStoreValidation.allowsCapture([ref], creating: [], in: db, scope: store.scope) else {
                        outcome = .rejected(.requestIdentityMismatch)
                        return .rollback
                    }
                    let result = try applyChange(request, in: db)
                    try store.validateAggregateRead(db)
                    outcome = .committed(result)
                    attempted = true
                    return .commit
                }
                guard let outcome else { throw TaskPersistenceError.corruptRecord }
                return outcome
            } catch {
                if attempted || db.isInsideTransaction { return .indeterminate(ref) }
                if let rejection = store.aggregateRejection(error) { return .rejected(rejection) }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    private func applyChange(_ request: TaskRecurrenceChange, in db: Database) throws -> CommitReceipt<TaskRecurrenceHead> {
        guard let definition = try store.definition(request.task, in: db), !definition.isRecycled,
              definition.lifecycle?.revision == request.lifecycleRevision,
              let before = try TaskRecurrenceRows.head(request.task, in: db, scope: store.scope) else {
            throw TaskPersistenceError.missingObject
        }
        let after = try TaskRecurrenceChangePolicy.apply(request, to: before, commit: .fresh())
        if case .replace(let rule) = request.edit {
            let keys: StatementArguments = [request.task.library.rawValue.uuidString, request.task.object.rawValue.uuidString]
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM task_recurrence_rules WHERE library=? AND task=? AND revision=?",
                arguments: keys + [rule.revision.rawValue.uuidString]) == nil else { throw DomainValidation.staleRevision }
            if rule.track != before.rule.track {
                guard try Row.fetchOne(db, sql: "SELECT 1 FROM task_recurrence_rules WHERE library=? AND task=? AND track=?",
                    arguments: keys + [rule.track.rawValue.uuidString]) == nil else { throw DomainValidation.staleRevision }
            }
        }
        try TaskRecurrenceRows.insertChange(request, before: before, after: after, in: db)
        try BusinessEffectLedger.recordRequest(request.reference, kind: .taskRecurrenceChange, commit: after.commit, in: db)
        return .init(request: request.reference, commit: after.commit, output: after)
    }

    func resolveChange(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceHead>? {
        guard ref.library == store.scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try store.validateAggregateRead(db)
            if let row = try TaskRecurrenceRows.request(ref, kind: .taskRecurrenceChange, in: db) {
                return try .alreadyCommitted(changeReceipt(row))
            }
            return try LocalRequestLedger.kind(ref, in: db).map { _ in .rejected(.requestIdentityMismatch) }
        }
    }

    private func changeReceipt(_ row: Row) throws -> CommitReceipt<TaskRecurrenceHead> {
        let effect = try TaskRecurrenceRows.change(row, scope: store.scope)
        return .init(request: effect.command.reference, commit: effect.after.commit, output: effect.after)
    }
}
