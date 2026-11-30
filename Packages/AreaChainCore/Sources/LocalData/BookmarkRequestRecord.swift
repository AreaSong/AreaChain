import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum BookmarkRequestRecord {
    static func decode(_ row: Row, scope: LibraryScope) throws -> BookmarkStoredResult {
        do {
            let request = try BookmarkSnapshotCoding.request(from: row["input"])
            try LifecycleEffect.verifyRecorded(LifecycleEffect.bookmark(request.mutation))
            let baseline = try (row["baseline"] as Data?).map(BookmarkSnapshotCoding.snapshot(from:))
            let output = try BookmarkSnapshotCoding.snapshot(from: row["output"])
            let text: String? = row["commit_id"]
            let commit = try text.map { value -> CommitID in
                guard let id = UUID(uuidString: value), id.uuidString == value else { throw TaskPersistenceError.corruptRecord }
                return .init(rawValue: id)
            }
            let ref = request.reference
            guard ref.library == scope.library, row["kind"] as String == "bookmark",
                  row["library"] as String == ref.library.rawValue.uuidString,
                  row["invocation"] as String == ref.invocation.rawValue.uuidString,
                  row["request"] as String == ref.request.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            return try .init(request: request, baseline: baseline, output: output, commitID: commit)
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> BookmarkStoredResult? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=?",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString])
        else { return nil }
        return try decode(row, scope: scope)
    }

    static func insert(_ result: BookmarkStoredResult, in db: Database) throws {
        let reference = result.request.reference
        try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'bookmark',?,?,?,?)",
            arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString,
                        try BookmarkSnapshotCoding.encode(result.request), try result.baseline.map(BookmarkSnapshotCoding.encode),
                        try BookmarkSnapshotCoding.encode(result.output), result.commitID?.rawValue.uuidString])
        try BusinessEffectLedger.recordRequest(reference, kind: .bookmark, commit: result.commitID,
            lifecycle: LifecycleEffect.bookmark(result.request.mutation), in: db)
    }

    static func committed(in db: Database, scope: LibraryScope) throws -> [ObjectRef: [BookmarkStoredResult]] {
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM requests WHERE library=? AND kind='bookmark' AND commit_id IS NOT NULL",
            arguments: [scope.library.rawValue.uuidString])
        var history: [ObjectRef: [BookmarkStoredResult]] = [:]
        while let row = try rows.next() {
            let result = try decode(row, scope: scope)
            history[result.output.reference.object, default: []].append(result)
        }
        return history
    }

    static func hasCommittedRevision(_ reference: ObjectRevisionRef, in db: Database) throws -> Bool {
        let outputs = try Data.fetchCursor(db, sql: "SELECT output FROM requests WHERE library=? AND kind='bookmark' AND commit_id IS NOT NULL",
            arguments: [reference.object.library.rawValue.uuidString])
        while let raw = try outputs.next() {
            if try BookmarkSnapshotCoding.snapshot(from: raw).reference == reference { return true }
        }
        return false
    }

    static func lineage(current: BookmarkSnapshot, history: [BookmarkStoredResult]) -> ObjectRestorationLineage<BookmarkSnapshot>? {
        let steps = history.map { result in
            let restored = if case .setRecycled(let edit) = result.request.mutation { !edit.recycled } else { false }
            return ObjectRestorationStep(baseline: result.baseline, output: result.output, restored: restored)
        }
        return .init(current: current, steps: steps, reference: \.reference, recycled: \.isRecycled)
    }
}

enum BookmarkStoreRows {
    static func snapshot(_ row: Row, scope: LibraryScope) throws -> BookmarkSnapshot {
        do {
            let value = try BookmarkSnapshotCoding.snapshot(from: row["payload"])
            let ref = value.reference
            guard ref.object.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
                  row["object"] as String == ref.object.object.rawValue.uuidString, row["revision"] as String == ref.revision.rawValue.uuidString,
                  row["kind"] as String == "bookmark", row["recycled"] as Int == (value.isRecycled ? 1 : 0) else {
                throw TaskPersistenceError.corruptRecord
            }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ object: ObjectRef, in db: Database, scope: LibraryScope) throws -> BookmarkSnapshot? {
        try scope.validate(object)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM bookmarks WHERE library=? AND object=?",
            arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString]) else { return nil }
        return try snapshot(row, scope: scope)
    }

    static func isReserved(_ object: ObjectRef, in db: Database) throws -> Bool {
        if try LocalRequestLedger.clipboardRecordReserves(object, in: db) || FileImportBatchJournal.reserves(object, in: db) { return true }
        return try Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) != nil
    }

    static func validateHeads(_ history: [ObjectRef: [BookmarkStoredResult]], in db: Database, scope: LibraryScope,
                              cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM bookmarks")
        var seen: Set<ObjectRef> = []
        while let row = try rows.next() {
            try cancellation?.check()
            let value = try snapshot(row, scope: scope), object = value.reference.object
            guard let entries = history[object], hasValidHistory(value, entries),
                  try !isReserved(object, in: db) else { throw TaskPersistenceError.corruptRecord }
            seen.insert(object)
        }
        guard seen == Set(history.keys) else { throw TaskPersistenceError.corruptRecord }
    }

    private static func hasValidHistory(_ value: BookmarkSnapshot, _ entries: [BookmarkStoredResult]) -> Bool {
        let committed = entries.filter { $0.commitID != nil }
        guard BookmarkRequestRecord.lineage(current: value, history: committed) != nil else { return false }
        let versions = Dictionary(uniqueKeysWithValues: committed.map { ($0.output.reference, $0.output) })
        // 无变化回执仍须指向这条链上的真实前像，不能确认任意旧内容。
        return entries.allSatisfy { $0.commitID != nil || versions[$0.output.reference] == $0.output }
    }
}
