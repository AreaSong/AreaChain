import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension TemporaryTaskStore {
    func writeRecord(_ value: RecordAggregateSnapshot, replacing old: RecordAggregateSnapshot?, in db: Database) throws {
        let reference = value.metadata.reference.object
        if let old {
            try db.execute(sql: "UPDATE records SET revision=?,payload=? WHERE library=? AND object=? AND revision=?",
                arguments: [value.metadata.reference.revision.rawValue.uuidString, RecordSnapshotCoding.encode(value.metadata),
                    reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, old.metadata.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            if old.document.revision != value.document.revision {
                try db.execute(sql: "UPDATE documents SET revision=?,payload=? WHERE library=? AND object=? AND revision=?",
                    arguments: [value.document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(value.document),
                        reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, old.document.revision.rawValue.uuidString])
                guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
            }
        } else {
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'record')",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO records(library,object,revision,created_at,payload) VALUES (?,?,?,?,?)",
                arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString,
                    value.metadata.reference.revision.rawValue.uuidString, value.metadata.createdAt.value.timeIntervalSinceReferenceDate,
                    RecordSnapshotCoding.encode(value.metadata)])
            try db.execute(sql: """
                INSERT INTO documents(library,object,kind,object_kind,task,record,revision,payload) VALUES (?,?,'record','record',NULL,?,?,?)
                """, arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString, reference.object.rawValue.uuidString,
                                  value.document.revision.rawValue.uuidString, TaskSnapshotCoding.encode(value.document)])
        }
    }

    func commitNewRecord(_ request: LocalRecordRequest, in db: Database) throws -> CommitOutcome<RecordAggregateSnapshot> {
        let baseline: RecordAggregateSnapshot?
        if case .create = request.mutation {
            if let kind = try objectKind(request.mutation.target, in: db) {
                if kind != "record" { throw DocumentPersistenceError.wrongOwnerKind }
                throw TaskPersistenceError.duplicateIdentity
            }
            baseline = nil
        } else { baseline = try recordAggregate(request.mutation.target, in: db) }
        let change = try RecordAggregatePreparation.apply(request.mutation, current: baseline)
        if change.changed { try writeRecord(change.snapshot, replacing: baseline, in: db) }
        let record = RecordRequestRecord(request: request, baseline: baseline, change: change)
        try record.insert(in: db)
        guard let stored = try RecordRequestRecord.read(request.reference, in: db, scope: scope), try record.matches(stored),
              let saved = try recordAggregate(request.mutation.target, in: db),
              try RecordSnapshotCoding.encode(saved) == RecordSnapshotCoding.encode(change.snapshot) else { throw TaskPersistenceError.corruptRecord }
        if let commit = record.commitID { return .committed(.init(request: request.reference, commit: commit, output: record.output)) }
        return record.outcome
    }
}
