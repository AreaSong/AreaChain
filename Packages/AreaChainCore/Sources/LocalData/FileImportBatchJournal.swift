import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 有序成员的完整原请求是唯一事实；发布进度由原Resource请求回执投影。
struct FileImportBatchJournal {
    let input: FileImportBatchInput
    init(row: Row, scope: LibraryScope) throws {
        input = try FileImportBatchCoding.input(from: row["input"])
        guard input.reference.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
              row["batch"] as String == input.reference.batch.uuidString,
              row["collection_invocation"] as String? == input.collectionRequest?.reference.invocation.rawValue.uuidString,
              row["collection_request"] as String? == input.collectionRequest?.reference.request.rawValue.uuidString,
              row["collection_object"] as String? == input.collectionRequest?.mutation.target.object.rawValue.uuidString else {
            throw TaskPersistenceError.corruptRecord
        }
    }
    static func read(_ ref: FileImportBatchRef, in db: Database, scope: LibraryScope) throws -> Self? {
        try Row.fetchOne(db, sql: "SELECT * FROM file_import_batches WHERE library=? AND batch=?",
            arguments: [ref.library.rawValue.uuidString, ref.batch.uuidString]).map { try .init(row: $0, scope: scope) }
    }
    static func containing(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let batch = try String.fetchOne(db, sql: "SELECT batch FROM file_import_members WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]),
              let id = UUID(uuidString: batch) else { return nil }
        return try read(.init(library: ref.library, batch: id), in: db, scope: scope)
    }
    static func member(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> FileImportMember? {
        try containing(ref, in: db, scope: scope)?.input.members.first { $0.request.reference == ref }
    }
    static func reserves(_ object: ObjectRef, in db: Database) throws -> Bool {
        if try reservesMember(object, in: db) { return true }
        return try Row.fetchOne(db, sql: "SELECT 1 FROM file_import_batches WHERE library=? AND collection_object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }
    static func reservesMember(_ object: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM file_import_members WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }
    func outcome(_ member: FileImportMember, in db: Database, scope: LibraryScope) throws -> CommitOutcome<ResourceSnapshot>? {
        if let kind = try LocalRequestLedger.recordedKind(member.request.reference, in: db) {
            guard kind == .resource, let saved = try ResourceRequestRecord.read(member.request.reference, in: db, scope: scope),
                  saved.commitID != nil, saved.baseline == nil, saved.output == member.resource,
                  try ResourceSnapshotCoding.encode(saved.request) == ResourceSnapshotCoding.encode(member.request) else {
                throw TaskPersistenceError.corruptRecord
            }
            return saved.outcome
        }
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
            arguments: [scope.library.rawValue.uuidString, member.resource.metadata.reference.object.object.rawValue.uuidString]) == nil else {
            throw TaskPersistenceError.corruptRecord
        }
        return nil
    }
    func permits(_ member: FileImportMember, in db: Database, scope: LibraryScope) throws -> Bool {
        guard let index = input.members.firstIndex(of: member) else { return false }
        for earlier in input.members.prefix(index) {
            if try outcome(earlier, in: db, scope: scope) == nil { return false }
        }
        return true
    }
    func snapshot(in db: Database, scope: LibraryScope) throws -> FileImportBatchSnapshot {
        var unfinished = false, items: [FileImportMemberSnapshot] = []
        for member in input.members {
            let result = try outcome(member, in: db, scope: scope)
            guard !unfinished || result == nil else { throw TaskPersistenceError.corruptRecord }
            if result == nil { unfinished = true }
            items.append(.init(member: member, outcome: result))
        }
        let collection = try input.collectionRequest.map {
            try FileImportCollectionReservation.projection($0, complete: !unfinished, in: db, scope: scope)
        } ?? nil
        return try .init(input: input, items: items, collection: collection)
    }
    static func prepare(_ input: FileImportBatchInput, in db: Database, scope: LibraryScope) throws -> FileImportBatchSnapshot {
        if let old = try read(input.reference, in: db, scope: scope) {
            guard try FileImportBatchCoding.encode(old.input) == FileImportBatchCoding.encode(input) else { throw OutputJournalMismatch() }
            return try old.snapshot(in: db, scope: scope)
        }
        try FileImportCollectionReservation.mayPrepare(input, in: db)
        for member in input.members {
            let object = member.resource.metadata.reference.object
            guard try LocalRequestLedger.kind(member.request.reference, in: db) == nil,
                  try !reserves(object, in: db), try !LocalRequestLedger.clipboardRecordReserves(object, in: db),
                  try Row.fetchOne(db, sql: """
                    SELECT 1 FROM objects WHERE library=? AND object=? UNION ALL
                    SELECT 1 FROM resource_outputs WHERE library=? AND object=?
                    """, arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString,
                        scope.library.rawValue.uuidString, object.object.rawValue.uuidString]) == nil else { throw OutputJournalMismatch() }
        }
        let collection = input.collectionRequest
        try db.execute(sql: """
            INSERT INTO file_import_batches(library,batch,input,collection_invocation,collection_request,collection_object)
            VALUES (?,?,?,?,?,?)
            """, arguments: [scope.library.rawValue.uuidString, input.reference.batch.uuidString, try FileImportBatchCoding.encode(input),
                collection?.reference.invocation.rawValue.uuidString, collection?.reference.request.rawValue.uuidString,
                collection?.mutation.target.object.rawValue.uuidString])
        for (index, member) in input.members.enumerated() {
            let ref = member.request.reference, content = member.resource.content.reference
            try db.execute(sql: """
                INSERT INTO file_import_members(library,batch,ordinal,entry,invocation,request,object,version) VALUES (?,?,?,?,?,?,?,?)
                """, arguments: [scope.library.rawValue.uuidString, input.reference.batch.uuidString, index, member.id.uuidString,
                    ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                    content.object.object.rawValue.uuidString, content.contentRevision.rawValue.uuidString])
        }
        guard let saved = try read(input.reference, in: db, scope: scope),
              try FileImportBatchCoding.encode(saved.input) == FileImportBatchCoding.encode(input) else {
            throw TaskPersistenceError.corruptRecord
        }
        return try saved.snapshot(in: db, scope: scope)
    }
    static func validateAll(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM file_import_batches")
        while let raw = try cursor.next() {
            try cancellation?.check(); let row = try Self(row: raw, scope: scope)
            try FileImportCollectionReservation.validate(row.input, in: db)
            let indices = try Row.fetchAll(db, sql: "SELECT * FROM file_import_members WHERE library=? AND batch=? ORDER BY ordinal",
                arguments: [scope.library.rawValue.uuidString, row.input.reference.batch.uuidString])
            guard indices.count == row.input.members.count else { throw TaskPersistenceError.corruptRecord }
            for (index, pair) in zip(indices, row.input.members).enumerated() {
                try validateIndex(pair.0, member: pair.1, ordinal: index, batch: row.input.reference)
                try row.validateReservations(pair.1, in: db, scope: scope)
            }
            _ = try row.snapshot(in: db, scope: scope)
        }
    }
    private static func validateIndex(_ row: Row, member: FileImportMember, ordinal: Int, batch: FileImportBatchRef) throws {
        let ref = member.request.reference, content = member.resource.content.reference
        guard row["library"] as String == batch.library.rawValue.uuidString, row["batch"] as String == batch.batch.uuidString,
              row["ordinal"] as Int == ordinal, row["entry"] as String == member.id.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString, row["request"] as String == ref.request.rawValue.uuidString,
              row["object"] as String == content.object.object.rawValue.uuidString,
              row["version"] as String == content.contentRevision.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
    }
    private func validateReservations(_ member: FileImportMember, in db: Database, scope: LibraryScope) throws {
        let object = member.resource.metadata.reference.object, ref = member.request.reference
        guard try !LocalRequestLedger.clipboardRecordReserves(object, in: db) else { throw TaskPersistenceError.corruptRecord }
        for table in ["clipboard_records", "clipboard_conversions"] {
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE library=? AND invocation=? AND request=?",
                arguments: [scope.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]) == nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        let published = try outcome(member, in: db, scope: scope) != nil
        let outputs = try Row.fetchAll(db, sql: "SELECT * FROM resource_outputs WHERE library=? AND (object=? OR (invocation=? AND request=?))",
            arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString,
                ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
        for raw in outputs {
            let output = try ResourceOutputJournalRecord(row: raw, scope: scope)
            if output.input.reference == ref || output.input.version == member.resource.content.reference || !published {
                guard output.input == .fileImport(member), try permits(member, in: db, scope: scope) else { throw TaskPersistenceError.corruptRecord }
            }
        }
        if published {
            guard try ResourceOutputJournalRecord.read(ref, in: db, scope: scope)?.input == .fileImport(member) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
}
