import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func encodeOrdinaryRecordRequest(_ request: LocalRecordRequest) throws -> Data? {
        guard !request.mutation.isHistoryEdit else { return nil }
        return try RecordSnapshotCoding.encode(request)
    }

    func writeRecord(_ value: RecordAggregateSnapshot, replacing old: RecordAggregateSnapshot?, in db: Database) throws {
        if old?.document != value.document {
            try validateNewDocumentReferences(from: old?.document, to: value.document, in: db)
        }
        let reference = value.metadata.reference.object
        if let old {
            try db.execute(sql: "UPDATE records SET revision=?,payload=?,recycled=? WHERE library=? AND object=? AND revision=?",
                arguments: [value.metadata.reference.revision.rawValue.uuidString, RecordSnapshotCoding.encode(value.metadata),
                    value.metadata.isRecycled,
                    reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, old.metadata.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            if old.document.revision != value.document.revision {
                let payload = try TaskSnapshotCoding.encodeCanonicalDocument(value.document)
                try db.execute(sql: "UPDATE documents SET revision=?,payload=? WHERE library=? AND object=? AND revision=?",
                    arguments: [value.document.revision.rawValue.uuidString, payload,
                        reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, old.document.revision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
                try ContentRevisionHistory.reserve(value.document, payload: payload, in: db)
            }
        } else {
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'record')",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO records(library,object,revision,created_at,payload,recycled) VALUES (?,?,?,?,?,?)",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    value.metadata.reference.revision.rawValue.uuidString, value.metadata.createdAt.value.timeIntervalSinceReferenceDate,
                    RecordSnapshotCoding.encode(value.metadata), value.metadata.isRecycled])
            let payload = try TaskSnapshotCoding.encodeCanonicalDocument(value.document)
            try db.execute(sql: """
                INSERT INTO documents(library,object,kind,object_kind,task,record,revision,payload) VALUES (?,?,'record','record',NULL,?,?,?)
                """, arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, reference.object.rawValue.uuidString,
                                  value.document.revision.rawValue.uuidString, payload])
            try ContentRevisionHistory.reserve(value.document, payload: payload, in: db)
        }
        try ContentRevisionHistory.reserve(.record, object: reference, revision: value.metadata.reference.revision.rawValue.uuidString, in: db)
    }

    func resolveOrdinaryRecord(_ reference: CommitRequestRef, in db: Database) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        guard let record = try RecordRequestRecord.read(reference, in: db, scope: scope) else { return nil }
        if record.request.mutation.isHistoryEdit { return .rejected(.requestIdentityMismatch) }
        return record.outcome
    }

    func commitNewRecord(_ request: LocalRecordRequest, history: BusinessHistoryCommand? = nil, in db: Database,
                         didVerify: (RecordRequestRecord) -> Void = { _ in }) throws -> CommitOutcome<RecordAggregateSnapshot> {
        _ = try LifecycleEffect.record(request.mutation)
        try OCRStoreValidation.requireActiveSources(forTarget: request.reference, in: db, scope: scope)
        if request.mutation.isHistoryEdit {
            guard history?.reference == request.reference else { return .rejected(.invalidInput) }
        } else if history != nil { throw TaskPersistenceError.corruptRecord }
        let baseline: RecordAggregateSnapshot?
        if case .create = request.mutation {
            if let kind = try objectKind(request.mutation.target, in: db) {
                if kind != "record" { throw DocumentPersistenceError.wrongOwnerKind }
                throw TaskPersistenceError.duplicateIdentity
            }
            baseline = nil
        } else { baseline = try recordAggregate(request.mutation.target, in: db) }
        let change = try RecordAggregatePreparation.apply(request.mutation, current: baseline)
        if history != nil, let baseline { try validateRestoredReferences(from: baseline.document, to: change.snapshot.document, in: db) }
        if change.changed { try writeRecord(change.snapshot, replacing: baseline, in: db) }
        let record = RecordRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db, history: history)
        guard let stored = try RecordRequestRecord.read(request.reference, in: db, scope: scope), try record.matches(stored),
              let saved = try recordAggregate(request.mutation.target, in: db),
              try RecordSnapshotCoding.encode(saved) == RecordSnapshotCoding.encode(change.snapshot) else { throw TaskPersistenceError.corruptRecord }
        didVerify(stored)
        if let commit = record.commitID { return .committed(.init(request: request.reference, commit: commit, output: record.output)) }
        return record.outcome
    }
}
