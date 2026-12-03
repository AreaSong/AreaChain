import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TaskParentStore: Sendable {
    let queue: DatabaseQueue
    let scope: LibraryScope
    let audit: WriteAuditState
    let connection: UUID
    private var library: String { scope.library.rawValue.uuidString }

    func relations(_ object: ObjectRef, limit: Int, after: TaskChildrenCursor?) throws -> TaskParentRelations {
        try scope.validate(object)
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try validate(db)
            _ = try Self.eligible(object, in: db)
            let state = try Self.state(db, scope: scope)
            let changes = try WriteAuditStamp.changeCounters(db)
            let stamp = ListReadStamp(connection: connection, externalVersion: changes.external, localChanges: changes.local)
            if let after {
                guard after.owner == object, after.revision == state.current, after.stamp == stamp,
                      try Self.parent(.init(library: scope.library, object: after.after), in: db) == object else {
                    throw TaskPersistenceError.staleRevision
                }
            }
            let owner = object.object.rawValue.uuidString
            let rows = try String.fetchAll(db, sql: """
                SELECT l.child FROM task_parent_links l JOIN tasks t ON t.library=l.library AND t.object=l.child
                WHERE l.library=? AND l.parent=? AND l.child>? AND t.recycled=0 ORDER BY l.child LIMIT ?
                """, arguments: [library, owner, after?.after.rawValue.uuidString ?? "", limit + 1])
            let children = try rows.prefix(limit).map { try Self.eligible(Self.object($0, scope: scope), in: db) }
            let parent = try Self.parent(object, in: db)
            let parentDefinition = try parent.map { try Self.eligible($0, in: db, permitsRecycled: true) }
            let next = rows.count > limit ? children.last.map {
                TaskChildrenCursor(owner: object, revision: state.current, after: $0.reference.object.object, stamp: stamp)
            } : nil
            return try .init(assignment: .init(child: object, parent: parent, revision: state.current),
                parent: parentDefinition.flatMap { $0.isRecycled ? nil : $0 }, children: children, next: next,
                hasRecycledParent: parentDefinition?.isRecycled == true)
        }
    }

    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskParentAssignment>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try queue.read { db in
            try validate(db)
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .taskParent { return .rejected(.requestIdentityMismatch) }
            return try TaskParentRequestRecord.read(ref, in: db, scope: scope)?.outcome
        }
    }

    func commit(_ request: TaskParentRequest) throws -> CommitOutcome<TaskParentAssignment> {
        guard request.reference.library == scope.library, request.child.library == scope.library,
              request.parent.map({ $0.library == scope.library }) ?? true else { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, stamp: WriteAuditStamp?, outcome: CommitOutcome<TaskParentAssignment>?
            do {
                try db.inTransaction(.immediate) {
                    try validate(db); audit.didFullAudit()
                    outcome = try apply(request, in: db)
                    try validate(db); audit.didFullAudit()
                    stamp = try WriteAuditStamp.capture(db); attempted = true
                    return .commit
                }
                audit.committed(stamp)
                guard let outcome else { throw TaskPersistenceError.unavailable }
                return outcome
            } catch {
                audit.invalidate()
                if attempted || db.isInsideTransaction { return .indeterminate(request.reference) }
                switch error {
                case DomainValidation.staleRevision, TaskPersistenceError.missingObject: return .rejected(.expectedStateMismatch)
                case is HierarchyValidation, DomainValidation.unchangedRevision, TaskParentInputError.unsupportedEndpoint:
                    return .rejected(.invalidInput)
                default: throw TemporaryTaskStore.mapped(error)
                }
            }
        }
    }

    private func apply(_ request: TaskParentRequest, in db: Database) throws -> CommitOutcome<TaskParentAssignment> {
        if let kind = try LocalRequestLedger.kind(request.reference, in: db), kind != .taskParent { return .rejected(.requestIdentityMismatch) }
        if let stored = try TaskParentRequestRecord.read(request.reference, in: db, scope: scope) {
            return stored.request == request ? stored.outcome : .rejected(.requestIdentityMismatch)
        }
        guard try OCRStoreValidation.allowsCapture([request.reference], creating: [], in: db, scope: scope) else {
            return .rejected(.requestIdentityMismatch)
        }
        let child = try Self.eligible(request.child, in: db)
        let parent = try request.parent.map { try Self.eligible($0, in: db) }
        guard child.lifecycle?.revision == request.childLifecycle, parent?.lifecycle?.revision == request.parentLifecycle else {
            return .rejected(.expectedStateMismatch)
        }
        let state = try Self.state(db, scope: scope)
        let hierarchy = try TaskHierarchy(scope: scope, revision: state.current, definitions: Self.definitions(db, scope: scope),
                                         links: Self.links(db, scope: scope))
        let previous = try hierarchy.parent(of: request.child)
        let next = try hierarchy.reparenting(request.child, to: request.parent, context: request.context)
        let changed = next.revision != hierarchy.revision
        if changed {
            guard next.revision != state.initial, try !published(next.revision, in: db) else { return .rejected(.invalidInput) }
            try save(child: request.child, parent: request.parent, context: request.context, in: db)
        }
        let baseline = TaskParentAssignment(child: request.child, parent: previous, revision: hierarchy.revision)
        let output = TaskParentAssignment(child: request.child, parent: request.parent, revision: next.revision)
        let commit = changed ? CommitID(rawValue: UUID()) : nil
        let observedHead = changed ? nil : try Int64.fetchOne(db, sql: "SELECT business_head FROM store_scope")
        let record = try TaskParentRequestRecord(request: request, baseline: baseline, output: output,
            commit: commit, observedHead: observedHead)
        try record.insert(in: db)
        guard let stored = try TaskParentRequestRecord.read(request.reference, in: db, scope: scope),
              stored.request == request, stored.baseline == baseline, stored.output == output, stored.commit == commit,
              stored.observedHead == observedHead else {
            throw TaskPersistenceError.corruptRecord
        }
        if let commit { return .committed(.init(request: request.reference, commit: commit, output: output)) }
        return record.outcome
    }

    private func save(child object: ObjectRef, parent: ObjectRef?, context: HierarchyEditContext, in db: Database) throws {
        let child = object.object.rawValue.uuidString
        try db.execute(sql: "UPDATE task_parent_state SET revision=? WHERE library=? AND revision=?",
            arguments: [context.newRevision.rawValue.uuidString, library, context.expectedRevision.rawValue.uuidString])
        guard db.changesCount == 1 else { throw DomainValidation.staleRevision }
        if let parent {
            try db.execute(sql: """
                INSERT INTO task_parent_links(library,child,parent) VALUES (?,?,?)
                ON CONFLICT(library,child) DO UPDATE SET parent=excluded.parent
                """,
                arguments: [library, child, parent.object.rawValue.uuidString])
        } else {
            try db.execute(sql: "DELETE FROM task_parent_links WHERE library=? AND child=?", arguments: [library, child])
        }
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }

    func restore(_ command: TaskParentHistoryCommand, in db: Database) throws -> TaskParentHistoryRequestRecord {
        let target = command.candidate, current = target.assignment
        let state = try Self.state(db, scope: scope)
        guard state.current == current.revision, try Self.parent(current.child, in: db) == current.parent,
              current.parent != target.destination else { throw TaskPersistenceError.staleRevision }
        let child = try Self.eligible(current.child, in: db)
        let parent = try current.parent.map { try Self.eligible($0, in: db, permitsRecycled: true) }
        let destination = try target.destination.map { try Self.eligible($0, in: db) }
        guard child.lifecycle == target.childLifecycle, parent?.lifecycle == target.parentLifecycle,
              destination?.lifecycle == target.destinationLifecycle else { throw TaskPersistenceError.staleRevision }
        let hierarchy = try TaskHierarchy(scope: scope, revision: state.current, definitions: Self.definitions(db, scope: scope),
                                         links: Self.links(db, scope: scope))
        let context = HierarchyEditContext(expectedRevision: state.current, newRevision: command.newGraphRevision)
        let checked = try hierarchy.reparenting(current.child, to: target.destination, context: context)
        guard checked.revision != state.initial, try !published(checked.revision, in: db) else {
            throw DomainValidation.unchangedRevision
        }
        try save(child: current.child, parent: target.destination, context: context, in: db)
        guard try Self.parent(current.child, in: db) == target.destination,
              try Self.state(db, scope: scope).current == checked.revision else { throw TaskPersistenceError.corruptRecord }
        return try .init(command: command, baseline: current,
            output: .init(child: current.child, parent: target.destination, revision: checked.revision),
            commit: .init(rawValue: UUID()))
    }

    private func published(_ revision: ObjectRevision, in db: Database) throws -> Bool {
        let cursor = try Data.fetchCursor(db, sql: """
            SELECT output FROM requests WHERE library=? AND kind IN ('taskParent','taskParentHistory') AND commit_id IS NOT NULL
            """,
                                         arguments: [library])
        while let bytes = try cursor.next() {
            if try TaskParentCoding.assignment(from: bytes).revision == revision { return true }
        }
        return false
    }

    static func state(_ db: Database, scope: LibraryScope) throws -> (initial: ObjectRevision, current: ObjectRevision) {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM task_parent_state"),
              row["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        return try (.init(rawValue: uuid(row["initial_revision"])), .init(rawValue: uuid(row["revision"])))
    }

    static func links(_ db: Database, scope: LibraryScope) throws -> [TaskParentLink] {
        try Row.fetchAll(db, sql: "SELECT * FROM task_parent_links ORDER BY child").map {
            guard $0["library"] as String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
            return try .init(parent: object($0["parent"], scope: scope), child: object($0["child"], scope: scope))
        }
    }

    static func definitions(_ db: Database, scope: LibraryScope) throws -> [TaskDefinition] {
        try Row.fetchAll(db, sql: "SELECT * FROM tasks ORDER BY object").map {
            try TaskStoreRowValidation.definition($0, reference: object($0["object"], scope: scope))
        }
    }

    static func nodes(_ db: Database, scope: LibraryScope) throws -> [ObjectRef] {
        try String.fetchAll(db, sql: "SELECT object FROM tasks WHERE library=?",
            arguments: [scope.library.rawValue.uuidString]).map { try object($0, scope: scope) }
    }

    static func isLinked(_ object: ObjectRef, in db: Database) throws -> Bool {
        let id = object.object.rawValue.uuidString
        return try Int.fetchOne(db, sql: "SELECT 1 FROM task_parent_links WHERE library=? AND (parent=? OR child=?) LIMIT 1",
                                arguments: [object.library.rawValue.uuidString, id, id]) != nil
    }

    static func eligible(_ object: ObjectRef, in db: Database, permitsRecycled: Bool = false) throws -> TaskDefinition {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.*, (SELECT COUNT(*) FROM occurrences o WHERE o.library=t.library AND o.task=t.object) AS executions,
              EXISTS(SELECT 1 FROM documents d WHERE d.library=t.library AND d.object=t.object AND d.kind='taskDescription') AS has_body
            FROM tasks t WHERE t.library=? AND t.object=?
            """, arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString]) else {
            throw TaskPersistenceError.missingObject
        }
        let definition = try TaskStoreRowValidation.definition(row, reference: object)
        guard permitsRecycled || !definition.isRecycled, definition.kind == .oneTime, row["executions"] as Int == 1, row["has_body"] as Bool else {
            throw TaskParentInputError.unsupportedEndpoint
        }
        return definition
    }

    private static func parent(_ child: ObjectRef, in db: Database) throws -> ObjectRef? {
        try String.fetchOne(db, sql: "SELECT parent FROM task_parent_links WHERE library=? AND child=?",
            arguments: [child.library.rawValue.uuidString, child.object.rawValue.uuidString]).map {
                try object($0, scope: .init(library: child.library))
            }
    }

    private static func object(_ value: String, scope: LibraryScope) throws -> ObjectRef {
        try .init(library: scope.library, object: .init(rawValue: uuid(value)))
    }

    static func uuid(_ value: String) throws -> UUID {
        try ParentTopologyHistory.canonicalUUID(value)
    }

    private func validate(_ db: Database) throws {
        try audit.validateExisting(db, scope: scope)
    }
}

enum TaskParentInputError: Error { case unsupportedEndpoint }

extension TemporaryTaskStore: TaskParentPersistencePort {
    public func readTaskRelations(_ object: ObjectRef, limit: Int, after: TaskChildrenCursor? = nil) throws -> TaskParentRelations {
        try parentStore.relations(object, limit: limit, after: after)
    }
    public func commitTaskParent(_ request: TaskParentRequest) throws -> CommitOutcome<TaskParentAssignment> {
        try parentStore.commit(request)
    }
    public func resolveTaskParent(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskParentAssignment>? {
        try parentStore.resolve(reference)
    }
}
