import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 历史结果按原基线核对，不按当前对象重新执行；这里不是访问或抗篡改凭据。
struct ResourceRequestRecord {
    let request: LocalResourceRequest
    let baseline: ResourceSnapshot?
    let output: ResourceSnapshot
    let commitID: CommitID?

    var outcome: CommitOutcome<ResourceSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(request: LocalResourceRequest, baseline: ResourceSnapshot?, change: (snapshot: ResourceSnapshot, changed: Bool)) {
        self.request = request; self.baseline = baseline; output = change.snapshot
        commitID = change.changed ? .init(rawValue: UUID()) : nil
    }

    init(row: Row, scope: LibraryScope) throws {
        do {
            request = try ResourceSnapshotCoding.request(from: row["input"])
            try LifecycleEffect.verifyRecorded(LifecycleEffect.resource(request.mutation))
            baseline = try (row["baseline"] as Data?).map { try ResourceSnapshotCoding.snapshot(from: $0) }
            output = try ResourceSnapshotCoding.snapshot(from: row["output"])
            let commit: String? = row["commit_id"]
            if let commit {
                guard let id = UUID(uuidString: commit), id.uuidString == commit else { throw TaskPersistenceError.corruptRecord }
                commitID = .init(rawValue: id)
            } else { commitID = nil }
            let reference = request.reference
            guard row["kind"] as String == "resource", reference.library == scope.library, request.mutation.target.library == scope.library,
                  row["library"] as String == reference.library.rawValue.uuidString,
                  row["invocation"] as String == reference.invocation.rawValue.uuidString,
                  row["request"] as String == reference.request.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            let prepared = try ResourcePreparation.apply(request.mutation, current: baseline)
            guard prepared.changed == (commitID != nil),
                  try ResourceSnapshotCoding.encode(prepared.snapshot) == ResourceSnapshotCoding.encode(output) else {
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
        try ResourceSnapshotCoding.encode(request) == ResourceSnapshotCoding.encode(other.request) &&
            baseline.map { try ResourceSnapshotCoding.encode($0) } == other.baseline.map { try ResourceSnapshotCoding.encode($0) } &&
            ResourceSnapshotCoding.encode(output) == ResourceSnapshotCoding.encode(other.output) && commitID == other.commitID
    }

    func insert(in db: Database) throws {
        let reference = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library, invocation, request, kind, input, baseline, output, commit_id) VALUES (?, ?, ?, 'resource', ?, ?, ?, ?)
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                              try ResourceSnapshotCoding.encode(request), try baseline.map { try ResourceSnapshotCoding.encode($0) },
                              try ResourceSnapshotCoding.encode(output), commitID?.rawValue.uuidString])
        try BusinessEffectLedger.recordRequest(reference, kind: BusinessEffectLedger.resourceKind(self), commit: commitID,
            lifecycle: LifecycleEffect.resource(request.mutation), in: db)
    }
}
