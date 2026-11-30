import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

enum LifecycleEffectFailure: Error {
    case missingTime, clockMovedBackward

    var rejection: CommitRejection {
        switch self {
        case .missingTime: .invalidInput
        case .clockMovedBackward: .expectedStateMismatch
        }
    }
}

struct LifecycleEffect {
    let target: ObjectRevisionRef
    let kind: BusinessEffectKind
    let at: Instant

    init(_ target: ObjectRevisionRef, _ kind: BusinessEffectKind, _ at: Instant?) throws {
        guard let at else { throw LifecycleEffectFailure.missingTime }
        self.target = target; self.kind = kind; self.at = at
    }

    static func record(_ mutation: LocalRecordMutation) throws -> Self? {
        guard case .setRecycled(let edit) = mutation else { return nil }
        return try .init(.init(object: edit.expected.object, revision: edit.newRevision),
            edit.recycled ? .recordRecycle : .recordRestore, edit.effectiveAt)
    }

    static func resource(_ mutation: LocalResourceMutation) throws -> Self? {
        guard case .setRecycled(let edit) = mutation else { return nil }
        return try .init(.init(object: edit.expected.object, revision: edit.newRevision),
            edit.recycled ? .resourceRecycle : .resourceRestore, edit.effectiveAt)
    }

    static func bookmark(_ mutation: BookmarkMutation) throws -> Self? {
        guard case .setRecycled(let edit) = mutation else { return nil }
        return try .init(.init(object: edit.object, revision: edit.revision),
            edit.recycled ? .bookmarkRecycle : .bookmarkRestore, edit.effectiveAt)
    }

    static func collection(_ mutation: LocalCollectionMutation) throws -> Self? {
        switch mutation {
        case .delete(let edit): return try .init(.init(object: edit.object, revision: edit.newRevision), .collectionRecycle, edit.effectiveAt)
        case .restore(let edit): return try .init(.init(object: edit.object, revision: edit.newRevision), .collectionRestore, edit.effectiveAt)
        default: return nil
        }
    }

    static func tag(_ mutation: TagMutation) throws -> Self? {
        guard case .lifecycle(let edit) = mutation else { return nil }
        return try .init(.init(object: edit.expected.object, revision: edit.newRevision),
            edit.isRecycled ? .tagRecycle : .tagRestore, edit.effectiveAt)
    }

    static func verifyRecorded(_ original: @autoclosure () throws -> LifecycleEffect?) throws {
        do { _ = try original() } catch { throw TaskPersistenceError.corruptRecord }
    }

    func matches(_ row: BusinessEffectRecord) -> Bool {
        row.kind == kind && row.object == target.object && row.revision == target.revision.rawValue && row.lifecycleTime == at
    }

    static let recycling: [BusinessEffectKind] = [.taskRecycle, .recordRecycle, .resourceRecycle, .bookmarkRecycle, .collectionRecycle, .tagRecycle]
    static let restoring: [BusinessEffectKind] = [.taskRestore, .recordRestore, .resourceRestore, .bookmarkRestore, .collectionRestore, .tagRestore]
    static let kinds = recycling + restoring
    static let kindSQL = kinds.map { "'\($0.rawValue)'" }.joined(separator: ",")
    static let recyclingSQL = recycling.map { "'\($0.rawValue)'" }.joined(separator: ",")

    static let indexName = "object_lifecycle_head"
    static let indexSQL = """
        CREATE INDEX \(indexName) ON business_effects(library,object,ordinal)
        WHERE kind IN (\(kindSQL))
        """

    static func lastRevision(of object: ObjectRef, in db: Database) throws -> String? {
        try String.fetchOne(db, sql: """
            SELECT revision FROM business_effects WHERE library=? AND object=? AND kind IN (\(kindSQL)) ORDER BY ordinal DESC LIMIT 1
            """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
    }

    static func lastTime(of object: ObjectRef, in db: Database) throws -> Double? {
        try Double.fetchOne(db, sql: """
            SELECT occurred FROM business_effects WHERE library=? AND object=? AND kind IN (\(kindSQL)) ORDER BY ordinal DESC LIMIT 1
            """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
    }
}

struct LifecycleEffectAudit {
    private var heads: [ObjectRef: (recycled: Bool, time: Instant, revision: UUID)] = [:]

    mutating func observe(_ fact: BusinessEffectRecord) throws {
        guard let time = fact.lifecycleTime else { return }
        guard let object = fact.object, let revision = fact.revision else { throw TaskPersistenceError.corruptRecord }
        let recycled = LifecycleEffect.recycling.contains(fact.kind)
        let prior = heads[object]
        guard recycled != (prior?.recycled ?? false), prior.map({ $0.time <= time }) != false else {
            throw TaskPersistenceError.corruptRecord
        }
        heads[object] = (recycled, time, revision)
    }

    func validateTombstones(in db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let sql = """
            SELECT library,object FROM tasks WHERE recycled=1 UNION ALL
            SELECT library,object FROM records WHERE recycled=1 UNION ALL
            SELECT library,object FROM resources WHERE recycled=1 UNION ALL
            SELECT library,object FROM collections WHERE deleted=1 UNION ALL
            SELECT library,object FROM bookmarks WHERE recycled=1 UNION ALL
            SELECT library,object FROM tags WHERE recycled=1
            """
        var recycled = Set(heads.keys.filter { heads[$0]?.recycled == true })
        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            try cancellation?.check()
            let object = try ObjectRef(library: scope.library, object: .init(validating: row["object"]))
            guard row["library"] as String == scope.library.rawValue.uuidString, recycled.remove(object) != nil else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        guard recycled.isEmpty else { throw TaskPersistenceError.corruptRecord }
        try validateResourceWitnesses(in: db, scope: scope, cancellation: cancellation)
    }

    private func validateResourceWitnesses(in db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT library,object,json_extract(CAST(payload AS TEXT),'$.lifecycle') AS witness FROM resources
            """)
        while let row = try rows.next() {
            try cancellation?.check()
            let object = try ObjectRef(library: scope.library, object: .init(validating: row["object"]))
            guard row["library"] as String == scope.library.rawValue.uuidString,
                  row["witness"] as String? == heads[object]?.revision.uuidString else { throw TaskPersistenceError.corruptRecord }
        }
    }
}
