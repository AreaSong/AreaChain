import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 历史结果按原基线核对，不按当前对象重新执行；这里不是访问或抗篡改凭据。
struct TaskRequestRecord {
    let request: LocalTaskRequest
    let baseline: TaskAggregateSnapshot?
    let output: TaskAggregateSnapshot
    let commitID: CommitID?

    var outcome: CommitOutcome<TaskAggregateSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(request: LocalTaskRequest, baseline: TaskAggregateSnapshot?, change: PreparedLocalTaskChange) {
        self.request = request; self.baseline = baseline; output = change.snapshot
        commitID = change.changed ? .init(rawValue: UUID()) : nil
    }

    init(row: Row, scope: LibraryScope) throws {
        do {
            request = try TaskAggregateCoding.request(from: row["input"])
            baseline = try (row["baseline"] as Data?).map { try TaskAggregateCoding.snapshot(from: $0) }
            output = try TaskAggregateCoding.snapshot(from: row["output"])
            let commit: String? = row["commit_id"]
            if let commit {
                guard let id = UUID(uuidString: commit), id.uuidString == commit else { throw TaskPersistenceError.corruptRecord }
                commitID = .init(rawValue: id)
            } else { commitID = nil }
            let reference = request.reference
            guard row["kind"] as String == "task", reference.library == scope.library, request.mutation.target.task.library == scope.library,
                  row["library"] as String == reference.library.rawValue.uuidString,
                  row["invocation"] as String == reference.invocation.rawValue.uuidString,
                  row["request"] as String == reference.request.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            if let baseline {
                let selected = request.mutation.recurrenceSelection
                guard !baseline.definition.isRecycled,
                      selected.map({ $0.reference == request.mutation.target }) ?? true,
                      selected.map({ request.lifecycleRevision == nil || request.lifecycleRevision == $0.lifecycleRevision }) ?? true,
                      request.mutation.isHistoryEdit
                        ? request.lifecycleRevision == nil
                        : baseline.definition.lifecycle?.revision == (selected?.lifecycleRevision ?? request.lifecycleRevision) else {
                    throw TaskPersistenceError.corruptRecord
                }
            } else {
                guard request.lifecycleRevision == nil, output.definition.lifecycle == nil else { throw TaskPersistenceError.corruptRecord }
            }
            let prepared = try TaskAggregatePreparation.apply(request.mutation, current: baseline)
            guard prepared.changed == (commitID != nil),
                  try TaskAggregateCoding.encode(prepared.snapshot) == TaskAggregateCoding.encode(output) else {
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
        try TaskAggregateCoding.encode(request) == TaskAggregateCoding.encode(other.request) &&
            baseline.map { try TaskAggregateCoding.encode($0) } == other.baseline.map { try TaskAggregateCoding.encode($0) } &&
            TaskAggregateCoding.encode(output) == TaskAggregateCoding.encode(other.output) && commitID == other.commitID
    }

    func insert(in db: Database, history: BusinessHistoryCommand? = nil) throws {
        let reference = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library, invocation, request, kind, input, baseline, output, commit_id) VALUES (?, ?, ?, 'task', ?, ?, ?, ?)
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                              try TaskAggregateCoding.encode(request), try baseline.map { try TaskAggregateCoding.encode($0) },
                              try TaskAggregateCoding.encode(output), commitID?.rawValue.uuidString])
        try BusinessEffectLedger.recordTask(self, command: history, in: db)
    }
}
