import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

extension BookmarkOfflineRows {
    static func validateAll(_ db: Database, scope: LibraryScope, bookmarks: [ObjectRef: [BookmarkStoredResult]],
                            cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM bookmark_offline_jobs")
        while let row = try cursor.next() {
            try cancellation?.check()
            let value = try Self(row, scope: scope), intent = value.intent
            let history = bookmarks[intent.version.object] ?? []
            guard history.contains(where: { $0.commitID != nil && $0.output == intent.source }),
                  try LocalRequestLedger.kind(intent.request, in: db) == .bookmarkOffline else { throw TaskPersistenceError.corruptRecord }
            try value.validateVersion(in: db)
            try value.validateAssets(in: db, scope: scope, cancellation: cancellation)
        }
        let ranges = try Row.fetchAll(db, sql: """
            SELECT MIN(ordinal) AS first, MAX(ordinal) AS last, COUNT(*) AS count
            FROM bookmark_offline_versions GROUP BY library,bookmark
            """)
        for row in ranges {
            try cancellation?.check()
            guard row["first"] as Int == 1, row["last"] as Int == row["count"] as Int else { throw TaskPersistenceError.corruptRecord }
        }
    }

    private func validateVersion(in db: Database) throws {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM bookmark_offline_versions WHERE library=? AND job_invocation=? AND job_request=?",
            arguments: Self.key(intent.request))
        guard let row else {
            guard commit == nil else { throw TaskPersistenceError.corruptRecord }
            return
        }
        guard commit != nil, let preparation,
              row["bookmark"] as String == intent.version.object.object.rawValue.uuidString,
              row["version"] as String == intent.version.contentRevision.rawValue.uuidString,
              try BookmarkOfflineCoding.snapshot(row["payload"]) == preparation.snapshot else { throw TaskPersistenceError.corruptRecord }
    }

    private func validateAssets(in db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM bookmark_offline_assets WHERE library=? AND job_invocation=? AND job_request=? ORDER BY ordinal",
            arguments: Self.key(intent.request))
        let expected = preparation?.assets ?? []
        guard expected.count == rows.count else { throw TaskPersistenceError.corruptRecord }
        for (ordinal, pair) in zip(rows, expected).enumerated() {
            try cancellation?.check()
            let (row, request) = pair
            let object = request.mutation.target
            guard row["ordinal"] as Int == ordinal, row["object"] as String == object.object.rawValue.uuidString,
                  row["request"] as String == request.reference.request.rawValue.uuidString,
                  row["invocation"] as String == request.reference.invocation.rawValue.uuidString,
                  try ResourceSnapshotCoding.request(from: row["payload"]) == request else { throw TaskPersistenceError.corruptRecord }
            if commit == nil { try validateUnpublishedAsset(request, in: db) }
            else {
                guard let stored = try ResourceRequestRecord.read(request.reference, in: db, scope: scope), stored.commitID != nil,
                      stored.request == request, case .create(let resource) = request.mutation,
                      stored.output == resource else { throw TaskPersistenceError.corruptRecord }
            }
        }
    }

    private func validateUnpublishedAsset(_ request: LocalResourceRequest, in db: Database) throws {
        let object = request.mutation.target
        let result = try Row.fetchOne(db, sql: "SELECT 1 FROM objects WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
        guard result == nil, try !BookmarkStoreRows.isReserved(object, in: db),
              try LocalRequestLedger.recordedKind(request.reference, in: db) == nil,
              try !Self.jobReserved(request.reference, in: db),
              try !LocalRequestLedger.hasPreparedOrigin(request.reference, in: db) else { throw TaskPersistenceError.corruptRecord }
    }
}
