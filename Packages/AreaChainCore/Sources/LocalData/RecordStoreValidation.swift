import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum RecordStoreValidation {
    static func metadata(_ row: Row, scope: LibraryScope) throws -> RecordMetadata {
        let value = try RecordSnapshotCoding.metadata(from: row["payload"])
        guard value.reference.object.library == scope.library,
              row["library"] as String == scope.library.rawValue.uuidString,
              row["object"] as String == value.reference.object.object.rawValue.uuidString,
              row["revision"] as String == value.reference.revision.rawValue.uuidString,
              row["kind"] as String == "record",
              row["created_at"] as Double == value.createdAt.value.timeIntervalSinceReferenceDate,
              row["recycled"] as Bool == value.isRecycled else {
            throw TaskPersistenceError.corruptRecord
        }
        guard value.protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        return value
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws {
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT r.*, d.kind AS doc_kind, d.revision AS doc_revision, d.payload AS doc_payload, d.record AS doc_record
            FROM records r LEFT JOIN documents d ON d.library=r.library AND d.object=r.object
            """)
        while let row = try cursor.next() {
            try cancellation?.check()
            let value = try metadata(row, scope: scope)
            guard let data: Data = row["doc_payload"], row["doc_kind"] as String? == "record",
                  row["doc_record"] as String? == value.reference.object.object.rawValue.uuidString else {
                throw TaskPersistenceError.corruptRecord
            }
            let document = try TaskSnapshotCoding.document(from: data)
            guard row["doc_revision"] as String? == document.revision.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            _ = try RecordAggregateSnapshot(metadata: value, document: document)
        }
    }
}
