import ApplicationCore
import CoreContracts
import Foundation
import GRDB
import TaskStoreCoding

struct CollectionParentRequestRecord {
    let request: CollectionParentRequest
    let baseline: CollectionParentAssignment
    let output: CollectionParentAssignment
    let commit: CommitID?

    init(request: CollectionParentRequest, baseline: CollectionParentAssignment, output: CollectionParentAssignment, commit: CommitID?) throws {
        let library = request.reference.library, child = request.child.object, parent = request.parent?.object
        let changed = baseline.parent != parent
        guard child.library == library, parent.map({ $0.library == library }) ?? true,
              baseline.parent.map({ $0.library == library }) ?? true, parent != child,
              baseline.child == child, output.child == child, output.parent == parent,
              request.context.expectedRevision == baseline.revision,
              output.revision == (changed ? request.context.newRevision : baseline.revision),
              changed == (commit != nil), !changed || baseline.revision != output.revision else {
            throw TaskPersistenceError.corruptRecord
        }
        self.request = request
        self.baseline = baseline
        self.output = output
        self.commit = commit
    }

    init(_ row: Row, scope: LibraryScope) throws {
        let request = try CollectionParentCoding.request(from: row["input"]), ref = request.reference
        guard row["kind"] as String == "collectionParent", ref.library == scope.library,
              row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString,
              let baseline = row["baseline"] as Data? else { throw TaskPersistenceError.corruptRecord }
        try self.init(request: request, baseline: CollectionParentCoding.assignment(from: baseline),
            output: CollectionParentCoding.assignment(from: row["output"]),
            commit: (row["commit_id"] as String?).map { try .init(rawValue: ParentTopologyHistory.canonicalUUID($0)) })
    }

    var outcome: CommitOutcome<CollectionParentAssignment> {
        if let commit { return .alreadyCommitted(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    static func row(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString])
        return try row.map { try .init($0, scope: scope) }
    }

    func insert(in db: Database) throws {
        let ref = request.reference
        try db.execute(sql: """
            INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'collectionParent',?,?,?,?)
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString,
                try CollectionParentCoding.encode(request), try CollectionParentCoding.encode(baseline),
                try CollectionParentCoding.encode(output), commit?.rawValue.uuidString])
        try BusinessEffectLedger.recordRequest(ref, kind: .collectionParent, commit: commit, in: db)
    }
}
