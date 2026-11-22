import ApplicationCore
import Domain
import GRDB

extension TemporaryTaskStore {
    static func mapped(_ error: Error) -> Error {
        if let error = error as? TaskPersistenceError { return error }
        if let error = error as? DomainValidation { return error }
        if error is DocumentValidation || error is DocumentPersistenceError || error is TaskAggregateError ||
            error is TaskTargetLookupError || error is RecordValidation || error is DocumentObjectReadError ||
            error is ContentSearchError || error is RecordDayQueryError || error is TaskPlanDayQueryError ||
            error is ResourceValidation || error is OCRValidation { return error }
        if error is OccurrenceSnapshotValidation { return TaskPersistenceError.corruptRecord }
        if let error = error as? DatabaseError {
            if error.resultCode == .SQLITE_BUSY || error.resultCode == .SQLITE_LOCKED { return TaskPersistenceError.busy }
            if error.extendedResultCode == .SQLITE_CONSTRAINT_PRIMARYKEY || error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
                return TaskPersistenceError.duplicateIdentity
            }
            if error.resultCode == .SQLITE_CONSTRAINT { return TaskPersistenceError.invalidOccurrence }
        }
        return TaskPersistenceError.unavailable
    }
}
