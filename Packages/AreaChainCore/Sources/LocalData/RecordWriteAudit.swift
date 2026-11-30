import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只核本次普通记录写入的差量。其余关系必须来自同一连接已成立的完整审计。
struct RecordWriteAudit {
    private struct Heads: Equatable {
        let business: Int64
        let pipeline: Int64
        let capture: Int64

        init(_ db: Database, scope: LibraryScope) throws {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM store_scope"),
                  row["library"] as String == scope.library.rawValue.uuidString,
                  row["format"] as Int == TaskStoreSchema.format else { throw TaskPersistenceError.corruptRecord }
            business = row["business_head"]
            pipeline = row["pipeline_head"]
            capture = row["capture_head"]
        }
    }

    private let stamp: WriteAuditStamp
    private let heads: Heads
    private let requestTail: Int64

    static func candidate(_ request: LocalRecordRequest, before: WriteAuditStamp, in db: Database, scope: LibraryScope) throws -> Self? {
        let creating: Set<ObjectRef>
        switch request.mutation {
        case .create(let value): creating = [value.metadata.reference.object]
        case .edit: creating = []
        case .contentHistory, .setRecycled: return nil
        }
        guard try LocalRequestLedger.kind(request.reference, in: db) == nil,
              try OCRStoreValidation.allowsCapture([request.reference], creating: creating, in: db, scope: scope),
              try creating.allSatisfy({ try !LocalRequestLedger.preparedTargetReservesObject($0, in: db) }) else { return nil }
        let tail = try Int64.fetchOne(db, sql: "SELECT rowid FROM requests ORDER BY rowid DESC LIMIT 1") ?? 0
        guard tail != .max else { return nil }
        return try Self(stamp: before, heads: Heads(db, scope: scope), requestTail: tail)
    }

    func matchesChanges(_ record: RecordRequestRecord, after: WriteAuditStamp) -> Bool {
        guard after.externalVersion == stamp.externalVersion else { return false }
        let (delta, overflow) = after.localChanges.subtractingReportingOverflow(stamp.localChanges)
        return !overflow && delta == expectedChanges(record)
    }

    private func expectedChanges(_ record: RecordRequestRecord) -> Int64 {
        guard record.commitID != nil else { return 1 }
        guard let baseline = record.baseline else { return 8 }
        return baseline.document.revision == record.output.document.revision ? 5 : 7
    }

    func verify(_ record: RecordRequestRecord, in db: Database, scope: LibraryScope) throws {
        let reference = record.request.reference
        guard let row = try Row.fetchOne(db, sql: """
            SELECT rowid AS sequence,* FROM requests WHERE library=? AND invocation=? AND request=?
            """, arguments: BookmarkOfflineRows.key(reference)),
              row["sequence"] as Int64 > requestTail, row["capture_parent"] as String? == nil,
              row["kind"] as String == "record", row["commit_id"] as String? == record.commitID?.rawValue.uuidString,
              row["input"] as Data == (try RecordSnapshotCoding.encode(record.request)),
              row["baseline"] as Data? == (try record.baseline.map(RecordSnapshotCoding.encode(_:))),
              row["output"] as Data == (try RecordSnapshotCoding.encode(record.output)) else {
            throw TaskPersistenceError.corruptRecord
        }
        try verifyDocument(record.output, in: db)
        if let baseline = record.baseline {
            try ContentRevisionHistory.require(.record, metadata: baseline.metadata.reference, document: baseline.document, in: db)
        }
        try verifyEffect(record, in: db, scope: scope)
    }

    private func verifyDocument(_ value: RecordAggregateSnapshot, in db: Database) throws {
        let object = value.metadata.reference.object, owner = object.object.rawValue.uuidString
        let arguments: StatementArguments = [object.library.rawValue.uuidString, owner]
        let document = value.document
        try CollectionStoreValidation.validateHistoryRoot(object, kind: "record", in: db)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM documents WHERE library=? AND object=?", arguments: arguments),
              row["kind"] as String == "record", row["object_kind"] as String == "record",
              row["task"] as String? == nil, row["record"] as String? == owner,
              row["revision"] as String == document.revision.rawValue.uuidString,
              row["payload"] as Data == (try TaskSnapshotCoding.encodeCanonicalDocument(document)) else {
            throw TaskPersistenceError.corruptRecord
        }
        try ContentRevisionHistory.require(.record, metadata: value.metadata.reference, document: document, in: db)
    }

    private func verifyEffect(_ record: RecordRequestRecord, in db: Database, scope: LibraryScope) throws {
        let current = try Heads(db, scope: scope)
        let effect = try BusinessEffectLedger.read(record.request.reference, in: db, scope: scope)
        guard let commit = record.commitID else {
            guard current == heads, effect == nil else { throw TaskPersistenceError.corruptRecord }
            return
        }
        guard let effect, heads.business < .max, effect.id == heads.business + 1,
              current.business == effect.id, current.pipeline == heads.pipeline, current.capture == heads.capture,
              effect.commit == commit else { throw TaskPersistenceError.corruptRecord }
        try BusinessEffectProofs.validateRecordEffect(effect, record: record)
    }
}

extension TemporaryTaskStore {
    func writeRecordRequest(_ request: LocalRecordRequest, input: Data, audit: WriteAuditState, in db: Database) throws
        -> (outcome: CommitOutcome<RecordAggregateSnapshot>, stamp: WriteAuditStamp?, qualification: RecordCommitAuditQualification?) {
        let before = try WriteAuditStamp.capture(db)
        let mayReuse = audit.matchesRecordAudit(before)
        let witness = try mayReuse ? RecordWriteAudit.candidate(request, before: before, in: db, scope: scope) : nil
        if witness != nil {
            audit.didReuseRecordBefore()
        } else { _ = try auditRecordStore(db, audit: audit) }
        var record: RecordRequestRecord?
        let outcome: CommitOutcome<RecordAggregateSnapshot>
        if try !LocalRequestLedger.acceptsRecord(request, in: db) {
            outcome = .rejected(.requestIdentityMismatch)
        } else if let old = try RecordRequestRecord.read(request.reference, in: db, scope: scope) {
            outcome = try RecordSnapshotCoding.encode(old.request) == input ? old.outcome : .rejected(.requestIdentityMismatch)
        } else { outcome = try commitNewRecord(request, in: db) { record = $0 } }
        let after = try WriteAuditStamp.capture(db)
        if let witness, let record, audit.allowsControlledPost(after), witness.matchesChanges(record, after: after) {
            try witness.verify(record, in: db, scope: scope)
            audit.didVerifyRecordAfter()
            return (outcome, after, .ordinaryDelta)
        }
        let redoEmpty = try auditRecordStore(db, audit: audit)
        if case .rejected = outcome { return (outcome, nil, nil) }
        return (outcome, after, .full(redoIsEmpty: redoEmpty))
    }

    private func auditRecordStore(_ db: Database, audit: WriteAuditState) throws -> Bool {
        let redoEmpty = try audit.withValidatedHistory(db, scope: scope) { $0.canAppendOrdinaryRecordWithoutRedo }
        audit.didRecordFullAudit()
        return redoEmpty
    }
}
