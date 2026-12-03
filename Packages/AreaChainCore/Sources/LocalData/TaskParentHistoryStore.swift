import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore: TaskParentHistoryPersistencePort {
    public func commitTaskParentHistory(_ command: TaskParentHistoryCommand) throws -> CommitOutcome<TaskParentHistoryApplied> {
        let ref = command.reference, candidate = command.candidate
        guard ref.library == scope.library, candidate.sourceRequest.library == scope.library,
              candidate.assignment.child.library == scope.library,
              candidate.assignment.parent.map({ $0.library == scope.library }) ?? true,
              candidate.destination.map({ $0.library == scope.library }) ?? true else { return .rejected(.scopeMismatch) }
        let bytes = try TaskParentHistoryCoding.encode(command)
        return try taskGroupTransaction(ref, cancellation: nil) { db, history in
            if let saved = try resolveTaskParentHistory(ref, in: db) {
                if case .alreadyCommitted(let receipt) = saved, try TaskParentHistoryCoding.encode(receipt.output.command) != bytes {
                    return .rejected(.requestIdentityMismatch)
                }
                return saved
            }
            guard try OCRStoreValidation.allowsCapture([ref], creating: [], in: db, scope: scope) else {
                return .rejected(.requestIdentityMismatch)
            }
            try history.requireTaskParentCandidate(command)
            let record: TaskParentHistoryRequestRecord
            do { record = try parentStore.restore(command, in: db) }
            catch is TaskParentInputError { return .rejected(.invalidInput) }
            catch is HierarchyValidation { return .rejected(.invalidInput) }
            try record.insert(in: db)
            guard case .alreadyCommitted(let saved)? = try resolveTaskParentHistory(ref, in: db),
                  saved.commit == record.commit, saved.output.assignment == record.output,
                  try TaskParentHistoryCoding.encode(saved.output.command) == bytes else { throw TaskPersistenceError.corruptRecord }
            return .committed(saved)
        }
    }

    public func resolveTaskParentHistory(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskParentHistoryApplied>? {
        guard reference.library == scope.library else { return .rejected(.scopeMismatch) }
        return try taskGroupTransactions.read { db in
            try validateAggregateRead(db)
            return try resolveTaskParentHistory(reference, in: db)
        }
    }

    private func resolveTaskParentHistory(_ reference: CommitRequestRef, in db: Database) throws -> CommitOutcome<TaskParentHistoryApplied>? {
        guard let kind = try LocalRequestLedger.kind(reference, in: db) else { return nil }
        guard kind == .taskParentHistory else { return .rejected(.requestIdentityMismatch) }
        guard let record = try TaskParentHistoryRequestRecord.read(reference, in: db, scope: scope),
              let effect = try BusinessEffectLedger.read(reference, in: db, scope: scope) else { throw TaskPersistenceError.corruptRecord }
        try effect.requireTaskParentControl(record)
        let value = TaskParentHistoryApplied(command: record.command, event: effect.event(.taskParentHistory(record)),
                                             assignment: record.output)
        return .alreadyCommitted(.init(request: reference, commit: record.commit, output: value))
    }
}
