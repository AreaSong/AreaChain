import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct BookmarkOfflineRows {
    static let tables = ["bookmark_offline_jobs", "bookmark_offline_assets", "bookmark_offline_versions"]
    static let schema = [
        """
        CREATE TABLE bookmark_offline_jobs (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, bookmark TEXT NOT NULL,
            version TEXT NOT NULL, intent BLOB NOT NULL, prepared BLOB, commit_id TEXT,
            PRIMARY KEY(library,invocation,request), UNIQUE(library,bookmark,version), UNIQUE(library,commit_id),
            CHECK(commit_id IS NULL OR prepared IS NOT NULL),
            FOREIGN KEY(library,bookmark) REFERENCES bookmarks(library,object))
        """,
        """
        CREATE TABLE bookmark_offline_assets (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, object TEXT NOT NULL,
            job_invocation TEXT NOT NULL, job_request TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal >= 0), payload BLOB NOT NULL,
            PRIMARY KEY(library,invocation,request), UNIQUE(library,object), UNIQUE(library,job_invocation,job_request,ordinal),
            FOREIGN KEY(library,job_invocation,job_request) REFERENCES bookmark_offline_jobs(library,invocation,request))
        """,
        """
        CREATE TABLE bookmark_offline_versions (
            library TEXT NOT NULL, bookmark TEXT NOT NULL, version TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal > 0),
            job_invocation TEXT NOT NULL, job_request TEXT NOT NULL, payload BLOB NOT NULL,
            PRIMARY KEY(library,bookmark,version), UNIQUE(library,bookmark,ordinal), UNIQUE(library,job_invocation,job_request),
            FOREIGN KEY(library,bookmark,version) REFERENCES bookmark_offline_jobs(library,bookmark,version),
            FOREIGN KEY(library,job_invocation,job_request) REFERENCES bookmark_offline_jobs(library,invocation,request))
        """
    ]

    let intent: BookmarkOfflineIntent
    let preparation: BookmarkOfflinePreparation?
    let commit: CommitID?

    var journal: BookmarkOfflineJournal {
        guard let preparation else { return .awaitingContent(intent) }
        if let commit { return .published(preparation, commit) }
        return .prepared(preparation)
    }

    init(_ row: Row, scope: LibraryScope) throws {
        intent = try BookmarkOfflineCoding.intent(row["intent"])
        preparation = try (row["prepared"] as Data?).map(BookmarkOfflineCoding.preparation)
        commit = try (row["commit_id"] as String?).map { try .init(validating: $0) }
        let ref = intent.request, version = intent.version
        guard ref.library == scope.library, row["library"] as String == ref.library.rawValue.uuidString,
              row["invocation"] as String == ref.invocation.rawValue.uuidString,
              row["request"] as String == ref.request.rawValue.uuidString,
              row["bookmark"] as String == version.object.object.rawValue.uuidString, row["version"] as String == version.contentRevision.rawValue.uuidString,
              preparation.map({ $0.intent == intent }) ?? (commit == nil) else { throw TaskPersistenceError.corruptRecord }
    }

    static func key(_ reference: CommitRequestRef) -> StatementArguments {
        [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString, reference.request.rawValue.uuidString]
    }

    static func read(_ reference: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM bookmark_offline_jobs WHERE library=? AND invocation=? AND request=?",
            arguments: key(reference)) else { return nil }
        return try .init(row, scope: scope)
    }

    static func assetReserved(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM bookmark_offline_assets WHERE library=? AND invocation=? AND request=?",
            arguments: key(reference)) != nil
    }

    static func objectReserved(_ reference: ObjectRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM bookmark_offline_assets WHERE library=? AND object=?",
            arguments: [reference.library.rawValue.uuidString, reference.object.rawValue.uuidString]) != nil
    }

    static func jobReserved(_ reference: CommitRequestRef, in db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM bookmark_offline_jobs WHERE library=? AND invocation=? AND request=?",
            arguments: key(reference)) != nil
    }

    static func latest(_ object: ObjectRef, in db: Database) throws -> BookmarkOfflineSnapshot? {
        let bytes = try Data.fetchOne(db, sql: "SELECT payload FROM bookmark_offline_versions WHERE library=? AND bookmark=? ORDER BY ordinal DESC LIMIT 1",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
        return try bytes.map(BookmarkOfflineCoding.snapshot)
    }

    static func version(_ reference: ContentVersionRef, in db: Database) throws -> BookmarkOfflineSnapshot? {
        let bytes = try Data.fetchOne(db, sql: "SELECT payload FROM bookmark_offline_versions WHERE library=? AND bookmark=? AND version=?",
            arguments: [reference.object.library.rawValue.uuidString, reference.object.object.rawValue.uuidString,
                        reference.contentRevision.rawValue.uuidString])
        return try bytes.map(BookmarkOfflineCoding.snapshot)
    }
}
