import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore {
    public func listTaskPlans(in query: OccurrencePlanRange, limit: Int, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage {
        try taskRecurrenceStore.planPage(query, limit: limit, after: after)
    }
}

extension TemporaryTaskStore: TaskOrderedPlanReadingPort {
    public func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, order: TaskPlanRangeOrder, limit: Int,
                              after: TaskPlanRangeCursor?, cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage {
        try taskRecurrenceStore.planPage(query, filter: filter, limit: limit, after: after, order: order, cancellation: cancellation)
    }
}

extension TaskRecurrenceStore {
    func planPage(_ query: OccurrencePlanRange, filter: TaskListFilter = .init(), limit: Int, after: TaskPlanRangeCursor?,
                  order: TaskPlanRangeOrder = .stable,
                  cancellation: ContentSearchCancellation? = nil) throws -> TaskPlanRangePage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        try cancellation?.check()
        return try queue.read { db in
            try query.verifyZoneData()
            let stamp = try store.listReadStamp(in: db)
            let boundLimit = filter.isActive || order == .priority ? limit : nil
            if let after {
                guard after.query == query, after.filter == filter, after.order == order,
                      after.filteredLimit == boundLimit else { throw TaskPlanDayQueryError.cursorMismatch }
                guard after.stamp == stamp else { throw TaskPlanDayQueryError.staleCursor }
            }
            try store.validateAggregateRead(db, cancellation: cancellation)
            let predicate = try TaskListReadPredicate(filter, in: db, scope: store.scope)
            var scan = TaskRecurrencePlanScan(query: query, store: store, predicate: predicate,
                position: after?.position ?? .recorded(after: nil))
            let page = try scan.page(limit: limit, priority: order == .priority ? (after?.priorityScan ?? .init()) : nil,
                in: db, cancellation: cancellation)
            var items: [TaskRecurrencePlanItem] = [], unresolved: [TaskRecurrencePlanItem] = []
            for row in page.rows {
                if query.includesUnresolved(row.plan) { unresolved.append(row) } else { items.append(row) }
            }
            try cancellation?.check()
            try query.verifyZoneData()
            guard try store.listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
            let next = scan.position.map {
                TaskPlanRangeCursor(query: query, position: $0, stamp: stamp, filter: filter,
                    filteredLimit: boundLimit, priorityScan: page.priority)
            }
            let evidence = filter.isActive ? TaskListFilterEvidence(library: store.scope.library, filter: filter, stamp: stamp) : nil
            return .init(items: items, unresolved: unresolved, next: next, filterEvidence: evidence)
        }
    }
}

private struct TaskRecurrencePlanScan {
    let query: OccurrencePlanRange
    let store: TemporaryTaskStore
    let predicate: TaskListReadPredicate
    var position: TaskPlanRangeCursor.Position?
    private var remainingWork = 512
    private var remainingTimeZoneWork = 524_288

    init(query: OccurrencePlanRange, store: TemporaryTaskStore, predicate: TaskListReadPredicate, position: TaskPlanRangeCursor.Position) {
        self.query = query
        self.store = store
        self.predicate = predicate
        self.position = position
    }

    mutating func page(limit: Int, priority: TaskPlanPriorityScan?, in db: Database,
                       cancellation: ContentSearchCancellation?) throws -> (rows: [TaskRecurrencePlanItem], priority: TaskPlanPriorityScan?) {
        let sourceStore = store
        if var ranked = priority {
            // 已保留的候选满额也要继续扫描，后面的来源可能有更高优先级。
            try run(in: db, cancellation: cancellation, capacity: { Int.max }) { candidate, _ in
                try ranked.record(candidate, limit: limit)
            }
            guard position == nil else { return ([], ranked) }
            let emitted = Array(ranked.candidates.prefix(limit))
            if ranked.candidates.count > limit {
                position = .recorded(after: nil)
                ranked = .init(after: emitted.last?.key)
            }
            let rows = try emitted.map {
                try cancellation?.check()
                return try sourceStore.hydratePlanCandidate($0, in: db)
            }
            return (rows, ranked)
        }
        var rows: [TaskRecurrencePlanItem] = []
        try run(in: db, cancellation: cancellation, capacity: { limit - rows.count }) { candidate, definition in
            rows.append(try sourceStore.hydratePlanCandidate(candidate, definition: definition, in: db))
        }
        return (rows, nil)
    }

    private mutating func run(in db: Database, cancellation: ContentSearchCancellation?, capacity: () -> Int,
                              receive: (TaskPlanCandidate, TaskDefinition) throws -> Void) throws {
        while capacity() > 0, remainingWork > 1, let position {
            try cancellation?.check()
            remainingWork -= 1
            switch position {
            case .recorded(let after):
                if let (candidate, definition) = try readRecorded(after: after, in: db) { try receive(candidate, definition) }
            case .derived(let task, let application, let after):
                try readDerived(task: task, application: application, after: after, capacity: capacity(),
                    in: db, cancellation: cancellation, receive: receive)
            }
        }
    }

    private mutating func readRecorded(after: OccurrenceRef?, in db: Database) throws -> (TaskPlanCandidate, TaskDefinition)? {
        guard let found = try store.nextPlanOccurrence(after: after, in: db) else {
            position = .derived(task: nil, application: nil, after: nil)
            return nil
        }
        let reference = found.reference
        position = .recorded(after: reference)
        let unresolved = query.includesUnresolved(found.timing.plan)
        guard query.contains(found.timing.plan) || unresolved else { return nil }
        guard let definition = try store.planDefinition(for: found, in: db),
              try predicate.matches(definition, reminders: !found.timing.reminders.isEmpty, in: db) else { return nil }
        return (.init(key: .init(reference: reference, priority: definition.priority, unresolved: unresolved), source: .recorded),
            definition)
    }

    private mutating func readDerived(task: ObjectRef?, application ordinal: Int?, after: RecurrenceCoordinate?, capacity: Int,
                                      in db: Database, cancellation: ContentSearchCancellation?,
                                      receive: (TaskPlanCandidate, TaskDefinition) throws -> Void) throws {
        guard let (object, application) = try store.planApplication(task: task, ordinal: ordinal, continuing: after != nil, in: db)
        else { position = nil; return }
        let rule = application.rule
        guard let definition = try store.planDefinition(for: object, in: db),
              try predicate.matches(definition, reminders: false, in: db) else {
            position = .derived(task: object, application: application.ordinal, after: nil)
            return
        }
        // 候选前置的时区转换也先占预算，预算耗尽时保旧位置供下页继续。
        let slotWork = rule.slotTimeZoneWork * (definition.lifecycle == nil ? 1 : 2)
        guard remainingTimeZoneWork >= rule.rangeTimeZoneWork + slotWork else { remainingWork = 0; return }
        remainingTimeZoneWork -= rule.rangeTimeZoneWork
        position = .derived(task: object, application: application.ordinal, after: nil)
        guard let candidateRange = try rule.candidateCoordinates(for: query), let range = try application.clip(candidateRange) else { return }
        let projected = try rule.derive(range, after: after,
            workLimit: min(capacity, remainingWork, remainingTimeZoneWork / slotWork))
        remainingWork -= projected.inspected
        remainingTimeZoneWork -= projected.inspected * slotWork
        for slot in projected.slots {
            try cancellation?.check()
            let unresolved = query.includesUnresolved(slot.plan)
            guard query.contains(slot.plan) || unresolved else { continue }
            if let target = try store.plannedSelection(slot, definition: definition, application: application, in: db) {
                let key = TaskPlanCandidate.Key(reference: target.reference, priority: definition.priority, unresolved: unresolved)
                try receive(.init(key: key, source: .derived(target)), definition)
            }
        }
        position = .derived(task: object, application: application.ordinal, after: projected.next)
    }
}

private extension TaskPlanPriorityScan {
    mutating func record(_ candidate: TaskPlanCandidate, limit: Int) throws {
        if let after, candidate.key <= after { return }
        guard !candidates.contains(where: { $0.key.reference == candidate.key.reference }) else {
            throw TaskPersistenceError.corruptRecord
        }
        let index = candidates.firstIndex { candidate.key < $0.key } ?? candidates.endIndex
        guard index <= limit else { return }
        candidates.insert(candidate, at: index)
        if candidates.count > limit + 1 { candidates.removeLast() }
    }
}

private extension TemporaryTaskStore {
    func hydratePlanCandidate(_ candidate: TaskPlanCandidate, definition: TaskDefinition? = nil, in db: Database) throws
        -> TaskRecurrencePlanItem {
        switch candidate.source {
        case .recorded:
            guard let snapshot = try aggregate(candidate.key.reference, in: db) else { throw TaskPersistenceError.corruptRecord }
            return .recorded(snapshot)
        case .derived(let selection):
            guard let current = try definition ?? planDefinition(for: selection.reference.task, in: db) else {
                throw TaskPersistenceError.corruptRecord
            }
            return .derived(definition: current, target: selection)
        }
    }
}
