import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 历史结果按原基线核对，不按当前对象重新执行；这里不是访问或抗篡改凭据。
struct RecordRequestRecord {
    let request: LocalRecordRequest
    let baseline: RecordAggregateSnapshot?
    let output: RecordAggregateSnapshot
    let commitID: CommitID?

    var outcome: CommitOutcome<RecordAggregateSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(request: LocalRecordRequest, baseline: RecordAggregateSnapshot?, change: PreparedRecordChange) {
        self.request = request; self.baseline = baseline; output = change.snapshot
        commitID = change.changed ? .init(rawValue: UUID()) : nil
    }

    init(row: Row, scope: LibraryScope) throws {
        do {
            request = try RecordSnapshotCoding.request(from: row["input"])
            try LifecycleEffect.verifyRecorded(LifecycleEffect.record(request.mutation))
            baseline = try (row["baseline"] as Data?).map { try RecordSnapshotCoding.snapshot(from: $0) }
            output = try RecordSnapshotCoding.snapshot(from: row["output"])
            let commit: String? = row["commit_id"]
            if let commit {
                guard let id = UUID(uuidString: commit), id.uuidString == commit else { throw TaskPersistenceError.corruptRecord }
                commitID = .init(rawValue: id)
            } else { commitID = nil }
            let reference = request.reference
            guard row["kind"] as String == "record", reference.library == scope.library, request.mutation.target.library == scope.library,
                  row["library"] as String == reference.library.rawValue.uuidString,
                  row["invocation"] as String == reference.invocation.rawValue.uuidString,
                  row["request"] as String == reference.request.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            let prepared = try RecordAggregatePreparation.apply(request.mutation, current: baseline)
            guard prepared.changed == (commitID != nil),
                  try RecordSnapshotCoding.encode(prepared.snapshot) == RecordSnapshotCoding.encode(output) else {
                throw TaskPersistenceError.corruptRecord
            }
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library = ? AND invocation = ? AND request = ?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]) else {
            return nil
        }
        return try Self(row: row, scope: scope)
    }

    func matches(_ other: Self) throws -> Bool {
        try RecordSnapshotCoding.encode(request) == RecordSnapshotCoding.encode(other.request) &&
            baseline.map { try RecordSnapshotCoding.encode($0) } == other.baseline.map { try RecordSnapshotCoding.encode($0) } &&
            RecordSnapshotCoding.encode(output) == RecordSnapshotCoding.encode(other.output) && commitID == other.commitID
    }

    func insert(in db: Database, history: BusinessHistoryCommand? = nil) throws {
        let reference = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library, invocation, request, kind, input, baseline, output, commit_id) VALUES (?, ?, ?, 'record', ?, ?, ?, ?)
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                              try RecordSnapshotCoding.encode(request), try baseline.map { try RecordSnapshotCoding.encode($0) },
                              try RecordSnapshotCoding.encode(output), commitID?.rawValue.uuidString])
        try BusinessEffectLedger.recordRecord(self, command: history, in: db)
    }
}
