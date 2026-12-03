import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import TaskStoreCoding

struct TaskParentHistoryRequestRecord {
    let command: TaskParentHistoryCommand
    let baseline: TaskParentAssignment
    let output: TaskParentAssignment
    let commit: CommitID
    let inputBytes: Data

    var step: TaskParentRelationStep { .init(baseline: baseline, output: output) }

    init(command: TaskParentHistoryCommand, baseline: TaskParentAssignment, output: TaskParentAssignment, commit: CommitID) throws {
        self.command = command; self.baseline = baseline; self.output = output; self.commit = commit
        inputBytes = try TaskParentHistoryCoding.encode(command)
        try validate()
    }

    init(_ row: Row, scope: LibraryScope) throws {
        inputBytes = row["input"]
        command = try TaskParentHistoryCoding.command(from: inputBytes)
        baseline = try TaskParentCoding.assignment(from: row["baseline"])
        output = try TaskParentCoding.assignment(from: row["output"])
        guard let id = row["commit_id"] as String? else { throw TaskPersistenceError.corruptRecord }
        commit = try .init(rawValue: ParentTopologyHistory.canonicalUUID(id))
        let ref = command.reference
        guard row["kind"] as String == LocalRequestKind.taskParentHistory.rawValue, scope.library == ref.library,
              row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString,
              (row["capture_parent"] as String?) == nil else { throw TaskPersistenceError.corruptRecord }
        try validate()
    }

    private func validate() throws {
        let target = command.candidate
        guard target.sourceRequest != command.reference, target.sourceCommit != commit, target.assignment == baseline,
              output.child == baseline.child, output.parent == target.destination, baseline.parent != output.parent,
              output.revision == command.newGraphRevision, output.revision != baseline.revision,
              target.childLifecycle?.isRecycled != true,
              baseline.parent != nil || target.parentLifecycle == nil,
              output.parent != nil || target.destinationLifecycle == nil else { throw TaskPersistenceError.corruptRecord }
    }

    func requireLifecycle(_ replay: TaskLifecycleReplay) throws {
        let target = command.candidate
        try replay.requireStructuralNode(baseline.child, lifecycle: target.childLifecycle)
        if let parent = baseline.parent { try replay.requireStructuralNode(parent, lifecycle: target.parentLifecycle) }
        if let destination = output.parent { try replay.requireStructuralNode(destination, lifecycle: target.destinationLifecycle) }
    }

    func insert(in db: Database) throws {
        let ref = command.reference
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id)
            VALUES (?,?,?,'taskParentHistory',?,?,?,?)
            """, arguments: BookmarkOfflineRows.key(ref) +
            [inputBytes, try TaskParentCoding.encode(baseline), try TaskParentCoding.encode(output), commit.rawValue.uuidString])
        try BusinessEffectLedger.recordTaskParentHistory(command, commit: commit, in: db)
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: BookmarkOfflineRows.key(ref))
        return try row.map { try .init($0, scope: scope) }
    }
}
