import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct BookmarkOfflineLocalStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState
    let bytes: ResourceByteStore
    var scope: LibraryScope { store.scope }

    func begin(_ intent: BookmarkOfflineIntent) throws -> BookmarkOfflineJournal {
        try requireScope(intent.request)
        return try write { db in
            if let existing = try row(intent.request, in: db) {
                guard existing.intent == intent else { throw BookmarkOfflineError.invalidRequest }
                return existing.journal
            }
            guard try LocalRequestLedger.kind(intent.request, in: db) == nil else { throw BookmarkOfflineError.invalidRequest }
            try requireCurrent(intent.source, in: db)
            let version = intent.version
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM bookmark_offline_jobs WHERE library=? AND bookmark=? AND version=?",
                arguments: [scope.library.rawValue.uuidString, version.object.object.rawValue.uuidString,
                    version.contentRevision.rawValue.uuidString]) == nil else { throw BookmarkOfflineError.invalidRequest }
            try db.execute(sql: "INSERT INTO bookmark_offline_jobs(library,invocation,request,bookmark,version,intent) VALUES (?,?,?,?,?,?)",
                arguments: BookmarkOfflineRows.key(intent.request) + [version.object.object.rawValue.uuidString,
                    version.contentRevision.rawValue.uuidString, try BookmarkOfflineCoding.encode(intent)])
            return .awaitingContent(intent)
        }
    }

    func prepare(_ preparation: BookmarkOfflinePreparation) throws -> BookmarkOfflineJournal {
        let intent = preparation.intent
        try requireScope(intent.request)
        return try write { db in
            guard let existing = try row(intent.request, in: db), existing.intent == intent else { throw BookmarkOfflineError.invalidRequest }
            if let sealed = existing.preparation {
                guard sealed == preparation else { throw BookmarkOfflineError.invalidRequest }
                if existing.commit == nil { try verifyPreparedBytes(sealed) }
                return existing.journal
            }
            try bindAssets(preparation, in: db)
            try db.execute(sql: "UPDATE bookmark_offline_jobs SET prepared=? WHERE library=? AND invocation=? AND request=? AND prepared IS NULL",
                arguments: [try BookmarkOfflineCoding.encode(preparation)] + BookmarkOfflineRows.key(intent.request))
            guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
            return .prepared(preparation)
        }
    }

    func publish(_ request: CommitRequestRef) throws -> CommitOutcome<BookmarkOfflineSnapshot> {
        guard request.library == scope.library else { return .rejected(.scopeMismatch) }
        var attemptingCommit = false
        do {
            return try write(beforeCommit: { attemptingCommit = true }) { db in
                guard let existing = try row(request, in: db), let preparation = existing.preparation else {
                    throw BookmarkOfflineError.missingPreparation
                }
                if let commit = existing.commit {
                    return .alreadyCommitted(.init(request: request, commit: commit, output: preparation.snapshot))
                }
                try requireCurrent(existing.intent.source, in: db)
                for asset in preparation.assets {
                    guard case .committed = try store.commitNewResource(asset, bytes: bytes, in: db) else {
                        throw BookmarkOfflineError.unavailableImage
                    }
                }
                let commit = CommitID(rawValue: UUID())
                try insertVersion(preparation.snapshot, request: request, commit: commit, in: db)
                try BusinessEffectLedger.recordOffline(preparation.snapshot.version, request: request, commit: commit, in: db)
                return .committed(.init(request: request, commit: commit, output: preparation.snapshot))
            }
        } catch {
            if attemptingCommit { return .indeterminate(request) }
            switch error {
            case BookmarkOfflineError.staleBookmark: return .rejected(.expectedStateMismatch)
            case BookmarkOfflineError.missingPreparation: return .rejected(.invalidInput)
            default: throw error
            }
        }
    }

    func result(_ reference: CommitRequestRef) throws -> BookmarkOfflineJournal? {
        try requireScope(reference)
        return try read { db in
            if let kind = try LocalRequestLedger.kind(reference, in: db), kind != .bookmarkOffline {
                throw BookmarkOfflineError.invalidRequest
            }
            return try row(reference, in: db)?.journal
        }
    }

    func requests(_ bookmark: ObjectRef) throws -> [CommitRequestRef] {
        try scope.validate(bookmark)
        return try read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM bookmark_offline_jobs WHERE library=? AND bookmark=? AND commit_id IS NULL ORDER BY request",
                arguments: [scope.library.rawValue.uuidString, bookmark.object.rawValue.uuidString])
            return try rows.map { try BookmarkOfflineRows($0, scope: scope).intent.request }
        }
    }

    func version(_ reference: ContentVersionRef) throws -> BookmarkOfflineSnapshot? {
        try scope.validate(reference.object)
        return try read { try BookmarkOfflineRows.version(reference, in: $0) }
    }

    func request(for version: ContentVersionRef) throws -> CommitRequestRef? {
        try scope.validate(version.object)
        return try read { db in
            guard let row = try Row.fetchOne(db,
                sql: "SELECT job_invocation,job_request FROM bookmark_offline_versions WHERE library=? AND bookmark=? AND version=?",
                arguments: [scope.library.rawValue.uuidString, version.object.object.rawValue.uuidString,
                            version.contentRevision.rawValue.uuidString]) else { return nil }
            return try .init(library: scope.library, invocation: .init(validating: row["job_invocation"]), request: .init(validating: row["job_request"]))
        }
    }

    func list(_ object: ObjectRef, limit: Int, after: ContentRevision?) throws -> BookmarkOfflinePage {
        try scope.validate(object)
        guard (1...100).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        let identity: StatementArguments = [scope.library.rawValue.uuidString, object.object.rawValue.uuidString]
        return try read { db in
            let ceiling: Int64
            if let after {
                guard let ordinal = try Int64.fetchOne(db,
                    sql: "SELECT ordinal FROM bookmark_offline_versions WHERE library=? AND bookmark=? AND version=?",
                    arguments: identity + [after.rawValue.uuidString]) else { throw BookmarkOfflineError.invalidRequest }
                ceiling = ordinal
            } else { ceiling = .max }
            let rows = try Data.fetchAll(db,
                sql: "SELECT payload FROM bookmark_offline_versions WHERE library=? AND bookmark=? AND ordinal<? ORDER BY ordinal DESC LIMIT ?",
                arguments: identity + [ceiling, limit + 1])
            let values = try rows.prefix(limit).map(BookmarkOfflineCoding.snapshot)
            return .init(versions: values, next: rows.count > limit ? values.last?.version.contentRevision : nil)
        }
    }

    private func bindAssets(_ preparation: BookmarkOfflinePreparation, in db: Database) throws {
        try verifyPreparedBytes(preparation)
        let parent = preparation.intent.request
        for (ordinal, child) in preparation.assets.enumerated() {
            let object = child.mutation.target
            guard try LocalRequestLedger.kind(child.reference, in: db) == nil,
                  try store.objectKind(object, in: db) == nil,
                  try !BookmarkStoreRows.isReserved(object, in: db),
                  try !BookmarkOfflineRows.objectReserved(object, in: db) else { throw BookmarkOfflineError.invalidRequest }
            try db.execute(sql: """
                INSERT INTO bookmark_offline_assets(library,invocation,request,object,job_invocation,job_request,ordinal,payload)
                VALUES (?,?,?,?,?,?,?,?)
                """, arguments: BookmarkOfflineRows.key(child.reference) + [object.object.rawValue.uuidString,
                    parent.invocation.rawValue.uuidString, parent.request.rawValue.uuidString, ordinal, try ResourceSnapshotCoding.encode(child)])
        }
    }

    private func verifyPreparedBytes(_ entry: BookmarkOfflinePreparation) throws {
        for asset in entry.assets {
            guard case .create(let resource) = asset.mutation else { throw BookmarkOfflineError.invalidRequest }
            try bytes.validateStage(resource.content, request: asset.reference)
        }
    }

    private func insertVersion(_ snapshot: BookmarkOfflineSnapshot, request: CommitRequestRef, commit: CommitID, in db: Database) throws {
        let version = snapshot.version, library = scope.library.rawValue.uuidString, object = version.object.object.rawValue.uuidString
        let ordinal = try Int64.fetchOne(db, sql: "SELECT coalesce(max(ordinal),0) FROM bookmark_offline_versions WHERE library=? AND bookmark=?",
            arguments: [library, object]) ?? 0
        guard ordinal < Int64.max else { throw BookmarkOfflineError.invalidRequest }
        try db.execute(sql: """
            INSERT INTO bookmark_offline_versions(library,bookmark,version,ordinal,job_invocation,job_request,payload)
            VALUES (?,?,?,?,?,?,?)
            """, arguments: [library, object, version.contentRevision.rawValue.uuidString, ordinal + 1, request.invocation.rawValue.uuidString,
                request.request.rawValue.uuidString, try BookmarkOfflineCoding.encode(snapshot)])
        try db.execute(sql: "UPDATE bookmark_offline_jobs SET commit_id=? WHERE library=? AND invocation=? AND request=? AND commit_id IS NULL",
            arguments: [commit.rawValue.uuidString] + BookmarkOfflineRows.key(request))
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    private func requireCurrent(_ value: BookmarkSnapshot, in db: Database) throws {
        guard try BookmarkStoreRows.read(value.reference.object, in: db, scope: scope) == value else {
            throw BookmarkOfflineError.staleBookmark
        }
    }

    private func requireScope(_ reference: CommitRequestRef) throws {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
    }

    private func row(_ reference: CommitRequestRef, in db: Database) throws -> BookmarkOfflineRows? {
        try BookmarkOfflineRows.read(reference, in: db, scope: scope)
    }

    private func read<Value: Sendable>(_ body: (Database) throws -> Value) throws -> Value {
        try queue.read { db in
            try store.validateAggregateRead(db)
            return try body(db)
        }
    }

    private func write<Value>(beforeCommit: () -> Void = {}, _ body: (Database) throws -> Value) throws -> Value {
        try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var output: Value?, stamp: WriteAuditStamp?
            try db.inTransaction(.immediate) {
                try store.validateAggregateRead(db)
                audit.didFullAudit()
                output = try body(db)
                try store.validateAggregateRead(db)
                audit.didFullAudit()
                stamp = try WriteAuditStamp.capture(db)
                beforeCommit()
                return .commit
            }
            audit.committed(stamp)
            guard let output else { throw TaskPersistenceError.corruptRecord }
            return output
        }
    }
}

extension TemporaryTaskStore: BookmarkOfflinePersistencePort {
    public func beginBookmarkOffline(_ input: BookmarkOfflineIntent) throws -> BookmarkOfflineJournal { try bookmarkOfflineStore.begin(input) }
    public func prepareBookmarkOffline(_ preparation: BookmarkOfflinePreparation) throws -> BookmarkOfflineJournal {
        try bookmarkOfflineStore.prepare(preparation)
    }
    public func publishBookmarkOffline(_ request: CommitRequestRef) throws -> CommitOutcome<BookmarkOfflineSnapshot> {
        try bookmarkOfflineStore.publish(request)
    }
    public func readBookmarkOfflineJournal(_ request: CommitRequestRef) throws -> BookmarkOfflineJournal? { try bookmarkOfflineStore.result(request) }
    public func bookmarkOfflineRequests(for bookmark: ObjectRef) throws -> [CommitRequestRef] { try bookmarkOfflineStore.requests(bookmark) }
    public func readBookmarkOffline(_ version: ContentVersionRef) throws -> BookmarkOfflineSnapshot? { try bookmarkOfflineStore.version(version) }
    public func requestForBookmarkOfflineVersion(_ version: ContentVersionRef) throws -> CommitRequestRef? { try bookmarkOfflineStore.request(for: version) }
    public func listBookmarkOffline(_ bookmark: ObjectRef, limit: Int, after: ContentRevision?) throws -> BookmarkOfflinePage {
        try bookmarkOfflineStore.list(bookmark, limit: limit, after: after)
    }
}
