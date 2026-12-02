import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskGroupTransactions: Sendable {
    private let queue: DatabaseQueue
    private let scope: LibraryScope
    private let audit: WriteAuditState

    init(queue: DatabaseQueue, scope: LibraryScope, audit: WriteAuditState) {
        self.queue = queue; self.scope = scope; self.audit = audit
    }

    func read<Value: Sendable>(_ body: (Database) throws -> Value) throws -> Value { try queue.read(body) }

    func commit<Value>(_ reference: CommitRequestRef, cancellation: ContentSearchCancellation?,
                       rejection: (Error) -> CommitRejection?, apply: (Database, BusinessHistoryProjection) throws -> CommitOutcome<Value>)
        throws -> CommitOutcome<Value> {
        try cancellation?.check()
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, result: CommitOutcome<Value>?
            do {
                try db.inTransaction(.immediate) {
                    try cancellation?.check(); try Task.checkCancellation()
                    try audit.withValidatedHistory(db, scope: scope, cancellation: cancellation) { projection in
                        audit.didFullAudit()
                        result = try apply(db, projection)
                    }
                    try cancellation?.check(); try Task.checkCancellation()
                    try audit.validateExisting(db, scope: scope, cancellation: cancellation); audit.didFullAudit()
                    try cancellation?.check(); try Task.checkCancellation()
                    attempted = true
                    return .commit
                }
                audit.invalidate()
                guard let result else { throw TaskPersistenceError.corruptRecord }
                return result
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(reference) }
                if case TaskGroupFailure.staleTree = error { return .rejected(.expectedStateMismatch) }
                if error is TaskGroupFailure || error is PreparationIssue || error is HierarchyValidation {
                    return .rejected(.invalidInput)
                }
                if let rejection = rejection(error) { return .rejected(rejection) }
                throw error
            }
        }
    }

}
