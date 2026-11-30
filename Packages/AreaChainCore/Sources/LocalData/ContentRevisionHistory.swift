import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 元数据修订避免复用旧 CAS 身份；正文修订同时冻结实际发布的内容。
enum ContentRevisionHistory {
    enum Kind: String { case definition, record, document, resource }

    static let schema = """
        CREATE TABLE issued_content_revisions (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('definition','record','document','resource')),
            revision TEXT NOT NULL, document_payload BLOB,
            PRIMARY KEY(library,object,kind,revision),
            CHECK((kind='document' AND typeof(document_payload)='blob') OR (kind!='document' AND document_payload IS NULL)),
            FOREIGN KEY(library,object) REFERENCES objects(library,object))
        """

    static func reserve(_ kind: Kind, object: ObjectRef, revision: String, in db: Database) throws {
        try reserve(kind, object: object, revision: revision, payload: nil, in: db)
    }

    static func reserve(_ document: ContentDocument, payload: Data, in db: Database) throws {
        try reserve(.document, object: document.owner.object, revision: document.revision.rawValue.uuidString,
            payload: payload, in: db)
    }

    private static func reserve(_ kind: Kind, object: ObjectRef, revision: String, payload: Data?, in db: Database) throws {
        let key = keys(kind, object: object, revision: revision)
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM issued_content_revisions WHERE library=? AND object=? AND kind=? AND revision=?",
            arguments: key) == nil else { throw TaskPersistenceError.staleRevision }
        try db.execute(sql: "INSERT INTO issued_content_revisions(library,object,kind,revision,document_payload) VALUES (?,?,?,?,?)",
            arguments: key + [payload])
    }

    static func require(_ kind: Kind, object: ObjectRef, revision: String, in db: Database) throws {
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM issued_content_revisions WHERE library=? AND object=? AND kind=? AND revision=?",
            arguments: keys(kind, object: object, revision: revision)) == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func require(_ kind: Kind, metadata: ObjectRevisionRef, document: ContentDocument, in db: Database) throws {
        try require(kind, object: metadata.object, revision: metadata.revision.rawValue.uuidString, in: db)
        guard try payload(document.version, in: db) == TaskSnapshotCoding.encodeCanonicalDocument(document) else { throw TaskPersistenceError.corruptRecord }
    }

    static func document(_ version: ContentVersionRef, owner: DocumentOwner, in db: Database) throws -> ContentDocument? {
        guard version.object == owner.object else { return nil }
        guard let data = try payload(version, in: db) else { return nil }
        return try decoded(data, owner: owner, revision: version.contentRevision.rawValue.uuidString)
    }

    static func validateStoredDocuments(_ db: Database, scope: LibraryScope) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT h.library,h.object,h.revision,h.document_payload,typeof(h.document_payload) AS storage_type,o.kind AS object_kind
            FROM issued_content_revisions h JOIN objects o ON o.library=h.library AND o.object=h.object
            WHERE h.kind='document'
            """)
        while let row = try rows.next() {
            guard row["library"] as String == scope.library.rawValue.uuidString, row["storage_type"] as String == "blob",
                  let data: Data = row["document_payload"] else { throw TaskPersistenceError.corruptRecord }
            let object = try ObjectRef(library: scope.library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["object"])))
            let kind: DocumentOwner.Kind
            switch row["object_kind"] as String {
            case "record": kind = .record
            case "task": kind = .taskDescription
            default: throw TaskPersistenceError.corruptRecord
            }
            _ = try decoded(data, owner: .init(object: object, kind: kind), revision: row["revision"])
        }
    }

    private static func payload(_ version: ContentVersionRef, in db: Database) throws -> Data? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT document_payload,typeof(document_payload) AS storage_type
            FROM issued_content_revisions WHERE library=? AND object=? AND kind=? AND revision=?
            """, arguments: keys(.document, object: version.object, revision: version.contentRevision.rawValue.uuidString)) else { return nil }
        guard row["storage_type"] as String == "blob", let data: Data = row["document_payload"] else {
            throw TaskPersistenceError.corruptRecord
        }
        return data
    }

    private static func decoded(_ data: Data, owner: DocumentOwner, revision: String) throws -> ContentDocument {
        do {
            let value = try TaskSnapshotCoding.document(from: data)
            guard value.owner == owner, value.revision.rawValue.uuidString == revision,
                  try TaskSnapshotCoding.encodeCanonicalDocument(value) == data else { throw TaskPersistenceError.corruptRecord }
            return value
        } catch { throw TaskPersistenceError.corruptRecord }
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let current = try Row.fetchCursor(db, sql: """
            SELECT library,object,revision,'definition' AS kind FROM tasks
            UNION ALL SELECT library,object,revision,'record' FROM records
            UNION ALL SELECT library,object,revision,'resource' FROM resources
            """)
        while let row = try current.next() {
            try cancellation?.check()
            guard row["library"] as String == scope.library.rawValue.uuidString,
                  let kind = Kind(rawValue: row["kind"]) else { throw TaskPersistenceError.corruptRecord }
            let object = try ObjectRef(library: scope.library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["object"])))
            try require(kind, object: object, revision: row["revision"], in: db)
        }
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM issued_content_revisions WHERE kind!='document' AND document_payload IS NOT NULL LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM documents d LEFT JOIN issued_content_revisions h
                ON d.library=h.library AND d.object=h.object AND d.revision=h.revision AND h.kind='document'
            WHERE h.document_payload IS NULL OR d.payload!=h.document_payload LIMIT 1
            """) == nil else { throw TaskPersistenceError.corruptRecord }
    }

    private static func keys(_ kind: Kind, object: ObjectRef, revision: String) -> StatementArguments {
        [object.library.rawValue.uuidString, object.object.rawValue.uuidString, kind.rawValue, revision]
    }
}
