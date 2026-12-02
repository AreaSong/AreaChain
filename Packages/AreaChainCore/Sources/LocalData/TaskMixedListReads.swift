import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore: TaskMixedListPersistencePort {
    public func listTaskCatalog(_ query: TaskMixedListQuery, limit: Int, after: TaskMixedListCursor?,
                                cancellation: ContentSearchCancellation) throws -> TaskMixedListPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        try cancellation.check()
        return try taskDefinitionStore.queue.read { db in
            let stamp = try listReadStamp(in: db)
            if let after {
                try validate(after.position)
                guard after.query == query, after.limit == limit else { throw TaskPlanDayQueryError.cursorMismatch }
                guard after.stamp == stamp else { throw TaskPlanDayQueryError.staleCursor }
            }
            try validateAggregateRead(db, cancellation: cancellation)
            let predicate = try TaskListReadPredicate(query.filter, in: db, scope: scope)
            let candidates: RowCursor
            switch query.order {
            case .objectReference:
                let (sql, arguments) = taskDefinitionOrdering(after: after?.position, recycled: false)
                candidates = try Row.fetchCursor(db, sql: sql, arguments: arguments)
            }
            var items: [TaskMixedListItem] = []
            var position: ObjectRef?
            for _ in 0..<512 {
                try cancellation.check()
                guard items.count < limit else { break }
                guard let row = try candidates.next() else { position = nil; break }
                let candidate = try taskDefinitionCandidate(row)
                position = candidate.definition.reference.object
                if let item = try catalogItem(candidate, predicate: predicate, in: db) { items.append(item) }
            }
            try cancellation.check()
            guard try listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
            let next = position.map { TaskMixedListCursor(query: query, position: $0, limit: limit, stamp: stamp) }
            return .init(items: items, next: next, evidence: .init(library: scope.library, filter: query.filter, stamp: stamp))
        }
    }

    private func catalogItem(_ candidate: TaskDefinitionPage.Candidate, predicate: TaskListReadPredicate,
                             in db: Database) throws -> TaskMixedListItem? {
        let definition = candidate.definition
        guard try predicate.matchesDefinition(definition, in: db) else { return nil }
        switch definition.kind {
        case .oneTime:
            let actual = try aggregateForDefinition(definition, in: db)
            return predicate.filter.matchesReminders(!actual.occurrence.timing.reminders.isEmpty) ? .oneTime(actual) : nil
        case .repeating:
            guard predicate.filter.reminders == .all else { return nil }
            guard let head = try TaskRecurrenceRows.head(definition.reference.object, in: db, scope: scope) else {
                throw TaskPersistenceError.corruptRecord
            }
            return .repeating(candidate, availability: head.availability)
        }
    }
}
