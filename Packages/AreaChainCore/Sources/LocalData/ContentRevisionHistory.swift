import ApplicationCore
import CoreContracts
import Domain
import GRDB

/// 只保留已经发布的版本身份，防止旧 CAS 基线借修订重用重新有效。
enum ContentRevisionHistory {
    enum Kind: String { case definition, record, document }

    static let schema = """
        CREATE TABLE issued_content_revisions (
            library TEXT NOT NULL, object TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('definition','record','document')),
            revision TEXT NOT NULL, PRIMARY KEY(library,object,kind,revision),
            FOREIGN KEY(library,object) REFERENCES objects(library,object))
        """

    static func reserve(_ kind: Kind, object: ObjectRef, revision: String, in db: Database) throws {
        let key = keys(kind, object: object, revision: revision)
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM issued_content_revisions WHERE library=? AND object=? AND kind=? AND revision=?",
            arguments: key) == nil else { throw TaskPersistenceError.staleRevision }
        try db.execute(sql: "INSERT INTO issued_content_revisions(library,object,kind,revision) VALUES (?,?,?,?)", arguments: key)
    }

    static func require(_ kind: Kind, object: ObjectRef, revision: String, in db: Database) throws {
        guard try Int.fetchOne(db, sql: "SELECT 1 FROM issued_content_revisions WHERE library=? AND object=? AND kind=? AND revision=?",
            arguments: keys(kind, object: object, revision: revision)) == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    static func require(_ kind: Kind, metadata: ObjectRevisionRef, document: ContentDocument, in db: Database) throws {
        try require(kind, object: metadata.object, revision: metadata.revision.rawValue.uuidString, in: db)
        try require(.document, object: document.owner.object, revision: document.revision.rawValue.uuidString, in: db)
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let current = try Row.fetchCursor(db, sql: """
            SELECT library,object,revision,'definition' AS kind FROM tasks
            UNION ALL SELECT library,object,revision,'record' FROM records
            UNION ALL SELECT library,object,revision,'document' FROM documents
            """)
        while let row = try current.next() {
            try cancellation?.check()
            guard row["library"] as String == scope.library.rawValue.uuidString,
                  let kind = Kind(rawValue: row["kind"]) else { throw TaskPersistenceError.corruptRecord }
            let object = try ObjectRef(library: scope.library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["object"])))
            try require(kind, object: object, revision: row["revision"], in: db)
        }
    }

    private static func keys(_ kind: Kind, object: ObjectRef, revision: String) -> StatementArguments {
        [object.library.rawValue.uuidString, object.object.rawValue.uuidString, kind.rawValue, revision]
    }
}
