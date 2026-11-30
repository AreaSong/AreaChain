import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum TagRows {
    static let schema = ["""
        CREATE TABLE tags (
            library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, name TEXT NOT NULL, name_key TEXT NOT NULL,
            recycled INTEGER NOT NULL CHECK(recycled IN (0,1)), active_key TEXT,
            kind TEXT NOT NULL DEFAULT 'tag' CHECK(kind='tag'), PRIMARY KEY(library,object), UNIQUE(library,active_key),
            CHECK((recycled=0 AND active_key IS NOT NULL AND active_key=name_key) OR (recycled=1 AND active_key IS NULL)),
            FOREIGN KEY(library,object,kind) REFERENCES objects(library,object,kind))
        """, """
        CREATE TABLE tag_memberships (
            library TEXT NOT NULL, tag TEXT NOT NULL, member TEXT NOT NULL, member_kind TEXT NOT NULL
                CHECK(member_kind IN ('task','record','resource','bookmark','collection')),
            relation TEXT NOT NULL, revision TEXT NOT NULL, linked INTEGER NOT NULL CHECK(linked IN (0,1)),
            PRIMARY KEY(library,tag,member), UNIQUE(library,relation),
            FOREIGN KEY(library,tag) REFERENCES tags(library,object),
            FOREIGN KEY(library,member,member_kind) REFERENCES objects(library,object,kind))
        """]

    static func objectKey(_ ref: ObjectRef) -> StatementArguments { [ref.library.rawValue.uuidString, ref.object.rawValue.uuidString] }
    static func membershipKey(_ tag: ObjectRef, _ member: TagMemberRef) -> StatementArguments {
        objectKey(tag) + [member.object.object.rawValue.uuidString]
    }

    static func reservesObject(_ object: ObjectRef, in db: Database) throws -> Bool {
        try LocalRequestLedger.clipboardRecordReserves(object, in: db) || FileImportBatchJournal.reserves(object, in: db) ||
            BookmarkOfflineRows.objectReserved(object, in: db) ||
            Row.fetchOne(db, sql: "SELECT 1 FROM resource_outputs WHERE library=? AND object=?", arguments: objectKey(object)) != nil
    }

    static func tag(_ row: Row, scope: LibraryScope) throws -> LibraryTag {
        guard row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        let name: String = row["name"], key: String = row["name_key"]
        let object = try object(row["object"], scope: scope)
        let tag = try LibraryTag(reference: .init(object: object, revision: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["revision"]))),
            name: name, isRecycled: row["recycled"])
        guard tag.name.utf8.elementsEqual(name.utf8), tag.key.utf8.elementsEqual(key.utf8),
              row["active_key"] as String? == (tag.isRecycled ? nil : key) else { throw TaskPersistenceError.corruptRecord }
        return tag
    }

    static func membership(_ row: Row, scope: LibraryScope) throws -> TagMembership {
        guard row["library"] as String == scope.library.rawValue.uuidString,
              let kind = TagMemberKind(rawValue: row["member_kind"]) else { throw TaskPersistenceError.corruptRecord }
        return try .init(tag: object(row["tag"], scope: scope),
            member: .init(object: object(row["member"], scope: scope), kind: kind),
            id: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["relation"])),
            revision: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["revision"])),
            isLinked: row["linked"])
    }

    private static func object(_ value: String, scope: LibraryScope) throws -> ObjectRef {
        try .init(library: scope.library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(value)))
    }
}

struct TagRequestRecord {
    let request: LocalTagRequest
    let baseline: TagStoredValue?
    let output: TagStoredValue
    let commit: CommitID?

    var outcome: CommitOutcome<TagStoredValue> {
        if let commit { return .alreadyCommitted(.init(request: request.reference, commit: commit, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }

    init(_ row: Row, scope: LibraryScope) throws {
        request = try TagCoding.request(from: row["input"])
        try LifecycleEffect.verifyRecorded(LifecycleEffect.tag(request.mutation))
        baseline = try (row["baseline"] as Data?).map(TagCoding.value(from:))
        output = try TagCoding.value(from: row["output"])
        commit = try (row["commit_id"] as String?).map { try .init(rawValue: ParentTopologyHistory.canonicalUUID($0)) }
        guard row["kind"] as String == "tag", row["library"] as String == scope.library.rawValue.uuidString,
              row["invocation"] as String == request.reference.invocation.rawValue.uuidString,
              row["request"] as String == request.reference.request.rawValue.uuidString,
              request.reference.library == scope.library, request.mutation.tag.library == scope.library,
              try TagPreparation.apply(request.mutation, to: baseline) == output, (commit != nil) == (output != baseline) else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    static func read(_ ref: CommitRequestRef, in db: Database, scope: LibraryScope) throws -> TagRequestRecord? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM requests WHERE library=? AND invocation=? AND request=? AND kind='tag'",
            arguments: BookmarkOfflineRows.key(ref))
        return try row.map { try .init($0, scope: scope) }
    }
}
