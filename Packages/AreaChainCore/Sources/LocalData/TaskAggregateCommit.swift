import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func resolveOrdinaryTask(_ reference: CommitRequestRef, in db: Database) throws -> CommitOutcome<TaskAggregateSnapshot>? {
        guard let record = try TaskRequestRecord.read(reference, in: db, scope: scope) else { return nil }
        if record.request.mutation.isHistoryEdit { return .rejected(.requestIdentityMismatch) }
        return record.outcome
    }

    func commitNew(_ request: LocalTaskRequest, history: BusinessHistoryCommand? = nil, in db: Database) throws -> CommitOutcome<TaskAggregateSnapshot> {
        if request.mutation.isHistoryEdit {
            guard history?.reference == request.reference else { return .rejected(.invalidInput) }
        } else if history != nil { throw TaskPersistenceError.corruptRecord }
        let baseline: TaskAggregateSnapshot?
        if case .create = request.mutation {
            guard try !LocalRequestLedger.clipboardRecordReserves(request.mutation.target.task, in: db),
                      try !FileImportBatchJournal.reserves(request.mutation.target.task, in: db) else {
                throw TaskPersistenceError.duplicateIdentity
            }
            guard try definition(request.mutation.target.task, in: db) == nil else { throw TaskPersistenceError.duplicateIdentity }
            baseline = nil
        } else if case .state(let edit) = request.mutation, let selection = edit.recurrenceTarget {
            guard edit.command == .complete, edit.completionTarget == nil, selection.reference == edit.reference else {
                throw TaskRecurrenceValidation.invalidSlot
            }
            baseline = try materializeRecurrence(selection, revision: edit.context.expectedRevision, in: db)
        } else if case .timing(let edit) = request.mutation, let selection = edit.recurrenceTarget {
            guard selection.reference == edit.reference else { throw TaskRecurrenceValidation.invalidSlot }
            baseline = try materializeRecurrence(selection, revision: edit.context.expectedRevision, in: db)
        } else if case .reminders(let edit) = request.mutation, let selection = edit.recurrenceTarget {
            guard selection.reference == edit.reference else { throw TaskRecurrenceValidation.invalidSlot }
            if edit.reminders.isEmpty {
                _ = try validateRecurrenceSelection(selection, in: db)
                return .rejected(.invalidInput)
            }
            baseline = try materializeRecurrence(selection, revision: edit.context.expectedRevision, in: db)
        } else if case .state(let edit) = request.mutation, edit.completionTarget != nil {
            // 归属到同一唯一执行也是写事务的前置条件，不能沿已失效的查询结果挑选执行。
            do { baseline = try targetAggregate(.definition(edit.reference.task), in: db) }
            catch is TaskTargetLookupError { throw TaskPersistenceError.staleRevision }
            guard baseline?.occurrence.reference == edit.reference else { throw TaskPersistenceError.staleRevision }
        } else {
            baseline = try aggregate(request.mutation.target, in: db)
            if let occurrence = baseline?.occurrence, occurrence.recurrence != nil, !occurrence.isProtectedFromRecurrenceChanges {
                throw TaskPersistenceError.staleRevision
            }
        }
        let change = try TaskAggregatePreparation.apply(request.mutation, current: baseline)
        if case .descriptionHistory = request.mutation, let baseline {
            try validateRestoredReferences(from: baseline.document, to: change.snapshot.document, in: db)
        }
        if change.changed { try writeAggregate(change.snapshot, replacing: baseline, in: db) }
        let record = TaskRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db, history: history)
        guard let persisted = try TaskRequestRecord.read(request.reference, in: db, scope: scope), try record.matches(persisted) else {
            throw TaskPersistenceError.corruptRecord
        }
        guard let saved = try aggregate(request.mutation.target, in: db),
              try TaskAggregateCoding.encode(saved) == TaskAggregateCoding.encode(change.snapshot) else {
            throw TaskPersistenceError.corruptRecord
        }
        if let commit = record.commitID {
            return .committed(.init(request: request.reference, commit: commit, output: record.output))
        }
        return record.outcome
    }

    func aggregateRejection(_ error: Error) -> CommitRejection? {
        if let error = error as? TaskPersistenceError {
            switch error {
            case .missingObject, .staleRevision, .duplicateIdentity: return .expectedStateMismatch
            case .busy, .unavailable: return .unavailable
            default: return nil
            }
        }
        if let error = error as? ContractViolation {
            if case .libraryMismatch = error { return .scopeMismatch }
            return .invalidInput
        }
        if let error = error as? RecordValidation, error != .unsupportedProtection { return .invalidInput }
        if let error = error as? DomainValidation, error == .staleRevision { return .expectedStateMismatch }
        if error is DomainValidation || error is DocumentValidation || error is TaskAggregateError || error is TaskRecurrenceValidation {
            return .invalidInput
        }
        return nil
    }
}
