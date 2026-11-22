import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum CollectionStoreValidation {
    static func read(_ object: ObjectRef, in db: Database, scope: LibraryScope) throws -> ManualCollectionSnapshot? {
        try scope.validate(object)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM collections WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) else { return nil }
        return try snapshot(row, in: db, scope: scope)
    }
    static func snapshot(_ row: Row, in db: Database, scope: LibraryScope) throws -> ManualCollectionSnapshot {
        do {
            let value = try CollectionSnapshotCoding.snapshot(from: row["payload"])
            guard value.reference.object.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
                  row["object"] as String == value.reference.object.object.rawValue.uuidString,
                  row["revision"] as String == value.reference.revision.rawValue.uuidString,
                  row["deleted"] as Int == (value.isDeleted ? 1 : 0), row["kind"] as String == "collection",
                  value.protection == .ordinary else { throw TaskPersistenceError.corruptRecord }
            let members = try Row.fetchAll(db, sql: "SELECT * FROM collection_members WHERE library=? AND collection=? ORDER BY ordinal",
                arguments: [scope.library.rawValue.uuidString, value.reference.object.object.rawValue.uuidString])
            guard members.count == value.members.count else { throw TaskPersistenceError.corruptRecord }
            for (index, pair) in zip(members, value.members).enumerated() {
                let (stored, member) = pair, version = stored["target_version"] as String?
                guard stored["member"] as String == member.id.rawValue.uuidString, stored["ordinal"] as Int == index,
                      stored["target_kind"] as String == kind(member.target),
                      stored["target_object"] as String == member.target.object.object.rawValue.uuidString,
                      version == self.version(member.target) else { throw TaskPersistenceError.corruptRecord }
            }
            try validateTargets(value, in: db, scope: scope)
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }
    static func validateTargets(_ value: ManualCollectionSnapshot, in db: Database, scope: LibraryScope) throws {
        for member in value.members {
            try scope.validate(member.target.object)
            let object = member.target.object.object.rawValue.uuidString
            guard try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library=? AND object=?",
                arguments: [scope.library.rawValue.uuidString, object]) == kind(member.target) else { throw CollectionValidation.invalidMutation }
            if let version = version(member.target) {
                guard try Row.fetchOne(db, sql: "SELECT 1 FROM resource_versions WHERE library=? AND object=? AND revision=?",
                    arguments: [scope.library.rawValue.uuidString, object, version]) != nil else { throw CollectionValidation.invalidMutation }
            }
        }
    }
    static func validateAll(_ db: Database, scope: LibraryScope) throws {
        guard try Row.fetchOne(db, sql: """
            SELECT 1 FROM collections c JOIN resource_outputs p ON p.library=c.library AND p.object=c.object
            UNION ALL SELECT 1 FROM collections c JOIN clipboard_records p ON p.library=c.library AND p.object=c.object
            UNION ALL SELECT 1 FROM collections c JOIN clipboard_conversions p ON p.library=c.library AND p.object=c.object
            UNION ALL SELECT 1 FROM collections c JOIN file_import_members p ON p.library=c.library AND p.object=c.object LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM collections")
        while let row = try cursor.next() { _ = try snapshot(row, in: db, scope: scope) }
    }
    static func validateHistoryRoot(_ object: ObjectRef, kind expected: String, in db: Database) throws {
        let kind = try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library=? AND object=?",
            arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
        if expected == "collection" || kind == "collection" || expected == "bookmark" || kind == "bookmark" {
            guard kind == expected else { throw TaskPersistenceError.corruptRecord }
        }
    }
    static func kind(_ target: CollectionMemberTarget) -> String {
        switch target {
        case .task: "task"
        case .record: "record"
        case .resource: "resource"
        case .bookmark: "bookmark"
        }
    }
    static func version(_ target: CollectionMemberTarget) -> String? {
        if case .resource(.fixed(let value)) = target { return value.contentRevision.rawValue.uuidString }; return nil
    }
}
