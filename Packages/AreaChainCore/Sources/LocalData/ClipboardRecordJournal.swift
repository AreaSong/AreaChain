import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct ClipboardRecordJournal {
    let input: ClipboardRecordInput
    init(input: ClipboardRecordInput) throws {
        guard ResourceByteStore.digest(input.sourceBytes) == input.observation.digest else { throw ResourceValidation.corruptBytes }
        self.input = input
    }
    init(row: Row, scope: LibraryScope) throws {
        do {
            try self.init(input: ClipboardRecordCoding.input(from: row["input"]))
            let ref = input.reference
            guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
                  row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
                  row["observation"] as String == input.observation.id.uuidString,
                  row["object"] as String == input.record.metadata.reference.object.object.rawValue.uuidString else {
                throw TaskPersistenceError.corruptRecord
            }
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        try Row.fetchOne(db, sql: "SELECT * FROM clipboard_records WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
            .map { try .init(row: $0, scope: scope) }
    }
    func insert(in db: Database) throws {
        let ref = input.reference
        try db.execute(sql: "INSERT INTO clipboard_records(library,invocation,request,observation,object,input) VALUES (?,?,?,?,?,?)",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                input.observation.id.uuidString, input.record.metadata.reference.object.object.rawValue.uuidString, try ClipboardRecordCoding.encode(input)])
    }
    func snapshot(in db: Database, scope: LibraryScope) throws -> ClipboardRecordSnapshot {
        let outcome: CommitOutcome<RecordAggregateSnapshot>?
        if let kind = try LocalRequestLedger.recordedKind(input.reference, in: db) {
            guard kind == .record, let saved = try RecordRequestRecord.read(input.reference, in: db, scope: scope),
                  try RecordSnapshotCoding.encode(saved.request) == RecordSnapshotCoding.encode(input.request),
                  saved.commitID != nil, saved.baseline == nil, saved.output == input.record else { throw TaskPersistenceError.corruptRecord }
            outcome = saved.outcome
        } else {
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
                arguments: [scope.library.rawValue.uuidString, input.record.metadata.reference.object.object.rawValue.uuidString]) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            outcome = nil
        }
        return .init(input: input, publication: outcome)
    }
    static func validateAll(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM clipboard_records")
        while let row = try cursor.next() {
            try cancellation?.check()
            let saved = try Self(row: row, scope: scope)
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
                arguments: [scope.library.rawValue.uuidString, saved.input.reference.invocation.rawValue.uuidString,
                    saved.input.reference.request.rawValue.uuidString]) == nil else { throw TaskPersistenceError.corruptRecord }
            _ = try saved.snapshot(in: db, scope: scope)
        }
    }
}

extension TemporaryTaskStore: ClipboardRecordPort {
    public func prepareClipboardRecord(_ input: ClipboardRecordInput) throws -> ClipboardRecordPreparation { try imageEditStore.prepareRecord(input) }
    public func readClipboardRecord(_ reference: CommitRequestRef) throws -> ClipboardRecordSnapshot? { try imageEditStore.readRecordBinding(reference) }
    public func listClipboardRecords(limit: Int, after: CommitRequestRef? = nil) throws -> ClipboardRecordPage {
        try imageEditStore.recordBindingPage(limit: limit, after: after)
    }
    public func publishClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot> {
        guard let row = try readClipboardRecord(reference) else { return try resolveClipboardRecord(reference) ?? .rejected(.unavailable) }
        if let publication = row.publication { return publication }
        return try commitRecord(row.input.request)
    }
    public func resolveClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        try imageEditStore.resolveRecordBinding(reference)
    }
}
