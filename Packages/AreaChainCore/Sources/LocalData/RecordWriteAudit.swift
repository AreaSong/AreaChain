import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 只核本次普通记录写入的差量。其余关系必须来自同一连接已成立的完整审计。
struct RecordWriteAudit {
    private let witness: OrdinaryCommitWitness

    static func candidate(_ request: LocalRecordRequest, before: WriteAuditStamp, in db: Database, scope: LibraryScope) throws -> Self? {
        let creating: Set<ObjectRef>
        switch request.mutation {
        case .create(let value): creating = [value.metadata.reference.object]
        case .edit: creating = []
        case .contentHistory, .setRecycled: return nil
        }
        return try OrdinaryCommitWitness.candidate(request.reference, creating: creating, before: before, in: db, scope: scope)
            .map(Self.init(witness:))
    }

    func matchesChanges(_ record: RecordRequestRecord, after: WriteAuditStamp) -> Bool {
        witness.matchesChanges(expectedChanges(record), after: after)
    }

    private func expectedChanges(_ record: RecordRequestRecord) -> Int64 {
        guard record.commitID != nil else { return 1 }
        guard let baseline = record.baseline else { return 8 }
        return baseline.document.revision == record.output.document.revision ? 5 : 7
    }

    func verify(_ record: RecordRequestRecord, in db: Database, scope: LibraryScope) throws {
        let ref = record.request.reference
        try witness.verifyRequest(.init(reference: ref, kind: .record, commit: record.commitID,
            input: RecordSnapshotCoding.encode(record.request), baseline: record.baseline.map(RecordSnapshotCoding.encode(_:)),
            output: RecordSnapshotCoding.encode(record.output)), in: db)
        try OrdinaryCommitWitness.verifyDocument(record.output.document, metadata: record.output.metadata.reference, in: db)
        if let baseline = record.baseline {
            try ContentRevisionHistory.require(.record, metadata: baseline.metadata.reference, document: baseline.document, in: db)
        }
        if let effect = try witness.verifyEffect(ref, commit: record.commitID, in: db, scope: scope) {
            try BusinessEffectProofs.validateRecordEffect(effect, record: record)
        }
    }
}

extension TemporaryTaskStore {
    func writeRecordRequest(_ request: LocalRecordRequest, input: Data, audit: WriteAuditState, in db: Database) throws
        -> (outcome: CommitOutcome<RecordAggregateSnapshot>, stamp: WriteAuditStamp?, qualification: AggregateCommitAuditQualification?) {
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
        let redoEmpty = try audit.withValidatedHistory(db, scope: scope) { $0.hasEmptyRedo }
        audit.didRecordFullAudit()
        return redoEmpty
    }
}
