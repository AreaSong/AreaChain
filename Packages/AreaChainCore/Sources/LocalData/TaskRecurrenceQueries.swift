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

extension TaskRecurrenceStore {
    func planPage(_ query: OccurrencePlanRange, limit: Int, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        return try queue.read { db in
            try query.verifyZoneData()
            let stamp = try store.listReadStamp(in: db)
            if let after {
                guard after.query == query else { throw TaskPlanDayQueryError.cursorMismatch }
                guard after.stamp == stamp else { throw TaskPlanDayQueryError.staleCursor }
            }
            try store.validateAggregateRead(db)
            var read = TaskRecurrencePlanRead(query: query, limit: limit, store: store, position: after?.position ?? .recorded(after: nil))
            try read.run(in: db)
            try query.verifyZoneData()
            guard try store.listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
            return .init(items: read.items, unresolved: read.unresolved,
                next: read.position.map { .init(query: query, position: $0, stamp: stamp) })
        }
    }
}

private struct TaskRecurrencePlanRead {
    let query: OccurrencePlanRange
    let limit: Int
    let store: TemporaryTaskStore
    var position: TaskPlanRangeCursor.Position?
    private(set) var items: [TaskRecurrencePlanItem] = []
    private(set) var unresolved: [TaskRecurrencePlanItem] = []
    private var remainingWork = 512
    private var remainingTimeZoneWork = 524_288

    private var space: Int { limit - items.count - unresolved.count }

    init(query: OccurrencePlanRange, limit: Int, store: TemporaryTaskStore, position: TaskPlanRangeCursor.Position) {
        self.query = query
        self.limit = limit
        self.store = store
        self.position = position
    }

    mutating func run(in db: Database) throws {
        while space > 0, remainingWork > 1, let position {
            remainingWork -= 1
            switch position {
            case .recorded(let after): try readRecorded(after: after, in: db)
            case .derived(let task, let application, let after): try readDerived(task: task, application: application, after: after, in: db)
            }
        }
    }

    private mutating func readRecorded(after: OccurrenceRef?, in db: Database) throws {
        guard let found = try store.nextPlanOccurrence(after: after, in: db) else {
            position = .derived(task: nil, application: nil, after: nil)
            return
        }
        let reference = found.reference
        position = .recorded(after: reference)
        guard try store.planDefinition(for: found, in: db) != nil else { return }
        guard query.contains(found.timing.plan) || query.includesUnresolved(found.timing.plan) else { return }
        guard let snapshot = try store.aggregate(reference, in: db) else { throw TaskPersistenceError.corruptRecord }
        append(.recorded(snapshot))
    }

    private mutating func readDerived(task: ObjectRef?, application ordinal: Int?, after: RecurrenceCoordinate?, in db: Database) throws {
        guard let (object, application) = try store.planApplication(task: task, ordinal: ordinal, continuing: after != nil, in: db)
        else { position = nil; return }
        let rule = application.rule
        guard let definition = try store.planDefinition(for: object, in: db) else {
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
            workLimit: min(space, remainingWork, remainingTimeZoneWork / slotWork))
        remainingWork -= projected.inspected
        remainingTimeZoneWork -= projected.inspected * slotWork
        for slot in projected.slots {
            guard query.contains(slot.plan) || query.includesUnresolved(slot.plan) else { continue }
            if let target = try store.plannedSelection(slot, definition: definition, application: application, in: db) {
                append(.derived(definition: definition, target: target))
            }
        }
        position = .derived(task: object, application: application.ordinal, after: projected.next)
    }

    private mutating func append(_ row: TaskRecurrencePlanItem) {
        if query.includesUnresolved(row.plan) { unresolved.append(row) } else { items.append(row) }
    }
}
