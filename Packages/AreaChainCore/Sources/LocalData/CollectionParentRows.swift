import ApplicationCore
import CoreContracts
import Domain
import GRDB

enum CollectionParentRows {
    static let tables = ["collection_parent_state", "collection_parent_links"]
    static let schema = [
        """
        CREATE TABLE collection_parent_state (
            library TEXT PRIMARY KEY NOT NULL, initial_revision TEXT NOT NULL, revision TEXT NOT NULL,
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """,
        """
        CREATE TABLE collection_parent_links (
            library TEXT NOT NULL, child TEXT NOT NULL, parent TEXT NOT NULL, CHECK(child <> parent),
            PRIMARY KEY(library,child), UNIQUE(library,parent,child),
            FOREIGN KEY(library,child) REFERENCES collections(library,object),
            FOREIGN KEY(library,parent) REFERENCES collections(library,object))
        """
    ]

    static func state(_ db: Database, scope: LibraryScope) throws -> (initial: ObjectRevision, current: ObjectRevision) {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM collection_parent_state"),
              row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        let initial = try ParentTopologyHistory.canonicalUUID(row["initial_revision"])
        let current = try ParentTopologyHistory.canonicalUUID(row["revision"])
        return (.init(rawValue: initial), .init(rawValue: current))
    }

    static func parent(of child: ObjectRef, in db: Database) throws -> ObjectRef? {
        try String.fetchOne(db, sql: "SELECT parent FROM collection_parent_links WHERE library=? AND child=?",
            arguments: [child.library.rawValue.uuidString, child.object.rawValue.uuidString]).map {
                try object($0, library: child.library)
            }
    }

    static func links(_ db: Database, scope: LibraryScope) throws -> [(child: ObjectRef, parent: ObjectRef)] {
        try Row.fetchAll(db, sql: "SELECT * FROM collection_parent_links ORDER BY child").map {
            guard $0["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            return try (object($0["child"], library: scope.library), object($0["parent"], library: scope.library))
        }
    }

    static func nodes(_ db: Database, scope: LibraryScope) throws -> Set<ObjectRef> {
        let strings = try String.fetchAll(db, sql: "SELECT object FROM collections WHERE library=?", arguments: [scope.library.rawValue.uuidString])
        return try Set(strings.map { try object($0, library: scope.library) })
    }

    static func object(_ value: String, library: LibraryID) throws -> ObjectRef {
        try .init(library: library, object: .init(rawValue: ParentTopologyHistory.canonicalUUID(value)))
    }

    static func validate(_ records: [CollectionParentRequestRecord], in db: Database, scope: LibraryScope,
                         cancellation: ContentSearchCancellation?) throws {
        let state = try state(db, scope: scope)
        var revision = state.initial
        let steps = try records.map { record in
            try cancellation?.check()
            guard record.baseline.revision == revision else { throw TaskPersistenceError.corruptRecord }
            revision = record.output.revision
            return ParentTopologyHistory.Step(child: record.request.child.object, previous: record.baseline.parent,
                parent: record.request.parent?.object, before: record.baseline.revision, after: record.output.revision)
        }
        let links = try links(db, scope: scope)
        // 已回收的端点依然是原森林的一部分。活动资格只用于发起新变更。
        try ParentTopologyHistory.validate(steps, state: state, links: links, nodes: nodes(db, scope: scope), cancellation: cancellation)
    }
}
