import ApplicationCore
import CoreContracts
import GRDB
import TaskStoreCoding

struct TaskDefinitionRequestRecord {
    let request: TaskDefinitionRequest
    let baseline: TaskDefinitionContent
    let output: TaskDefinitionContent
    let commit: CommitID?

    init(request: TaskDefinitionRequest, baseline: TaskDefinitionContent, output: TaskDefinitionContent, commit: CommitID?) {
        self.request = request; self.baseline = baseline; self.output = output; self.commit = commit
    }

    init(_ row: Row, scope: LibraryScope) throws {
        let request = try TaskDefinitionCoding.request(from: row["input"])
        let baseline = try TaskDefinitionCoding.content(from: row["baseline"])
        let output = try TaskDefinitionCoding.content(from: row["output"])
        let ref = request.reference
        let commit = try (row["commit_id"] as String?).map { try CommitID(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString, row["kind"] as String == LocalRequestKind.taskDefinitionEdit.rawValue,
              row["capture_parent"] as String? == nil, (commit != nil) == (baseline != output),
              try TaskDefinitionPreparation.apply(request.edit, to: baseline) == output else { throw TaskPersistenceError.corruptRecord }
        self.init(request: request, baseline: baseline, output: output, commit: commit)
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE kind='taskDefinitionEdit' AND library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString])
        return try row.map { try .init($0, scope: scope) }
    }

    var outcome: CommitOutcome<TaskDefinitionContent> {
        if let commit { return .alreadyCommitted(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    func insert(in db: Database, history: BusinessHistoryCommand?) throws {
        let ref = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id)
            VALUES (?,?,?,'taskDefinitionEdit',?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                TaskDefinitionCoding.encode(request), TaskDefinitionCoding.encode(baseline), TaskDefinitionCoding.encode(output),
                commit?.rawValue.uuidString])
        try BusinessEffectLedger.recordTaskDefinition(self, command: history, in: db)
    }

    func validateRoots(in db: Database) throws {
        for value in [baseline, output] {
            try ContentRevisionHistory.require(.definition, metadata: value.definition.reference, document: value.document, in: db)
        }
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE library=? AND object=?",
            arguments: [request.reference.library.rawValue.uuidString, request.edit.expected.object.object.rawValue.uuidString]) != nil else {
            throw TaskPersistenceError.corruptRecord
        }
    }
}
