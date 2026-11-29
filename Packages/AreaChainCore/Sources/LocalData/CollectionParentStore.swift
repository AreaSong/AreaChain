import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct CollectionParentStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState
    private var scope: LibraryScope { store.scope }
    private var library: String { scope.library.rawValue.uuidString }

    func relations(_ object: ObjectRef, limit: Int, after: CollectionChildCursor?) throws -> CollectionParentRelations {
        try scope.validate(object)
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try readPage { db, stamp in
            let owner = try active(object, in: db)
            let current = try CollectionParentRows.state(db, scope: scope).current
            if let after {
                let anchor = ObjectRef(library: scope.library, object: after.after)
                guard after.owner == object, after.revision == current, after.stamp == stamp,
                      try CollectionParentRows.parent(of: anchor, in: db) == object,
                      try Row.fetchOne(db, sql: "SELECT 1 FROM collections WHERE library=? AND object=? AND deleted=0",
                        arguments: [library, anchor.object.rawValue.uuidString]) != nil else {
                    throw TaskPersistenceError.staleRevision
                }
            }
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.* FROM collection_parent_links e
                JOIN collections c ON c.library=e.library AND c.object=e.child
                WHERE e.library=? AND e.parent=? AND e.child>? AND c.deleted=0 ORDER BY e.child LIMIT ?
                """, arguments: [library, object.object.rawValue.uuidString, after?.after.rawValue.uuidString ?? "", limit + 1])
            let children = try rows.prefix(limit).map { try CollectionStoreValidation.snapshot($0, in: db, scope: scope) }
            let parent = try CollectionParentRows.parent(of: object, in: db)
            let candidate = try parent.map { ref in
                guard let value = try CollectionStoreValidation.read(ref, in: db, scope: scope) else { throw TaskPersistenceError.corruptRecord }
                return value
            }
            let next = rows.count > limit ? children.last.map {
                CollectionChildCursor(owner: object, revision: current, after: $0.reference.object.object, stamp: stamp)
            } : nil
            return .init(owner: owner, assignment: .init(child: object, parent: parent, revision: current), parent: candidate, children: children, next: next)
        }
    }

    func history(_ object: ObjectRef, limit: Int, after: CollectionParentHistoryCursor?) throws -> CollectionParentHistoryPage {
        try scope.validate(object)
        guard (1...100).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try readPage { db, stamp in
            guard try CollectionStoreValidation.read(object, in: db, scope: scope) != nil else { throw TaskPersistenceError.missingObject }
            if let after, after.owner != object || after.stamp != stamp { throw TaskPersistenceError.staleRevision }
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT rowid AS ordinal, * FROM requests WHERE library=? AND kind='collectionParent' AND rowid<? ORDER BY rowid DESC
                """, arguments: [library, after?.before ?? Int64.max])
            var results: [CollectionParentHistoryEntry] = []
            var previous: Int64?
            while let row = try cursor.next() {
                let saved = try CollectionParentRequestRecord(row, scope: scope)
                guard saved.request.child.object == object else { continue }
                if results.count == limit {
                    guard let previous else { throw TaskPersistenceError.corruptRecord }
                    return .init(entries: results, next: .init(owner: object, before: previous, stamp: stamp))
                }
                results.append(.init(request: saved.request.reference, assignment: saved.output))
                previous = row["ordinal"]
            }
            return .init(entries: results, next: nil)
        }
    }

    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<CollectionParentAssignment>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try read { db in
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .collectionParent { return .rejected(.requestIdentityMismatch) }
            return try CollectionParentRequestRecord.row(ref, in: db, scope: scope)?.outcome
        }
    }

    func commit(_ request: CollectionParentRequest) throws -> CommitOutcome<CollectionParentAssignment> {
        guard request.reference.library == scope.library, request.child.object.library == scope.library,
              request.parent.map({ $0.object.library == scope.library }) ?? true else { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, stamp: WriteAuditStamp?, outcome: CommitOutcome<CollectionParentAssignment>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    audit.didFullAudit()
                    outcome = try apply(request, in: db)
                    try store.validateAggregateRead(db)
                    audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db)
                    attempted = true
                    return .commit
                }
                audit.committed(stamp)
                guard let outcome else { throw TaskPersistenceError.unavailable }
                return outcome
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                switch error {
                case TaskPersistenceError.staleRevision, TaskPersistenceError.missingObject: return .rejected(.expectedStateMismatch)
                case is HierarchyValidation, DomainValidation.unchangedRevision: return .rejected(.invalidInput)
                default: throw TemporaryTaskStore.mapped(error)
                }
            }
        }
    }

    private func apply(_ request: CollectionParentRequest, in db: Database) throws -> CommitOutcome<CollectionParentAssignment> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .collectionParent { return .rejected(.requestIdentityMismatch) }
        if let record = try CollectionParentRequestRecord.row(request.reference, in: db, scope: scope) {
            return record.request == request ? record.outcome : .rejected(.requestIdentityMismatch)
        }
        let child = request.child.object, parent = request.parent?.object
        let state = try CollectionParentRows.state(db, scope: scope)
        guard request.context.expectedRevision == state.current, try active(child, in: db).reference == request.child else {
            throw TaskPersistenceError.staleRevision
        }
        if let target = request.parent, try active(target.object, in: db).reference != target { throw TaskPersistenceError.staleRevision }
        let previous = try CollectionParentRows.parent(of: child, in: db)
        let changed = previous != parent
        if changed { try update(request, state: state, in: db) }
        let baseline = CollectionParentAssignment(child: child, parent: previous, revision: state.current)
        let output = CollectionParentAssignment(child: child, parent: parent, revision: changed ? request.context.newRevision : state.current)
        let commit = changed ? CommitID(rawValue: UUID()) : nil
        let record = try CollectionParentRequestRecord(request: request, baseline: baseline, output: output, commit: commit)
        try record.insert(in: db)
        guard let stored = try CollectionParentRequestRecord.row(request.reference, in: db, scope: scope),
              stored.request == request, stored.baseline == baseline, stored.output == output, stored.commit == commit else {
            throw TaskPersistenceError.corruptRecord
        }
        if let commit { return .committed(.init(request: request.reference, commit: commit, output: output)) }
        return record.outcome
    }

    private func update(_ request: CollectionParentRequest, state: (initial: ObjectRevision, current: ObjectRevision), in db: Database) throws {
        let revision = request.context.newRevision
        guard revision != state.initial, revision != state.current, try !issued(revision, in: db) else {
            throw DomainValidation.unchangedRevision
        }
        let child = request.child.object, parent = request.parent?.object
        let links = try CollectionParentRows.links(db, scope: scope)
        var parents = Dictionary(uniqueKeysWithValues: links.map { ($0.child, $0.parent) })
        try ForestIndex.changeParent(child, to: parent, nodes: CollectionParentRows.nodes(db, scope: scope), parents: &parents)
        try db.execute(sql: "UPDATE collection_parent_state SET revision=? WHERE library=? AND revision=?",
            arguments: [revision.rawValue.uuidString, library, state.current.rawValue.uuidString])
        guard db.changesCount == 1 else { throw TaskPersistenceError.staleRevision }
        if let parent {
            try db.execute(sql: """
                INSERT INTO collection_parent_links(library,child,parent) VALUES (?,?,?)
                ON CONFLICT(library,child) DO UPDATE SET parent=excluded.parent
                """, arguments: [library, child.object.rawValue.uuidString, parent.object.rawValue.uuidString])
        } else {
            try db.execute(sql: "DELETE FROM collection_parent_links WHERE library=? AND child=?", arguments: [library, child.object.rawValue.uuidString])
        }
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    private func issued(_ revision: ObjectRevision, in db: Database) throws -> Bool {
        let cursor = try Data.fetchCursor(db, sql: "SELECT output FROM requests WHERE library=? AND kind='collectionParent' AND commit_id IS NOT NULL",
            arguments: [library])
        while let data = try cursor.next() {
            if try CollectionParentCoding.assignment(from: data).revision == revision { return true }
        }
        return false
    }

    private func active(_ object: ObjectRef, in db: Database) throws -> ManualCollectionSnapshot {
        guard let value = try CollectionStoreValidation.read(object, in: db, scope: scope), !value.isDeleted else {
            throw TaskPersistenceError.missingObject
        }
        return value
    }

    private func readPage<Value: Sendable>(_ fetch: (Database, ListReadStamp) throws -> Value) throws -> Value {
        try queue.read { db in
            // 先记观察值，避免用审计钉住的旧快照生成标为新数据的游标。
            let stamp = try store.listReadStamp(in: db)
            try store.validateAggregateRead(db)
            let page = try fetch(db, stamp)
            guard try store.listReadStamp(in: db) == stamp else { throw TaskPersistenceError.staleRevision }
            return page
        }
    }

    private func read<Value: Sendable>(_ fetch: (Database) throws -> Value) throws -> Value {
        try queue.read { db in
            try store.validateAggregateRead(db)
            return try fetch(db)
        }
    }
}

extension TemporaryTaskStore: CollectionParentPersistencePort {
    public func readCollectionRelations(_ object: ObjectRef, limit: Int, after: CollectionChildCursor?) throws -> CollectionParentRelations {
        try collectionParentStore.relations(object, limit: limit, after: after)
    }

    public func commitCollectionParent(_ request: CollectionParentRequest) throws -> CommitOutcome<CollectionParentAssignment> {
        try collectionParentStore.commit(request)
    }

    public func resolveCollectionParent(_ reference: CommitRequestRef) throws -> CommitOutcome<CollectionParentAssignment>? {
        try collectionParentStore.resolve(reference)
    }

    public func listCollectionParentHistory(_ object: ObjectRef, limit: Int, after: CollectionParentHistoryCursor?) throws -> CollectionParentHistoryPage {
        try collectionParentStore.history(object, limit: limit, after: after)
    }
}
