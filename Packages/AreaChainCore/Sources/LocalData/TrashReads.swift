import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore: TrashReadPort {
    public func readTrashPage(_ query: TrashQuery, limit: Int, scanLimit: Int, after: TrashCursor?) throws -> TrashReadPage {
        guard query.text.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        guard (1...200).contains(limit), (1...512).contains(scanLimit), query.text.text.utf8.count <= 4_096,
              (1...128).contains(query.text.localeIdentifier.utf8.count) else { throw TrashReadError.invalidQuery }
        return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            let stamp = try listReadStamp(in: db)
            if let after, after.stamp != stamp || after.query != query { throw TrashReadError.staleCursor }
            let page = try trashPage(query, limit: limit, scanLimit: scanLimit, after: after?.position, stamp: stamp, in: db)
            guard try listReadStamp(in: db) == stamp else { throw TrashReadError.staleCursor }
            return page
        }
    }

    public func readTrashTarget(_ target: TrashTarget) throws -> TrashListItem {
        try taskDefinitionStore.queue.read { db in
            let kind: ContentSearchObjectKind?
            let predicate: String
            let arguments: StatementArguments
            switch target {
            case .object(let object, let expected):
                try validate(object); kind = expected; predicate = "object=?"
                arguments = [object.object.rawValue.uuidString]
            case .name(let name, let expected):
                guard !name.isEmpty, name.utf8.count <= 4_096 else { throw TrashReadError.invalidQuery }
                kind = expected; predicate = "(name_key=? OR CAST(address AS BLOB)=?)"
                arguments = [Data(name.utf8), Data(name.utf8)]
            }
            try validateAggregateRead(db)
            let (source, scopeArgs) = trashSource(kind)
            let matches = try Row.fetchAll(db, sql: source + " WHERE " + predicate + " LIMIT 2", arguments: scopeArgs + arguments)
            guard let first = matches.first else { throw TrashReadError.missingTombstone }
            guard matches.count == 1 else { throw TrashReadError.ambiguousName }
            return try TrashProjection(first, library: scope.library).item
        }
    }

    private func trashPage(_ query: TrashQuery, limit: Int, scanLimit: Int, after: TrashCursor.Position?,
                           stamp: ListReadStamp, in db: Database) throws -> TrashReadPage {
        let (source, scopeArgs) = trashSource(query.kind)
        let order = query.sort == .recent ? "(-recycled_at),lane,object" : "lane,name_key,object"
        let predicate: String
        var args = scopeArgs
        if let after {
            predicate = "WHERE (\(order))>(?,?,?)"
            switch query.sort {
            case .recent: args += [-after.recycledAt.value.timeIntervalSinceReferenceDate, after.group, after.object.rawValue.uuidString]
            case .name: args += [after.group, after.name, after.object.rawValue.uuidString]
            }
        } else { predicate = "" }
        args += [scanLimit + 1]
        let cursor = try Row.fetchCursor(db, sql: source + "\n" + predicate + " ORDER BY " + order + " LIMIT ?", arguments: args)
        var last: TrashCursor.Position?
        var items: [TrashListItem] = []
        var examined = 0
        let cancellation = ContentSearchCancellation()
        while let row = try cursor.next() {
            if items.count == limit || examined == scanLimit {
                guard let last else { throw TaskPersistenceError.corruptRecord }
                return .init(items: items, next: .init(query: query, stamp: stamp, position: last))
            }
            let candidate = try TrashProjection(row, library: scope.library)
            examined += 1
            last = candidate.position
            if query.text.text.isEmpty || ContentSearchMatching.contains(candidate.item.name ?? "", query: query.text) {
                items.append(candidate.item)
            } else {
                guard let content = try searchObject(candidate.item.tombstone.object, lane: .recycled, in: db),
                      content.kind == candidate.item.kind, content.revision == candidate.item.tombstone else {
                    throw TaskPersistenceError.corruptRecord
                }
                if try searchHit(content, query: query.text, cancellation: cancellation) != nil { items.append(candidate.item) }
            }
        }
        return .init(items: items, next: nil)
    }

    private func trashSource(_ kind: ContentSearchObjectKind?) -> (String, StatementArguments) {
        let lanes = TrashLane.all.filter { kind == nil || $0.kind == kind }
        let union = lanes.map(\.sql).joined(separator: " UNION ALL ")
        let source = """
            WITH candidates AS (\(union)), dated AS (
                SELECT c.*,e.occurred AS recycled_at FROM candidates c JOIN business_effects e ON e.ordinal = (
                    SELECT ordinal FROM business_effects WHERE library=c.library AND object=c.object
                    AND kind IN (\(LifecycleEffect.kindSQL)) ORDER BY ordinal DESC LIMIT 1
                ) WHERE e.kind IN (\(LifecycleEffect.recyclingSQL))
            )
            SELECT *, CAST(COALESCE(display_name, '') AS BLOB) AS name_key FROM dated
            """
        return (source, StatementArguments(Array(repeating: scope.library.rawValue.uuidString, count: lanes.count)))
    }
}

private struct TrashProjection {
    let item: TrashListItem
    let position: TrashCursor.Position

    init(_ row: Row, library: LibraryID) throws {
        let id = try ObjectID(validating: row["object"])
        let group: Int = row["lane"]
        guard row["library"] as String == library.rawValue.uuidString, let lane = TrashLane.all.first(where: { $0.group == group }) else {
            throw TaskPersistenceError.corruptRecord
        }
        let name: String? = row["display_name"]
        let revision = try ObjectRevision(validating: row["revision"])
        let nameKey: Data = row["name_key"]
        guard nameKey == Data((name ?? "").utf8) else { throw TaskPersistenceError.corruptRecord }
        guard let seconds: Double = row["recycled_at"] else { throw TaskPersistenceError.corruptRecord }
        let recycledAt = try Instant(Date(timeIntervalSinceReferenceDate: seconds))
        item = .init(kind: lane.kind, tombstone: .init(object: .init(library: library, object: id), revision: revision), name: name,
            recycledAt: recycledAt)
        position = .init(group: group, name: nameKey, object: id, recycledAt: recycledAt)
    }
}

private struct TrashLane {
    let group: Int
    let kind: ContentSearchObjectKind
    let table: String
    let title: String
    var marker: String { kind == .collection ? "deleted" : "recycled" }

    var sql: String {
        let address = kind == .bookmark ? Self.field("url") : "NULL"
        let name = kind == .bookmark ? "COALESCE(\(title),\(address))" : title
        return """
            SELECT \(group) AS lane,library,object,revision,\(name) AS display_name,\(address) AS address
            FROM \(table) WHERE library=? AND \(marker)=1
            """
    }

    private static func field(_ value: String) -> String { "json_extract(CAST(payload AS TEXT), '$.\(value)')" }

    static let all: [Self] = [
        .init(group: 0, kind: .task, table: "tasks", title: field("title")),
        .init(group: 1, kind: .record, table: "records", title: field("title")),
        .init(group: 2, kind: .resource, table: "resources", title: field("name")),
        .init(group: 3, kind: .bookmark, table: "bookmarks", title: field("title")),
        .init(group: 4, kind: .collection, table: "collections", title: field("title")),
        .init(group: 5, kind: .tag, table: "tags", title: "name")
    ]
}
