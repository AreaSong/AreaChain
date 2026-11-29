import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 历史结果按原基线核对，不按当前对象重新执行；这里不是访问或抗篡改凭据。
struct OCRRequestRecord {
    let request: LocalOCRRequest
    let baseline: OCRJobSnapshot?
    let output: OCRJobSnapshot
    let commitID: CommitID?

    var outcome: CommitOutcome<OCRJobSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(request: LocalOCRRequest, baseline: OCRJobSnapshot?, change: (snapshot: OCRJobSnapshot, changed: Bool)) {
        self.request = request; self.baseline = baseline; output = change.snapshot
        commitID = change.changed ? .init(rawValue: UUID()) : nil
    }

    init(row: Row, scope: LibraryScope) throws {
        do {
            request = try OCRSnapshotCoding.request(from: row["input"])
            baseline = try (row["baseline"] as Data?).map { try OCRSnapshotCoding.snapshot(from: $0) }
            output = try OCRSnapshotCoding.snapshot(from: row["output"])
            let commit: String? = row["commit_id"]
            if let commit {
                guard let id = UUID(uuidString: commit), id.uuidString == commit else { throw TaskPersistenceError.corruptRecord }
                commitID = .init(rawValue: id)
            } else { commitID = nil }
            let reference = request.reference
            guard row["kind"] as String == "ocr", reference.library == scope.library, request.mutation.job.library == scope.library,
                  row["library"] as String == reference.library.rawValue.uuidString,
                  row["invocation"] as String == reference.invocation.rawValue.uuidString,
                  row["request"] as String == reference.request.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            let prepared = try OCRPreparation.apply(request.mutation, current: baseline)
            guard prepared.changed == (commitID != nil),
                  try OCRSnapshotCoding.encode(prepared.snapshot) == OCRSnapshotCoding.encode(output) else {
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
        try OCRSnapshotCoding.encode(request) == OCRSnapshotCoding.encode(other.request) &&
            baseline.map { try OCRSnapshotCoding.encode($0) } == other.baseline.map { try OCRSnapshotCoding.encode($0) } &&
            OCRSnapshotCoding.encode(output) == OCRSnapshotCoding.encode(other.output) && commitID == other.commitID
    }

    func insert(in db: Database) throws {
        let reference = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library, invocation, request, kind, input, baseline, output, commit_id) VALUES (?, ?, ?, 'ocr', ?, ?, ?, ?)
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                              try OCRSnapshotCoding.encode(request), try baseline.map { try OCRSnapshotCoding.encode($0) },
                              try OCRSnapshotCoding.encode(output), commitID?.rawValue.uuidString])
        if BusinessEffectLedger.isUserRevision(request.mutation) {
            try BusinessEffectLedger.recordRequest(reference, kind: .ocrRevision, commit: commitID, in: db)
        }
    }
}
