import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct CaptureJournalRecord {
    let input: CapturedImportInput
    let request: LocalResourceRequest
    init(input: CapturedImportInput, content: ResourceContentVersion) throws {
        self.input = input
        request = try .init(reference: input.reference, mutation: .create(.init(metadata: input.metadata, content: content)))
        try validate()
    }
    init(row: Row, scope: LibraryScope) throws {
        do {
            input = try CaptureJournalCoding.input(from: row["input"])
            request = try ResourceSnapshotCoding.request(from: row["payload"])
            guard input.reference.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
                  row["invocation"] as String == input.reference.invocation.rawValue.uuidString,
                  row["request"] as String == input.reference.request.rawValue.uuidString,
                  row["object"] as String == input.metadata.reference.object.object.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            try validate()
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    var content: ResourceContentVersion {
        guard case .create(let snapshot) = request.mutation else { preconditionFailure("validated create") }; return snapshot.content
    }
    private func validate() throws {
        guard case .create(let value) = request.mutation, request.reference == input.reference,
              value.metadata == input.metadata, value.content.reference == input.version, value.content.capture == input.capture,
              value.content.filename.utf8.elementsEqual(input.filename.utf8), value.content.mediaType.utf8.elementsEqual(input.mediaType.utf8) else {
            throw TaskPersistenceError.corruptRecord
        }
    }
    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM captured_imports WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString,
                reference.request.rawValue.uuidString]) else { return nil }
        return try .init(row: row, scope: scope)
    }
    func snapshot(in db: Database, scope: LibraryScope) throws -> CapturedImportSnapshot {
        let outcome: CommitOutcome<ResourceSnapshot>?
        if let kind = try LocalRequestLedger.kind(request.reference, in: db) {
            if kind != .resource { outcome = .rejected(.requestIdentityMismatch) }
            else if let saved = try ResourceRequestRecord.read(request.reference, in: db, scope: scope) {
                outcome = try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(request) ?
                    saved.outcome : .rejected(.requestIdentityMismatch)
            } else { throw TaskPersistenceError.corruptRecord }
        } else { outcome = nil }
        return try .init(request: request, publication: outcome)
    }
    func insert(in db: Database) throws {
        let reference = input.reference
        try db.execute(sql: "INSERT INTO captured_imports(library,invocation,request,object,input,payload) VALUES (?,?,?,?,?,?)",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                input.metadata.reference.object.object.rawValue.uuidString, try CaptureJournalCoding.encode(input), ResourceSnapshotCoding.encode(request)])
    }
}

enum CaptureJournalValidation {
    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM captured_imports")
        while let row = try cursor.next() { try cancellation?.check(); _ = try CaptureJournalRecord(row: row, scope: scope) }
    }
}
