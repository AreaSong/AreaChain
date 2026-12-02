import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore: TaskGroupHistoryPersistencePort {
    public func commitTaskGroupHistory(_ command: TaskGroupHistoryCommand, cancellation: ContentSearchCancellation? = nil)
        throws -> CommitOutcome<TaskGroupHistoryApplied> {
        let ref = command.reference
        guard ref.library == scope.library, command.candidate.root.library == scope.library,
              command.candidate.members.allSatisfy({ $0.current.occurrence.task.library == scope.library }) else {
            return .rejected(.scopeMismatch)
        }
        let bytes = try TaskGroupCoding.encode(command)
        return try taskGroupTransaction(ref, cancellation: cancellation) { db, history in
            if let result = try resolveTaskGroupHistory(ref, in: db) {
                if case .alreadyCommitted(let receipt) = result, try TaskGroupCoding.encode(receipt.output.command) != bytes {
                    return .rejected(.requestIdentityMismatch)
                }
                return result
            }
            guard try OCRStoreValidation.allowsCapture([ref], creating: [], in: db, scope: scope) else {
                return .rejected(.requestIdentityMismatch)
            }
            let changes = try history.appendable(command)
            for baseline in changes.before {
                try cancellation?.check()
                guard let actual = try taskGroupReadback(baseline.occurrence.reference, in: db),
                      try TaskAggregateCoding.encode(actual) == TaskAggregateCoding.encode(baseline) else {
                    throw TaskGroupFailure.staleTree
                }
            }
            let record = try TaskGroupHistoryRequestRecord(command: command, baseline: changes.before, output: changes.after)
            try record.insert(in: db)
            try writeTaskGroupMembers(before: changes.before, after: changes.after, in: db, cancellation: cancellation)
            guard case .alreadyCommitted(let saved)? = try resolveTaskGroupHistory(ref, in: db),
                  saved.commit == record.commit, try TaskGroupCoding.encode(saved.output.command) == bytes,
                  try TaskGroupCoding.encodeBaselines(saved.output.output) == TaskGroupCoding.encodeBaselines(record.output) else {
                throw TaskPersistenceError.corruptRecord
            }
            return .committed(saved)
        }
    }

    public func resolveTaskGroupHistory(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskGroupHistoryApplied>? {
        guard reference.library == scope.library else { return .rejected(.scopeMismatch) }
        return try taskGroupTransactions.read { db in
            try validateAggregateRead(db)
            return try resolveTaskGroupHistory(reference, in: db)
        }
    }

    private func resolveTaskGroupHistory(_ reference: CommitRequestRef, in db: Database) throws -> CommitOutcome<TaskGroupHistoryApplied>? {
        guard let kind = try LocalRequestLedger.kind(reference, in: db) else { return nil }
        guard kind == .taskGroupHistory else { return .rejected(.requestIdentityMismatch) }
        guard let record = try TaskGroupHistoryRequestRecord.read(reference, in: db, scope: scope),
              let effect = try BusinessEffectLedger.read(reference, in: db, scope: scope) else { throw TaskPersistenceError.corruptRecord }
        try effect.requireTaskGroupControl(record)
        let output = TaskGroupHistoryApplied(command: record.command, event: effect.event(.taskGroupHistory(record)), output: record.output)
        return .alreadyCommitted(.init(request: reference, commit: record.commit, output: output))
    }
}
