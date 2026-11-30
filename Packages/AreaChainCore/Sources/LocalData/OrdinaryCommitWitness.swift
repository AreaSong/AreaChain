import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 同一写事务中，按原请求和账本的物理顺序核对已发布的差量。
struct OrdinaryCommitWitness {
    private struct Heads: Equatable {
        let business: Int64
        let pipeline: Int64
        let capture: Int64

        init(_ db: Database, scope: LibraryScope) throws {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM store_scope"),
                  row["library"] as String == scope.library.rawValue.uuidString,
                  row["format"] as Int == TaskStoreSchema.format else { throw TaskPersistenceError.corruptRecord }
            business = row["business_head"]
            pipeline = row["pipeline_head"]
            capture = row["capture_head"]
        }
    }

    struct Request {
        let reference: CommitRequestRef
        let kind: LocalRequestKind
        let commit: CommitID?
        let input: Data
        let baseline: Data?
        let output: Data
    }

    private let stamp: WriteAuditStamp
    private let heads: Heads
    private let requestTail: Int64

    static func candidate(_ reference: CommitRequestRef, creating: Set<ObjectRef>, before: WriteAuditStamp,
                          in db: Database, scope: LibraryScope) throws -> Self? {
        guard try LocalRequestLedger.kind(reference, in: db) == nil,
              try OCRStoreValidation.allowsCapture([reference], creating: creating, in: db, scope: scope),
              try creating.allSatisfy({ try !LocalRequestLedger.preparedTargetReservesObject($0, in: db) }) else { return nil }
        let tail = try Int64.fetchOne(db, sql: "SELECT rowid FROM requests ORDER BY rowid DESC LIMIT 1") ?? 0
        guard tail != .max else { return nil }
        return try Self(stamp: before, heads: Heads(db, scope: scope), requestTail: tail)
    }

    func matchesChanges(_ expected: Int64, after: WriteAuditStamp) -> Bool {
        guard after.externalVersion == stamp.externalVersion else { return false }
        let (delta, overflow) = after.localChanges.subtractingReportingOverflow(stamp.localChanges)
        return !overflow && delta == expected
    }

    func verifyRequest(_ expected: Request, in db: Database) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT rowid AS sequence,* FROM requests WHERE library=? AND invocation=? AND request=?
            """, arguments: BookmarkOfflineRows.key(expected.reference)),
              row["sequence"] as Int64 > requestTail, row["capture_parent"] as String? == nil,
              row["kind"] as String == expected.kind.rawValue, row["commit_id"] as String? == expected.commit?.rawValue.uuidString,
              row["input"] as Data == expected.input, row["baseline"] as Data? == expected.baseline,
              row["output"] as Data == expected.output else { throw TaskPersistenceError.corruptRecord }
    }

    static func verifyDocument(_ document: ContentDocument, metadata: ObjectRevisionRef, in db: Database) throws {
        let object = metadata.object, owner = object.object.rawValue.uuidString
        let arguments: StatementArguments = [object.library.rawValue.uuidString, owner]
        let kind: ContentRevisionHistory.Kind
        switch document.owner.kind {
        case .taskDescription: kind = .definition
        case .record: kind = .record
        case .bookmarkOffline: throw TaskPersistenceError.corruptRecord
        }
        let isTask = kind == .definition, root = isTask ? "task" : "record"
        guard document.owner.object == object else { throw TaskPersistenceError.corruptRecord }
        try CollectionStoreValidation.validateHistoryRoot(object, kind: root, in: db)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM documents WHERE library=? AND object=?", arguments: arguments),
              row["kind"] as String == document.owner.kind.rawValue, row["object_kind"] as String == root,
              row["task"] as String? == (isTask ? owner : nil), row["record"] as String? == (isTask ? nil : owner),
              row["revision"] as String == document.revision.rawValue.uuidString,
              row["payload"] as Data == (try TaskSnapshotCoding.encodeCanonicalDocument(document)) else {
            throw TaskPersistenceError.corruptRecord
        }
        try ContentRevisionHistory.require(kind, metadata: metadata, document: document, in: db)
    }

    func verifyEffect(_ ref: CommitRequestRef, commit: CommitID?, in db: Database, scope: LibraryScope) throws -> BusinessEffectRecord? {
        let current = try Heads(db, scope: scope)
        let effect = try BusinessEffectLedger.read(ref, in: db, scope: scope)
        guard let commit else {
            guard current == heads, effect == nil else { throw TaskPersistenceError.corruptRecord }
            return nil
        }
        guard let effect, heads.business < .max, effect.id == heads.business + 1,
              current.business == effect.id, current.pipeline == heads.pipeline, current.capture == heads.capture,
              effect.commit == commit else { throw TaskPersistenceError.corruptRecord }
        return effect
    }
}
