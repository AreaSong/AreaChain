import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import TaskStoreCoding

struct TaskParentRequestRecord {
    let request: TaskParentRequest
    let baseline: TaskParentAssignment
    let output: TaskParentAssignment
    let commit: CommitID?
    let observedHead: Int64?

    init(request: TaskParentRequest, baseline: TaskParentAssignment, output: TaskParentAssignment, commit: CommitID?,
         observedHead: Int64? = nil) throws {
        let changed = baseline.parent != request.parent
        guard baseline.child == request.child, baseline.revision == request.context.expectedRevision,
              output.child == request.child, output.parent == request.parent, changed == (commit != nil),
              output.revision == (changed ? request.context.newRevision : baseline.revision),
              !changed || output.revision != baseline.revision,
              (observedHead != nil) == (commit == nil), observedHead.map({ $0 >= 0 }) ?? true else {
            throw TaskPersistenceError.corruptRecord
        }
        self.request = request; self.baseline = baseline; self.output = output; self.commit = commit
        self.observedHead = observedHead
    }

    init(row: Row, scope: LibraryScope) throws {
        let request = try TaskParentCoding.request(from: row["input"])
        guard row["kind"] as String == "taskParent", request.reference.library == scope.library,
              row["library"] as String == scope.library.rawValue.uuidString,
              row["request"] as String == request.reference.request.rawValue.uuidString,
              row["invocation"] as String == request.reference.invocation.rawValue.uuidString,
              let baseline = row["baseline"] as Data? else { throw TaskPersistenceError.corruptRecord }
        try self.init(request: request, baseline: TaskParentCoding.assignment(from: baseline),
            output: TaskParentCoding.assignment(from: row["output"]),
            commit: (row["commit_id"] as String?).map { try .init(rawValue: TaskParentStore.uuid($0)) },
            observedHead: row["observed_business_head"])
    }

    var outcome: CommitOutcome<TaskParentAssignment> {
        if let commit { return .alreadyCommitted(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
        return try row.map { try .init(row: $0, scope: scope) }
    }

    func insert(in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id,observed_business_head)
            VALUES (?,?,?,'taskParent',?,?,?,?,?)
            """,
            arguments: [request.reference.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString,
                request.reference.request.rawValue.uuidString, try TaskParentCoding.encode(request),
                              try TaskParentCoding.encode(baseline), try TaskParentCoding.encode(output), commit?.rawValue.uuidString,
                              observedHead])
        try BusinessEffectLedger.recordRequest(request.reference, kind: .taskParent, commit: commit, in: db)
    }
}
