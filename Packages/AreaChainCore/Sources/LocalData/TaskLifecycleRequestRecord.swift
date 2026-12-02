import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskLifecycleRequestRecord {
    let request: TaskLifecycleRequest
    let baseline: TaskDefinitionContent
    let output: TaskDefinitionContent
    let commit: CommitID

    init(request: TaskLifecycleRequest, baseline: TaskDefinitionContent, output: TaskDefinitionContent, commit: CommitID) {
        self.request = request
        self.baseline = baseline
        self.output = output
        self.commit = commit
    }

    init(row: Row, scope: LibraryScope) throws {
        let input: Data = row["input"]
        let stored = try JSONDecoder().decode(StoredTaskLifecycleRequest.self, from: input)
        let request = try stored.request(in: scope.library)
        let baseline = try TaskDefinitionCoding.content(from: row["baseline"])
        let output = try TaskDefinitionCoding.content(from: row["output"])
        let ref = request.reference
        guard row["kind"] as String == LocalRequestKind.taskLifecycle.rawValue,
              row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString,
              row["capture_parent"] as String? == nil, try stored.data() == input,
              try request.applying(to: baseline) == output, let commit: String = row["commit_id"] else {
            throw TaskPersistenceError.corruptRecord
        }
        self.init(request: request, baseline: baseline, output: output, commit: try .init(validating: commit))
    }

    var outcome: CommitOutcome<TaskDefinitionContent> {
        .alreadyCommitted(.init(request: request.reference, commit: commit, output: output))
    }

    var kind: BusinessEffectKind { request.recycled ? .taskRecycle : .taskRestore }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: """
            SELECT * FROM requests WHERE kind='taskLifecycle' AND library=? AND invocation=? AND request=?
            """, arguments: BookmarkOfflineRows.key(reference))
        return try row.map { try .init(row: $0, scope: scope) }
    }

    func insert(in db: Database) throws {
        let ref = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id)
            VALUES (?,?,?,'taskLifecycle',?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                StoredTaskLifecycleRequest(request).data(), TaskDefinitionCoding.encode(baseline),
                TaskDefinitionCoding.encode(output), commit.rawValue.uuidString])
        try BusinessEffectLedger.recordTaskLifecycle(self, in: db)
    }

    func validateRoots(in db: Database) throws {
        for value in [baseline, output] {
            try ContentRevisionHistory.require(.definition, metadata: value.definition.reference, document: value.document, in: db)
        }
    }
}

private struct StoredTaskLifecycleRequest: Codable {
    let format: Int
    let invocation: String
    let request: String
    let object: String
    let expected: String
    let revision: String
    let recycled: Bool
    let effectiveAt: Double

    init(_ value: TaskLifecycleRequest) {
        format = 1
        invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
        object = value.expected.object.object.rawValue.uuidString
        expected = value.expected.revision.rawValue.uuidString
        revision = value.revision.rawValue.uuidString
        recycled = value.recycled
        effectiveAt = value.effectiveAt.value.timeIntervalSinceReferenceDate
    }

    func request(in library: LibraryID) throws -> TaskLifecycleRequest {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let target = try ObjectRef(library: library, object: .init(validating: object))
        return try .init(reference: .init(library: library, invocation: .init(validating: invocation), request: .init(validating: request)),
            expected: .init(object: target, revision: .init(validating: expected)), revision: .init(validating: revision),
            recycled: recycled, effectiveAt: Instant(Date(timeIntervalSinceReferenceDate: effectiveAt)))
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

struct TaskLifecycleReplay {
    private var heads: [ObjectRef: TaskDefinition.Lifecycle] = [:]

    mutating func advance(_ record: TaskLifecycleRequestRecord) throws {
        let object = record.request.expected.object
        guard heads[object] == record.baseline.definition.lifecycle,
              let next = record.output.definition.lifecycle else { throw TaskPersistenceError.corruptRecord }
        heads[object] = next
    }

    func require(_ object: ObjectRef, witness: ObjectRevision?) throws {
        guard heads[object]?.isRecycled != true, heads[object]?.revision == witness else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    func requireStructuralNode(_ object: ObjectRef, lifecycle: TaskDefinition.Lifecycle?) throws {
        guard heads[object] == lifecycle else { throw TaskPersistenceError.corruptRecord }
    }

    func validateCurrent(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        var remaining = heads
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM tasks")
        while let row = try rows.next() {
            try cancellation?.check()
            let object = try ObjectRef(library: scope.library, object: .init(validating: row["object"]))
            let definition = try TaskStoreRowValidation.definition(row, reference: object)
            guard remaining.removeValue(forKey: object) == definition.lifecycle else { throw TaskPersistenceError.corruptRecord }
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }
}
