import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct CollectionRequestRecord {
    let result: CollectionStoredResult
    var request: LocalCollectionRequest { result.request }
    var baseline: ManualCollectionSnapshot? { result.baseline }
    var output: ManualCollectionSnapshot { result.output }
    var commit: CommitID? { result.commitID }
    var outcome: CommitOutcome<ManualCollectionSnapshot> { result.outcome }
    init(request: LocalCollectionRequest, baseline: ManualCollectionSnapshot?, change: PreparedCollectionChange) throws {
        result = try .init(request: request, baseline: baseline, output: change.snapshot,
                           commitID: change.changed ? .init(rawValue: UUID()) : nil)
    }
    init(row: Row, scope: LibraryScope, knownOutput: ManualCollectionSnapshot? = nil) throws {
        do {
            let request = try CollectionSnapshotCoding.request(from: row["input"])
            try LifecycleEffect.verifyRecorded(LifecycleEffect.collection(request.mutation))
            let baseline = try (row["baseline"] as Data?).map { try CollectionSnapshotCoding.snapshot(from: $0) }
            let output = try knownOutput ?? CollectionSnapshotCoding.snapshot(from: row["output"])
            let commit: CommitID?
            if let text = row["commit_id"] as String? {
                guard let uuid = UUID(uuidString: text), uuid.uuidString == text else { throw TaskPersistenceError.corruptRecord }
                commit = .init(rawValue: uuid)
            } else { commit = nil }
            guard row["kind"] as String == "collection", request.reference.library == scope.library,
                  request.mutation.target.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
                  row["request"] as String == request.reference.request.rawValue.uuidString,
                  row["invocation"] as String == request.reference.invocation.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            result = try .init(request: request, baseline: baseline, output: output, commitID: commit)
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]) else { return nil }
        return try .init(row: row, scope: scope)
    }
    static func hasCommittedRevision(_ ref: ObjectRevisionRef, in db: Database) throws -> Bool {
        let outputs = try Data.fetchCursor(db, sql: "SELECT output FROM requests WHERE library=? AND kind='collection' AND commit_id IS NOT NULL",
            arguments: [ref.object.library.rawValue.uuidString])
        while let output = try outputs.next() {
            if try CollectionSnapshotCoding.snapshot(from: output).reference == ref { return true }
        }
        return false
    }
    static func committed(for objects: Set<ObjectRef>, in db: Database, scope: LibraryScope) throws -> [ObjectRef: [CollectionStoredResult]] {
        guard !objects.isEmpty else { return [:] }
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM requests WHERE library=? AND kind='collection' AND commit_id IS NOT NULL",
            arguments: [scope.library.rawValue.uuidString])
        var history: [ObjectRef: [CollectionStoredResult]] = [:]
        while let row = try rows.next() {
            let output = try CollectionSnapshotCoding.snapshot(from: row["output"])
            let object = output.reference.object
            if objects.contains(object) { history[object, default: []].append(try Self(row: row, scope: scope, knownOutput: output).result) }
        }
        return history
    }
    func insert(in db: Database, history: BusinessHistoryCommand? = nil) throws {
        try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'collection',?,?,?,?)",
            arguments: [request.reference.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString,
                request.reference.request.rawValue.uuidString, try CollectionSnapshotCoding.encode(request),
                try baseline.map(CollectionSnapshotCoding.encode), try CollectionSnapshotCoding.encode(output), commit?.rawValue.uuidString])
        try BusinessEffectLedger.recordCollection(self, command: history, in: db)
    }
}
