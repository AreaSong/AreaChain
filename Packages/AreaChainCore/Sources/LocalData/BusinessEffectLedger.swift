import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum BusinessEffectLedger {
    static let schema = """
        CREATE TABLE business_effects (
            ordinal INTEGER PRIMARY KEY, library TEXT NOT NULL, kind TEXT NOT NULL, invocation TEXT, request TEXT, commit_id TEXT,
            object TEXT, revision TEXT, expected_head INTEGER, source INTEGER, expected_revision TEXT, occurred REAL,
            UNIQUE(library,invocation,request), UNIQUE(library,commit_id), FOREIGN KEY(library) REFERENCES store_scope(library))
        """

    static func recordRequest(_ ref: CommitRequestRef, kind: BusinessEffectKind, commit: CommitID?, in db: Database) throws {
        guard let commit else { return }
        if kind == .resource, try BookmarkOfflineRows.assetReserved(ref, in: db) { return }
        try insert(kind: kind, library: ref.library, request: ref, commit: commit, in: db)
    }

    static func recordCollection(_ record: CollectionRequestRecord, command: BusinessHistoryCommand?, in db: Database) throws {
        guard let commit = record.commit else {
            guard command == nil else { throw TaskPersistenceError.corruptRecord }
            return
        }
        let ref = record.request.reference
        if let command {
            guard ref == command.reference else { throw TaskPersistenceError.corruptRecord }
            let target = command.candidate.current
            try db.execute(sql: """
                INSERT INTO business_effects(library,kind,invocation,request,commit_id,object,revision,expected_head,source,expected_revision,occurred)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                """, arguments: [ref.library.rawValue.uuidString, command.direction.rawValue, ref.invocation.rawValue.uuidString,
                    ref.request.rawValue.uuidString, commit.rawValue.uuidString, target.object.object.rawValue.uuidString,
                    command.newRevision.rawValue.uuidString, command.candidate.head, command.candidate.source,
                    target.revision.rawValue.uuidString, command.time.value.timeIntervalSinceReferenceDate])
            try advance(db)
        } else {
            let kind: BusinessEffectKind = BusinessHistoryProjection.isRename(record) ? .collectionRename : .collection
            try recordRequest(ref, kind: kind, commit: commit, in: db)
        }
    }

    static func recordPrimitive(_ kind: BusinessEffectKind, object: ObjectRef, revision: String, in db: Database) throws {
        try insert(kind: kind, library: object.library, object: object, revision: revision, in: db)
    }

    static func recordOffline(_ version: ContentVersionRef, request: CommitRequestRef, commit: CommitID, in db: Database) throws {
        try insert(kind: .bookmarkOffline, library: request.library, request: request, commit: commit, object: version.object,
            revision: version.contentRevision.rawValue.uuidString, in: db)
    }

    private static func insert(kind: BusinessEffectKind, library: LibraryID, request: CommitRequestRef? = nil,
                               commit: CommitID? = nil, object: ObjectRef? = nil, revision: String? = nil, in db: Database) throws {
        try db.execute(sql: "INSERT INTO business_effects(library,kind,invocation,request,commit_id,object,revision) VALUES (?,?,?,?,?,?,?)",
            arguments: [library.rawValue.uuidString, kind.rawValue, request?.invocation.rawValue.uuidString, request?.request.rawValue.uuidString,
                commit?.rawValue.uuidString, object?.object.rawValue.uuidString, revision])
        try advance(db)
    }

    private static func advance(_ db: Database) throws {
        try db.execute(sql: "UPDATE store_scope SET business_head=? WHERE business_head+1=?",
            arguments: [db.lastInsertedRowID, db.lastInsertedRowID])
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> BusinessEffectRecord? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM business_effects WHERE library=? AND invocation=? AND request=?",
            arguments: BookmarkOfflineRows.key(reference))
        return try row.map { try BusinessEffectRecord($0, scope: scope) }
    }

    static func isUserRevision(_ mutation: LocalOCRMutation) -> Bool {
        if case .edit(let value) = mutation, case .revisePage = value.edit { return true }
        return false
    }

    static func project(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws -> BusinessHistoryProjection {
        var expected = try BusinessEffectProofs.read(db, scope: scope, cancellation: cancellation)
        var projection = BusinessHistoryProjection(), lastRequest: Int64 = 0
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM business_effects ORDER BY ordinal")
        while let row = try cursor.next() {
            try cancellation?.check()
            let fact = try BusinessEffectRecord(row, scope: scope)
            let collection = try expected.consume(fact, after: &lastRequest, in: db, scope: scope)
            try projection.append(fact, collection: collection)
        }
        guard expected.isEmpty, try Int.fetchOne(db, sql: "SELECT business_head FROM store_scope") == projection.count else {
            throw TaskPersistenceError.corruptRecord
        }
        try projection.validateCollectionHeads(db, scope: scope, cancellation: cancellation)
        return projection
    }
}
