import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct BookmarkLocalStore: Sendable {
    let queue: DatabaseQueue
    let scope: LibraryScope
    let audit: WriteAuditState

    private func validate(_ db: Database) throws {
        try WriteAuditStamp.validateNamespace(db)
        try TaskStoreSchema.validateExisting(db, scope: scope)
    }

    func read(_ object: ObjectRef) throws -> BookmarkSnapshot? {
        try scope.validate(object)
        return try queue.read { db in try validate(db); return try BookmarkStoreRows.read(object, in: db, scope: scope) }
    }

    func target(_ target: BookmarkTargetLookup, recycled: Bool) throws -> BookmarkSnapshot {
        if case .object(let object) = target { try scope.validate(object) }
        return try queue.read { db in
            try validate(db)
            let found: BookmarkSnapshot?
            switch target {
            case .object(let object): found = try BookmarkStoreRows.read(object, in: db, scope: scope)
            case .name(let name):
                let rows = try Row.fetchCursor(db, sql: "SELECT * FROM bookmarks WHERE library=? AND recycled=?",
                    arguments: [scope.library.rawValue.uuidString, recycled ? 1 : 0])
                var match: BookmarkSnapshot?
                while let row = try rows.next() {
                    let value = try BookmarkStoreRows.snapshot(row, scope: scope)
                    if value.title?.utf8.elementsEqual(name.utf8) == true || value.url.utf8.elementsEqual(name.utf8) {
                        guard match == nil else { throw TaskTargetLookupError.ambiguousName }
                        match = value
                    }
                }
                found = match
            }
            guard let found else { throw BookmarkValidation.missing }
            guard found.isRecycled == recycled else { throw BookmarkValidation.recycled }
            return found
        }
    }

    func list(recycled: Bool, limit: Int, after: ObjectID?) throws -> BookmarkPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try validate(db)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM bookmarks WHERE library=? AND recycled=? AND object>? ORDER BY object LIMIT ?",
                arguments: [scope.library.rawValue.uuidString, recycled ? 1 : 0, after?.rawValue.uuidString ?? "", limit + 1])
            let items = try rows.prefix(limit).map { try BookmarkStoreRows.snapshot($0, scope: scope) }
            return .init(items: items, next: rows.count > limit ? items.last?.reference.object.object : nil)
        }
    }

    func result(_ reference: CommitRequestRef) throws -> BookmarkStoredResult? {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(reference, in: db), kind != .bookmark {
                throw BookmarkValidation.invalidMutation
            }
            return try BookmarkRequestRecord.read(reference, in: db, scope: scope)
        }
    }

    func verify(_ checks: [BookmarkRestorationCheck]) throws -> [BookmarkRestorationResult] {
        guard !checks.isEmpty else { return [] }
        for check in checks {
            try scope.validate(check.current.reference.object)
            try scope.validate(check.tombstone.reference.object)
        }
        return try queue.read { db in
            try validate(db)
            let history = try BookmarkRequestRecord.committed(in: db, scope: scope)
            var heads: [ObjectRef: BookmarkSnapshot] = [:], proofs: [ObjectRef: ObjectRestorationLineage<BookmarkSnapshot>] = [:]
            for object in Set(checks.map(\.current.reference.object)) {
                guard let head = try BookmarkStoreRows.read(object, in: db, scope: scope), !head.isRecycled else { continue }
                heads[object] = head
                if let entries = history[object] { proofs[object] = BookmarkRequestRecord.lineage(current: head, history: entries) }
            }
            return checks.map { check in
                let object = check.current.reference.object
                let verified = heads[object] == check.current && proofs[object]?.proves(check.tombstone, reference: \.reference) == true
                return .init(check: check, verified: verified)
            }
        }
    }

    func commit(_ request: LocalBookmarkRequest) throws -> CommitOutcome<BookmarkSnapshot> {
        guard request.reference.library == scope.library, request.mutation.target.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, stamp: WriteAuditStamp?, result: CommitOutcome<BookmarkSnapshot>?
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    result = try apply(request, in: db)
                    try validate(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); attempted = true
                    return .commit
                }
                audit.committed(stamp)
                return result ?? .indeterminate(request.reference)
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                if let failure = error as? LifecycleEffectFailure { return .rejected(failure.rejection) }
                if let problem = error as? BookmarkValidation {
                    switch problem {
                    case .staleRevision, .missing, .recycled, .duplicateIdentity: return .rejected(.expectedStateMismatch)
                    default: return .rejected(.invalidInput)
                    }
                }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    private func apply(_ request: LocalBookmarkRequest, in db: Database) throws -> CommitOutcome<BookmarkSnapshot> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .bookmark { return .rejected(.requestIdentityMismatch) }
        if let old = try BookmarkRequestRecord.read(request.reference, in: db, scope: scope) {
            return try BookmarkSnapshotCoding.encode(old.request) == BookmarkSnapshotCoding.encode(request)
                ? old.outcome : .rejected(.requestIdentityMismatch)
        }
        _ = try LifecycleEffect.bookmark(request.mutation)
        let object = request.mutation.target
        if case .create = request.mutation {
            if try BookmarkStoreRows.isReserved(object, in: db) { return .rejected(.requestIdentityMismatch) }
            let kind = try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library=? AND object=?",
                arguments: [scope.library.rawValue.uuidString, object.object.rawValue.uuidString])
            guard kind == nil else { return .rejected(.expectedStateMismatch) }
        }
        let baseline = try BookmarkStoreRows.read(object, in: db, scope: scope)
        let output = try BookmarkPreparation.apply(request.mutation, current: baseline)
        let commit = baseline == output ? nil : CommitID(rawValue: UUID())
        if commit != nil, baseline != nil, try BookmarkRequestRecord.hasCommittedRevision(output.reference, in: db) {
            return .rejected(.invalidInput)
        }
        let stored = try BookmarkStoredResult(request: request, baseline: baseline, output: output, commitID: commit)
        if commit != nil { try save(output, replacing: baseline, in: db) }
        try BookmarkRequestRecord.insert(stored, in: db)
        guard try BookmarkRequestRecord.read(request.reference, in: db, scope: scope) == stored,
              try BookmarkStoreRows.read(object, in: db, scope: scope) == output else { throw TaskPersistenceError.corruptRecord }
        if let commit { return .committed(.init(request: request.reference, commit: commit, output: output)) }
        return stored.outcome
    }

    private func save(_ value: BookmarkSnapshot, replacing old: BookmarkSnapshot?, in db: Database) throws {
        let object = value.reference.object.object.rawValue.uuidString, library = scope.library.rawValue.uuidString
        let revision = value.reference.revision.rawValue.uuidString, payload = try BookmarkSnapshotCoding.encode(value)
        if let old {
            try db.execute(sql: "UPDATE bookmarks SET revision=?,recycled=?,payload=? WHERE library=? AND object=? AND revision=?",
                arguments: [revision, value.isRecycled ? 1 : 0, payload, library, object, old.reference.revision.rawValue.uuidString])
            guard db.changesCount == 1 else { throw BookmarkValidation.staleRevision }
        } else {
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'bookmark')", arguments: [library, object])
            try db.execute(sql: "INSERT INTO bookmarks(library,object,revision,recycled,payload) VALUES (?,?,?,0,?)",
                arguments: [library, object, revision, payload])
        }
    }
}

extension TemporaryTaskStore: BookmarkPersistencePort {
    public func readBookmark(_ object: ObjectRef) throws -> BookmarkSnapshot? { try bookmarkStore.read(object) }
    public func readBookmarkTarget(_ target: BookmarkTargetLookup, recycled: Bool) throws -> BookmarkSnapshot {
        try bookmarkStore.target(target, recycled: recycled)
    }
    public func listBookmarks(recycled: Bool, limit: Int, after: ObjectID?) throws -> BookmarkPage {
        try bookmarkStore.list(recycled: recycled, limit: limit, after: after)
    }
    public func commitBookmark(_ request: LocalBookmarkRequest) throws -> CommitOutcome<BookmarkSnapshot> { try bookmarkStore.commit(request) }
    public func readBookmarkResult(_ reference: CommitRequestRef) throws -> BookmarkStoredResult? { try bookmarkStore.result(reference) }
    public func verifyBookmarkRestorations(_ checks: [BookmarkRestorationCheck]) throws -> [BookmarkRestorationResult] {
        try bookmarkStore.verify(checks)
    }
}
