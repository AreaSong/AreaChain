import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 批次头是组合意图的权威来源，集合账只记录实际发布。
enum FileImportCollectionReservation {
    static func contains(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: """
            SELECT 1 FROM file_import_batches WHERE library=? AND collection_invocation=? AND collection_request=?
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString,
                reference.request.rawValue.uuidString]) != nil
    }

    static func mayPrepare(_ input: FileImportBatchInput, in db: Database) throws {
        guard let request = input.collectionRequest else { return }
        guard try LocalRequestLedger.kind(request.reference, in: db) == nil,
              try !FileImportBatchJournal.reserves(request.mutation.target, in: db),
              try !conflicts(request, in: db),
              try !objectExists(request.mutation.target, in: db) else { throw OutputJournalMismatch() }
    }

    static func validate(_ input: FileImportBatchInput, in db: Database) throws {
        guard let request = input.collectionRequest else { return }
        guard try !conflicts(request, in: db) else { throw TaskPersistenceError.corruptRecord }
    }

    static func rejection(for request: LocalCollectionRequest, in db: Database, scope: LibraryScope) throws -> CommitRejection? {
        let target = request.mutation.target
        let reference = request.reference
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM file_import_batches WHERE library=? AND
                (collection_object=? OR (collection_invocation=? AND collection_request=?)) LIMIT 2
            """, arguments: [target.library.rawValue.uuidString, target.object.rawValue.uuidString,
                reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString])
        guard rows.count <= 1 else { return .requestIdentityMismatch }
        guard let row = rows.first else { return nil }
        let parent = try FileImportBatchJournal(row: row, scope: scope)
        guard let original = parent.input.collectionRequest else { throw TaskPersistenceError.corruptRecord }
        if case .create = request.mutation {
            guard try CollectionSnapshotCoding.encode(original) == CollectionSnapshotCoding.encode(request) else {
                return .requestIdentityMismatch
            }
            for member in parent.input.members {
                if try parent.outcome(member, in: db, scope: scope) == nil { return .expectedStateMismatch }
            }
        } else {
            guard request.reference != original.reference else { return .requestIdentityMismatch }
            guard try LocalRequestLedger.recordedKind(original.reference, in: db) == .collection else { return .expectedStateMismatch }
        }
        return nil
    }

    static func projection(_ request: LocalCollectionRequest, complete: Bool, in db: Database,
                           scope: LibraryScope) throws -> FileImportCollectionProjection? {
        if let kind = try LocalRequestLedger.recordedKind(request.reference, in: db) {
            guard complete, kind == .collection, let record = try CollectionRequestRecord.read(request.reference, in: db, scope: scope),
                  try CollectionSnapshotCoding.encode(record.request) == CollectionSnapshotCoding.encode(request),
                  let current = try CollectionStoreValidation.read(request.mutation.target, in: db, scope: scope)
            else { throw TaskPersistenceError.corruptRecord }
            return try .init(result: record.result, current: current)
        }
        guard try !objectExists(request.mutation.target, in: db) else { throw TaskPersistenceError.corruptRecord }
        return nil
    }

    private static func conflicts(_ request: LocalCollectionRequest, in db: Database) throws -> Bool {
        let object = request.mutation.target, reference = request.reference
        let arguments: StatementArguments = [object.library.rawValue.uuidString, object.object.rawValue.uuidString,
            reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]
        for table in ["file_import_members", "resource_outputs", "clipboard_records", "clipboard_conversions"] {
            if try Row.fetchOne(db, sql: """
                SELECT 1 FROM \(table) WHERE library=? AND (object=? OR (invocation=? AND request=?))
                """, arguments: arguments) != nil { return true }
        }
        return false
    }

    private static func objectExists(_ target: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
            arguments: [target.library.rawValue.uuidString, target.object.rawValue.uuidString]) != nil
    }
}
