import ApplicationCore
import CoreContracts
import GRDB
import TaskStoreCoding

struct TaskDefinitionRequestRecord {
    let request: TaskDefinitionRequest
    let baseline: TaskDefinitionContent
    let output: TaskDefinitionContent
    let commit: CommitID?
    let isOCROutput: Bool

    init(request: TaskDefinitionRequest, baseline: TaskDefinitionContent, output: TaskDefinitionContent, commit: CommitID?,
         isOCROutput: Bool = false) {
        self.request = request; self.baseline = baseline; self.output = output; self.commit = commit
        self.isOCROutput = isOCROutput
    }

    init(_ row: Row, scope: LibraryScope) throws {
        let request = try TaskDefinitionCoding.request(from: row["input"])
        let baseline = try TaskDefinitionCoding.content(from: row["baseline"])
        let output = try TaskDefinitionCoding.content(from: row["output"])
        let ref = request.reference
        let kind: String = row["kind"]
        let isOCROutput = kind == LocalRequestKind.ocrTaskDescription.rawValue
        let commit = try (row["commit_id"] as String?).map { try CommitID(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString, isOCROutput || kind == LocalRequestKind.taskDefinitionEdit.rawValue,
              row["capture_parent"] as String? == nil, (commit != nil) == (baseline != output),
              try TaskDefinitionPreparation.apply(request.edit, to: baseline) == output else { throw TaskPersistenceError.corruptRecord }
        if isOCROutput, commit == nil || baseline.definition != output.definition { throw TaskPersistenceError.corruptRecord }
        self.init(request: request, baseline: baseline, output: output, commit: commit, isOCROutput: isOCROutput)
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: """
            SELECT * FROM requests WHERE kind IN ('taskDefinitionEdit','ocrTaskDescription') AND library=? AND invocation=? AND request=?
            """,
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
            VALUES (?,?,?,?,?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                isOCROutput ? LocalRequestKind.ocrTaskDescription.rawValue : LocalRequestKind.taskDefinitionEdit.rawValue,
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
        let claim = try OCRTaskDescriptionClaim.read(request.reference, in: db)
        guard isOCROutput == (claim != nil) else { throw TaskPersistenceError.corruptRecord }
        if let claim {
            guard try claim.authorize(in: db, scope: .init(library: request.reference.library)) == request else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
}
