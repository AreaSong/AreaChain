import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskGroupRequestRecord {
    let request: TaskGroupRequest
    let baseline: [TaskAggregateSnapshot]
    let output: TaskGroupResult
    let commit: CommitID?
    let inputBytes: Data
    let observedHead: Int64

    var outcome: CommitOutcome<TaskGroupResult> {
        if let commit { return .alreadyCommitted(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(request: TaskGroupRequest, baseline: [TaskAggregateSnapshot], output: TaskGroupResult, observedHead: Int64) throws {
        self.request = request; self.baseline = baseline; self.output = output
        self.observedHead = observedHead
        commit = output.changed.isEmpty ? nil : .init(rawValue: UUID())
        inputBytes = try TaskGroupCoding.encode(request)
        try validate()
    }

    init(_ row: Row, scope: LibraryScope) throws {
        inputBytes = row["input"]
        request = try TaskGroupCoding.request(from: inputBytes)
        baseline = try TaskGroupCoding.baselines(from: row["baseline"])
        output = try TaskGroupCoding.result(from: row["output"])
        guard let head = row["observed_business_head"] as Int64?, head >= 0 else { throw TaskPersistenceError.corruptRecord }
        observedHead = head
        commit = try (row["commit_id"] as String?).map { try .init(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        try Self.checkRow(row, kind: .taskGroup, reference: request.reference, scope: scope)
        try validate()
    }

    private func validate() throws {
        let plan: PreparedGroupCompletion
        do { plan = try request.prepared() }
        catch { throw TaskPersistenceError.corruptRecord }
        let changes = plan.preview.result.members.compactMap { member -> (TaskOccurrence, TaskOccurrence)? in
            if case .changed(let before, let after) = member { return (before, after) }; return nil
        }
        let retained = plan.preview.result.members.compactMap { member -> TaskOccurrence? in
            if case .retained(let value, _) = member { return value }; return nil
        }
        guard output.root == request.snapshot.root, (commit != nil) == !changes.isEmpty,
              output.retained == retained, baseline.map(\.occurrence) == changes.map(\.0),
              output.changed.map(\.occurrence) == changes.map(\.1) else { throw TaskPersistenceError.corruptRecord }
        let nodes = Dictionary(uniqueKeysWithValues: request.snapshot.nodes.map { ($0.occurrence.reference, $0) })
        for (before, after) in zip(baseline, output.changed) {
            let expected = try TaskAggregateSnapshot(definition: before.definition, occurrence: after.occurrence, document: before.document)
            guard let node = nodes[before.occurrence.reference],
                  before.definition.kind == .oneTime, !before.definition.isRecycled, before.definition.lifecycle == node.lifecycle,
                  try TaskAggregateCoding.encode(expected) == TaskAggregateCoding.encode(after) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    func insert(in db: Database) throws {
        let ref = request.reference
        let rawBaseline = try TaskGroupCoding.encodeBaselines(baseline)
        let rawOutput = try TaskGroupCoding.encode(output)
        try Self.insertRow(ref, kind: .taskGroup, input: inputBytes, baseline: rawBaseline, output: rawOutput, commit: commit,
            observedHead: observedHead, in: db)
        if let commit { try BusinessEffectLedger.recordTaskGroup(root: output.root.task, request: ref, commit: commit, in: db) }
        guard let saved = try Self.read(ref, in: db, scope: .init(library: ref.library)), saved.inputBytes == inputBytes,
              try TaskGroupCoding.encodeBaselines(saved.baseline) == rawBaseline,
              try TaskGroupCoding.encode(saved.output) == rawOutput, saved.commit == commit,
              saved.observedHead == observedHead else { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try row(ref, in: db) else { return nil }
        return try .init(row, scope: scope)
    }

    static func row(_ ref: CommitRequestRef, in db: Database) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
    }

    static func checkRow(_ row: Row, kind: LocalRequestKind, reference: CommitRequestRef, scope: LibraryScope) throws {
        guard reference.library == scope.library, row["kind"] as String == kind.rawValue,
              row["library"] as String == reference.library.rawValue.uuidString,
              row["invocation"] as String == reference.invocation.rawValue.uuidString,
              row["request"] as String == reference.request.rawValue.uuidString,
              (row["capture_parent"] as String?) == nil else { throw TaskPersistenceError.corruptRecord }
    }

    static func insertRow(_ ref: CommitRequestRef, kind: LocalRequestKind, input: Data, baseline: Data, output: Data,
                          commit: CommitID?, observedHead: Int64? = nil, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id,observed_business_head)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                kind.rawValue, input, baseline, output, commit?.rawValue.uuidString, observedHead])
    }
}
