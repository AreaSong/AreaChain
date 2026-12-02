import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只承接正式的一次性事项创建。既有事项或特殊来源仍做两次全审。
struct TaskCreationWriteAudit {
    private let witness: OrdinaryCommitWitness

    static func supports(_ request: LocalTaskRequest) -> Bool {
        guard case .create(let value) = request.mutation else { return false }
        return value.definition.kind == .oneTime && value.definition.availability == .active &&
            value.definition.lifecycle == nil && request.lifecycleRevision == nil && value.occurrence.recurrence == nil &&
            value.occurrence.state == .pending && value.occurrence.facts.isEmpty
    }

    static func candidate(_ request: LocalTaskRequest, before: WriteAuditStamp, store: TemporaryTaskStore,
                          in db: Database) throws -> Self? {
        let target = request.mutation.target.task
        guard try store.objectKind(target, in: db) == nil else { return nil }
        return try OrdinaryCommitWitness.candidate(request.reference, creating: [target], before: before, in: db, scope: store.scope)
            .map(Self.init(witness:))
    }

    func matchesChanges(after: WriteAuditStamp) -> Bool {
        witness.matchesChanges(10, after: after)
    }

    func verify(_ record: TaskRequestRecord, input: Data, in db: Database, scope: LibraryScope) throws {
        guard Self.supports(record.request), record.baseline == nil, let commit = record.commitID else {
            throw TaskPersistenceError.corruptRecord
        }
        let ref = record.request.reference, value = record.output
        try witness.verifyRequest(.init(reference: ref, kind: .task, commit: commit, input: input, baseline: nil,
            output: TaskAggregateCoding.encode(value)), in: db)
        try verifyTask(value, in: db)
        try OrdinaryCommitWitness.verifyDocument(value.document, metadata: value.definition.reference, in: db)
        guard let effect = try witness.verifyEffect(ref, commit: commit, in: db, scope: scope), effect.kind == .task else {
            throw TaskPersistenceError.corruptRecord
        }
        try BusinessEffectProofs.validateOrdinaryTaskEffect(effect, record: record)
    }

    private func verifyTask(_ value: TaskAggregateSnapshot, in db: Database) throws {
        let definition = value.definition, object = definition.reference.object, occurrence = value.occurrence
        let arguments: StatementArguments = [object.library.rawValue.uuidString, object.object.rawValue.uuidString]
        guard occurrence.definitionRevision == definition.reference, occurrence.allowsSkipping == definition.allowsSkipping,
              occurrence.state == .pending, occurrence.facts.isEmpty, occurrence.recurrence == nil,
              let task = try Row.fetchOne(db, sql: "SELECT * FROM tasks WHERE library=? AND object=?", arguments: arguments),
              task["kind"] as String == "task", task["recycled"] as Int == 0,
              try TaskStoreRowValidation.definition(task, reference: object) == definition else {
            throw TaskPersistenceError.corruptRecord
        }
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM occurrences WHERE library=? AND task=? LIMIT 2", arguments: arguments)
        guard rows.count == 1, let row = rows.first, row["occurrence"] as String == occurrence.reference.occurrence.rawValue.uuidString,
              try TaskStoreRowValidation.occurrence(row, reference: occurrence.reference) == occurrence else {
            throw TaskPersistenceError.corruptRecord
        }
        try OccurrenceRevisionHistory.requireRecorded(occurrence, in: db)
    }
}

extension TemporaryTaskStore {
    func applyTaskRequest(_ request: LocalTaskRequest, input: Data, in db: Database,
                          requiring selection: TaskListFilterSelection? = nil,
                          didVerify: (TaskRequestRecord) -> Void = { _ in }) throws -> CommitOutcome<TaskAggregateSnapshot> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .task {
            return .rejected(.requestIdentityMismatch)
        }
        if let stored = try TaskRequestRecord.read(request.reference, in: db, scope: scope) {
            return try TaskAggregateCoding.encode(stored.request) == input ? stored.outcome : .rejected(.requestIdentityMismatch)
        }
        if let selection { try qualifyTaskFilterCommit(selection, request: request, in: db) }
        return try commitNew(request, in: db, didVerify: didVerify)
    }

    func writeTaskCreation(_ request: LocalTaskRequest, input: Data, audit: WriteAuditState, in db: Database) throws
        -> (outcome: CommitOutcome<TaskAggregateSnapshot>, stamp: WriteAuditStamp?, qualification: AggregateCommitAuditQualification?) {
        let before = try WriteAuditStamp.capture(db)
        let witness = try audit.matchesTaskCreationAudit(before) ? TaskCreationWriteAudit.candidate(request, before: before, store: self, in: db) : nil
        if witness != nil {
            audit.didReuseTaskCreationBefore()
        } else { _ = try auditTaskCreation(db, audit: audit) }
        var record: TaskRequestRecord?
        let outcome = try applyTaskRequest(request, input: input, in: db) { record = $0 }
        let after = try WriteAuditStamp.capture(db)
        if let witness, let record, audit.allowsControlledPost(after), witness.matchesChanges(after: after) {
            try witness.verify(record, input: input, in: db, scope: scope)
            audit.didVerifyTaskCreationAfter()
            return (outcome, after, .ordinaryDelta)
        }
        let redoEmpty = try auditTaskCreation(db, audit: audit)
        guard case .committed = outcome else { return (outcome, nil, nil) }
        return (outcome, after, .full(redoIsEmpty: redoEmpty))
    }

    private func auditTaskCreation(_ db: Database, audit: WriteAuditState) throws -> Bool {
        let redoEmpty = try audit.withValidatedHistory(db, scope: scope) { $0.hasEmptyRedo }
        audit.didTaskCreationFullAudit()
        return redoEmpty
    }
}
