import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    public func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot {
        try validateTargetScope(lookup)
        do {
            return try taskDefinitionStore.queue.read { db in
                try validateAggregateRead(db)
                return try targetAggregate(lookup, in: db)
            }
        } catch { throw Self.mapped(error) }
    }

    public func listTasks(limit: Int, after: OccurrenceRef? = nil) throws -> TaskAggregatePage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after { try validate(after.task) }
        do { return try taskDefinitionStore.queue.read { db in
            try validateAggregateRead(db)
            return try taskPage(limit: limit, after: after, in: db)
        } } catch { throw Self.mapped(error) }
    }

    public func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor? = nil) throws -> TaskPlanDayPage {
        do { return try taskDefinitionStore.queue.read { try taskPlanDayPage(query, limit: limit, after: after, in: $0) } }
        catch { throw Self.mapped(error) }
    }

    public func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? {
        try validate(reference.task)
        do {
            return try taskDefinitionStore.queue.read { db in
                try validateAggregateRead(db)
                let value = try aggregate(reference, in: db)
                return value?.definition.isRecycled == true ? nil : value
            }
        } catch { throw Self.mapped(error) }
    }

    func aggregate(_ reference: OccurrenceRef, in db: Database) throws -> TaskAggregateSnapshot? {
        guard let occurrence = try occurrence(reference, in: db) else { return nil }
        guard let definition = try definition(reference.task, in: db),
              let document = try document(.init(object: reference.task, kind: .taskDescription), in: db) else {
            throw TaskAggregateError.incompleteAggregate
        }
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    func listReadStamp(in db: Database) throws -> ListReadStamp {
        let changes = try WriteAuditStamp.changeCounters(db)
        return .init(connection: listReadConnection, externalVersion: changes.external, localChanges: changes.local)
    }

    func occurrenceReference(_ row: Row) throws -> OccurrenceRef {
        guard let task = UUID(uuidString: row["task"]), let occurrence = UUID(uuidString: row["occurrence"]) else {
            throw TaskPersistenceError.corruptRecord
        }
        return .init(task: .init(library: scope.library, object: .init(rawValue: task)), occurrence: .init(rawValue: occurrence))
    }
    func taskPage(limit: Int, after: OccurrenceRef?, in db: Database) throws -> TaskAggregatePage {
        var (order, arguments) = taskOrdering(after: after, excludeRecurring: true)
        order += " LIMIT ?"; arguments += [limit + 1]
        let rows = try Row.fetchAll(db, sql: "SELECT task, occurrence " + order, arguments: arguments)
        let items = try rows.prefix(limit).map { row -> TaskAggregateSnapshot in
            let reference = try occurrenceReference(row)
            guard let value = try aggregate(reference, in: db) else { throw TaskPersistenceError.corruptRecord }; return value
        }
        return .init(items: items, next: rows.count > limit ? items.last?.occurrence.reference : nil)
    }

    func taskPlanDayPage(_ query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor?, in db: Database) throws -> TaskPlanDayPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        if let after {
            try validate(after.position.task)
            guard after.query == query else { throw TaskPlanDayQueryError.cursorMismatch }
        }
        let stamp = try listReadStamp(in: db)
        if let after, after.stamp != stamp { throw TaskPlanDayQueryError.staleCursor }
        try validateAggregateRead(db)
        let matches = try plannedOccurrences(query, limit: limit + 1, after: after?.position, in: db)
        let items = try matches.prefix(limit).map { definition, occurrence in
            guard let document = try document(.init(object: definition.reference.object, kind: .taskDescription), in: db) else {
                throw TaskAggregateError.incompleteAggregate
            }
            return try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: document)
        }
        guard try listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
        let next = matches.count > limit ? items.last.map {
            TaskPlanDayListCursor(query: query, position: $0.occurrence.reference, stamp: stamp)
        } : nil
        return .init(items: items, next: next)
    }

    func filteredTaskPage(_ query: FilteredTaskListQuery, limit: Int, after: FilteredTaskListCursor?,
                          cancellation: ContentSearchCancellation, in db: Database) throws -> FilteredTaskListPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        let stamp = try listReadStamp(in: db)
        if let after {
            try validate(after.position.task)
            guard after.query == query, after.limit == limit else { throw TaskPlanDayQueryError.cursorMismatch }
            guard after.stamp == stamp else { throw TaskPlanDayQueryError.staleCursor }
        }
        try validateAggregateRead(db, cancellation: cancellation)
        let predicate = try TaskListReadPredicate(query.filter, in: db, scope: scope)
        let (order, arguments) = taskOrdering(after: after?.position, excludeRecurring: true)
        let candidates = try Row.fetchCursor(db, sql: "SELECT task, occurrence, revision, payload " + order, arguments: arguments)
        var items: [TaskAggregateSnapshot] = []
        var position: OccurrenceRef?
        for _ in 0..<512 {
            try cancellation.check()
            guard items.count < limit else { break }
            guard let row = try candidates.next() else { position = nil; break }
            let reference = try occurrenceReference(row)
            position = reference
            let occurrence = try TaskStoreRowValidation.occurrence(row, reference: reference)
            guard query.day?.contains(occurrence.timing.plan) != false else { continue }
            guard let definition = try definition(reference.task, in: db) else { throw TaskPersistenceError.corruptRecord }
            guard try predicate.matches(definition, reminders: !occurrence.timing.reminders.isEmpty, in: db) else { continue }
            guard let item = try aggregate(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
            items.append(item)
        }
        try cancellation.check()
        guard try listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
        let next = position.map { FilteredTaskListCursor(query: query, position: $0, limit: limit, stamp: stamp) }
        return .init(items: items, next: next, evidence: .init(library: scope.library, filter: query.filter, stamp: stamp))
    }

    private func plannedOccurrences(_ query: OccurrencePlanDay, limit: Int, after: OccurrenceRef?, in db: Database)
        throws -> [(TaskDefinition, TaskOccurrence)] {
        let (order, arguments) = taskOrdering(after: after)
        let rows = try Row.fetchCursor(db, sql: "SELECT task, occurrence, revision, payload " + order, arguments: arguments)
        var matches: [(TaskDefinition, TaskOccurrence)] = []
        var currentDefinition: TaskDefinition?
        while matches.count < limit, let row = try rows.next() {
            let ref = try occurrenceReference(row)
            let occurrence = try TaskStoreRowValidation.occurrence(row, reference: ref)
            guard query.contains(occurrence.timing.plan) else { continue }
            if currentDefinition?.reference.object != ref.task { currentDefinition = try definition(ref.task, in: db) }
            guard let currentDefinition else { throw TaskPersistenceError.corruptRecord }
            if currentDefinition.kind == .oneTime { matches.append((currentDefinition, occurrence)) }
        }
        return matches
    }

    private func taskOrdering(after: OccurrenceRef?, excludeRecurring: Bool = false) -> (String, StatementArguments) {
        let task = after?.task.object.rawValue.uuidString ?? "", occurrence = after?.occurrence.rawValue.uuidString ?? ""
        let recurringFilter = excludeRecurring ? """
            AND NOT EXISTS (SELECT 1 FROM task_recurrence_rules r WHERE r.library=occurrences.library AND r.task=occurrences.task)
            """ : ""
        let sql = """
            FROM occurrences WHERE library = ? AND (task > ? OR (task = ? AND occurrence > ?))
            AND EXISTS (SELECT 1 FROM tasks t WHERE t.library=occurrences.library AND t.object=occurrences.task AND t.recycled=0)
            \(recurringFilter)
            ORDER BY task, occurrence
            """
        return (sql, [scope.library.rawValue.uuidString, task, task, occurrence])
    }

}
