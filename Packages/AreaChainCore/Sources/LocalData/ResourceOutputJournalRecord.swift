import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct ResourceOutputJournalRecord {
    let input: ResourceOutputPreparationInput
    let request: LocalResourceRequest
    let content: ResourceContentVersion
    init(input: ResourceOutputPreparationInput, content: ResourceContentVersion) throws {
        self.input = input; self.content = content; request = try input.request(content: content)
    }
    init(row: Row, scope: LibraryScope) throws {
        do {
            let purpose: String = row["purpose"]
            input = try Self.decode(row["input"], purpose: purpose)
            request = try ResourceSnapshotCoding.request(from: row["payload"])
            guard let decodedContent = request.mutation.proposedContent else { throw TaskPersistenceError.corruptRecord }
            content = decodedContent
            let ref = input.reference, output = input.version
            guard ref.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
                  row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
                  row["object"] as String == output.object.object.rawValue.uuidString,
                  row["version"] as String == output.contentRevision.rawValue.uuidString,
                  row["observation"] as String? == input.observationID?.uuidString,
                  row["source_object"] as String? == input.source?.object.object.rawValue.uuidString,
                  row["source_version"] as String? == input.source?.contentRevision.rawValue.uuidString,
                  try ResourceSnapshotCoding.encode(request) == ResourceSnapshotCoding.encode(input.request(content: content)) else {
                throw TaskPersistenceError.corruptRecord
            }
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func encode(_ input: ResourceOutputPreparationInput) throws -> Data {
        switch input {
        case .fileImport(let value): try FileImportBatchCoding.encode(value)
        case .clipboard(let value): try ClipboardRetentionCoding.encode(value)
        case .capture(let value): try CaptureJournalCoding.encode(value)
        case .imageEdit(let value): try ImageEditJournalCoding.encode(value)
        }
    }
    private static func decode(_ data: Data, purpose: String) throws -> ResourceOutputPreparationInput {
        switch purpose {
        case "fileImport": return try .fileImport(FileImportBatchCoding.member(from: data))
        case "clipboard": return try .clipboard(ClipboardRetentionCoding.input(from: data))
        case "capture": return try .capture(CaptureJournalCoding.input(from: data))
        case "imageEdit": return try .imageEdit(ImageEditJournalCoding.input(from: data))
        default: throw TaskPersistenceError.corruptRecord
        }
    }
    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_outputs WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]) else { return nil }
        return try .init(row: row, scope: scope)
    }
    static func read(output: ContentVersionRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_outputs WHERE library=? AND object=? AND version=?",
            arguments: [output.object.library.rawValue.uuidString, output.object.object.rawValue.uuidString,
                output.contentRevision.rawValue.uuidString]) else { return nil }
        return try .init(row: row, scope: scope)
    }
    func clipboardSnapshot(in db: Database, scope: LibraryScope) throws -> ClipboardRetentionSnapshot {
        guard case .clipboard(let value) = input else { throw OutputJournalMismatch() }
        return try .init(input: value, request: request, publication: publication(in: db, scope: scope))
    }
    func publication(in db: Database, scope: LibraryScope) throws -> CommitOutcome<ResourceSnapshot>? {
        guard let kind = try LocalRequestLedger.recordedKind(input.reference, in: db) else { return nil }
        guard kind == .resource, let saved = try ResourceRequestRecord.read(input.reference, in: db, scope: scope),
              try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(request) else {
            return .rejected(.requestIdentityMismatch)
        }
        return saved.outcome
    }
    func captureSnapshot(in db: Database, scope: LibraryScope) throws -> CapturedImportSnapshot {
        guard case .capture = input else { throw OutputJournalMismatch() }
        return try .init(request: request, publication: publication(in: db, scope: scope))
    }
    func imageSnapshot(in db: Database, scope: LibraryScope) throws -> ImageEditSnapshot {
        guard case .imageEdit(let value) = input else { throw OutputJournalMismatch() }
        return try .init(input: value, request: request, publication: publication(in: db, scope: scope))
    }
    func requireActiveSource(in db: Database, scope: LibraryScope) throws {
        try Self.requireActiveSource(input, in: db, scope: scope)
    }

    static func requireActiveSource(_ input: ResourceOutputPreparationInput, in db: Database, scope: LibraryScope) throws {
        if case .imageEdit(let value) = input {
            try ResourceStoreValidation.requireActive(.init(object: value.definition.source.object, revision: value.sourceLifecycleRevision),
                in: db, scope: scope)
        }
    }

    func validateSource(in db: Database, scope: LibraryScope) throws {
        if case .fileImport(let member) = input {
            guard try FileImportBatchJournal.member(member.request.reference, in: db, scope: scope) == member else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        guard let source = input.source else { return }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
            arguments: [scope.library.rawValue.uuidString, source.object.object.rawValue.uuidString, source.contentRevision.rawValue.uuidString]),
              try ResourceStoreValidation.version(row, scope: scope).reference == source else { throw TaskPersistenceError.corruptRecord }
    }
    func validateOutput(in db: Database, scope: LibraryScope) throws {
        let output = input.version
        if let row = try Row.fetchOne(db, sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
            arguments: [scope.library.rawValue.uuidString, output.object.object.rawValue.uuidString, output.contentRevision.rawValue.uuidString]) {
            let registered = try ResourceStoreValidation.version(row, scope: scope)
            guard try ResourceSnapshotCoding.encode(registered) == ResourceSnapshotCoding.encode(content),
                  try LocalRequestLedger.recordedKind(input.reference, in: db) == .resource,
                  let saved = try ResourceRequestRecord.read(input.reference, in: db, scope: scope), saved.commitID != nil,
                  try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(request) else {
                throw TaskPersistenceError.corruptRecord
            }
            let expected: ResourceSnapshot
            switch request.mutation {
            case .create(let value): expected = value
            case .edit(let value): expected = try .init(metadata: value.metadata, content: value.content)
            case .setRecycled: throw TaskPersistenceError.corruptRecord
            }
            let baseline: ResourceSnapshot?
            if case .imageEdit(let value) = input, case .updateExisting(let old, _, _) = value.target { baseline = old } else { baseline = nil }
            guard try ResourceSnapshotCoding.encode(saved.output) == ResourceSnapshotCoding.encode(expected),
                  try saved.baseline.map({ try ResourceSnapshotCoding.encode($0) }) == baseline.map({ try ResourceSnapshotCoding.encode($0) }) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
    func insert(in db: Database) throws {
        let ref = input.reference, output = input.version
        try db.execute(sql: """
            INSERT INTO resource_outputs(library,invocation,request,purpose,object,version,observation,source_object,source_version,input,payload)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                input.purpose, output.object.object.rawValue.uuidString, output.contentRevision.rawValue.uuidString,
                input.observationID?.uuidString, input.source?.object.object.rawValue.uuidString, input.source?.contentRevision.rawValue.uuidString,
                try Self.encode(input), ResourceSnapshotCoding.encode(request)])
    }
}
struct OutputJournalMismatch: Error {}
enum ResourceOutputJournalValidation {
    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM resource_outputs")
        while let row = try cursor.next() {
            try cancellation?.check()
            let record = try ResourceOutputJournalRecord(row: row, scope: scope)
            try record.validateSource(in: db, scope: scope); try record.validateOutput(in: db, scope: scope)
        }
    }
}
