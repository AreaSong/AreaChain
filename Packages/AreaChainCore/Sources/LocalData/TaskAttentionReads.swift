import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TemporaryTaskStore: TaskAttentionPersistencePort {
    public func listTaskAttention(_ query: TaskAttentionQuery, limit: Int, after: TaskAttentionCursor?,
                                  cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        try taskRecurrenceStore.attentionPage(query, limit: limit, after: after, cancellation: cancellation)
    }
}

extension TaskRecurrenceStore {
    func attentionPage(_ query: TaskAttentionQuery, filter: TaskListFilter = .init(), limit: Int, after: TaskAttentionCursor?,
                       cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        guard (1...200).contains(limit) else { throw TaskAggregateError.invalidPageSize }
        try cancellation.check()
        return try queue.read { db in
            let stamp = try store.listReadStamp(in: db)
            if let after {
                guard after.query == query, after.filter == filter, after.limit == limit else { throw TaskPlanDayQueryError.cursorMismatch }
                guard after.stamp == stamp else { throw TaskPlanDayQueryError.staleCursor }
            }
            try query.verifyZoneData()
            try store.validateAggregateRead(db, cancellation: cancellation)
            let band = try query.lane == .upcoming ? query.futureBand : query.currentPastBand
            let cursor = after ?? .init(query: query, stamp: stamp, limit: limit, band: band, filter: filter)
            let predicate = try TaskListReadPredicate(filter, in: db, scope: store.scope)
            var read = try TaskAttentionRead(cursor: cursor, store: store, predicate: predicate)
            let result = try read.page(in: db, cancellation: cancellation)
            try cancellation.check()
            try query.verifyZoneData()
            guard try store.listReadStamp(in: db) == stamp else { throw TaskPlanDayQueryError.staleCursor }
            let evidence = filter.isActive ? TaskListFilterEvidence(library: store.scope.library, filter: filter, stamp: stamp) : nil
            return .init(rows: result.rows, next: result.next, nextChange: result.nextChange, filterEvidence: evidence)
        }
    }
}

private struct TaskAttentionRead {
    private(set) var cursor: TaskAttentionCursor
    let store: TemporaryTaskStore
    let predicate: TaskListReadPredicate
    private let candidateWindow: OccurrencePlanRange?
    private let earlierWindow: OccurrencePlanRange?
    private let earlierDay: CivilDate?
    private var remaining = 512
    private var zoneWork = 524_288
    private var change: Instant?
    private var query: TaskAttentionQuery { cursor.query }

    init(cursor: TaskAttentionCursor, store: TemporaryTaskStore, predicate: TaskListReadPredicate) throws {
        self.cursor = cursor; self.store = store; self.predicate = predicate
        let first = try TaskAttentionQuery.firstSupportedDay()
        let start = cursor.band.start, query = cursor.query
        let preceding = start > first ? try start.previousDay() : nil
        earlierDay = preceding
        switch query.lane {
        case .deadlineOverdue:
            candidateWindow = nil; earlierWindow = nil
        case .upcoming:
            candidateWindow = try .init(dates: cursor.band, zone: query.zone)
            earlierWindow = nil
        case .planPassed:
            // 以真实时刻排序的 UTC 段先投影到展示区，候选最终仍按真实事件重新归段。
            candidateWindow = try query.pastPlanWindow(.init(start: preceding ?? first, endExclusive: cursor.band.endExclusive))
            earlierWindow = try preceding.map { _ in try query.pastPlanWindow(.init(start: first, endExclusive: start)) }
        }
    }

    mutating func page(in db: Database, cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        while remaining > 1, let position = cursor.position {
            try cancellation.check()
            remaining -= 1
            switch position {
            case .recorded(let after): try readRecorded(after: after, in: db)
            case .derived(let task, let application, let after):
                try readDerived(task: task, ordinal: application, after: after, in: db)
            }
        }
        // 在同一段的物理行及规则应用都扫完前，尚不能证明候选的全局次序。
        guard cursor.position == nil else { return .init(rows: [], next: cursor, nextChange: change) }
        let selected = cursor.candidates.prefix(cursor.limit)
        let rows = try selected.map { candidate -> TaskAttentionRow in
            try cancellation.check()
            let item: TaskRecurrencePlanItem
            switch candidate.source {
            case .recorded:
                guard let snapshot = try store.aggregate(candidate.key.reference, in: db) else { throw TaskPersistenceError.corruptRecord }
                item = .recorded(snapshot)
            case .derived(let definition, let target): item = .derived(definition: definition, target: target)
            }
            return .init(item: item, match: candidate.key.match)
        }
        return try .init(rows: rows, next: next(after: selected.last?.key), nextChange: change)
    }

    private mutating func next(after key: TaskAttentionCursor.Key?) throws -> TaskAttentionCursor? {
        if cursor.candidates.count > cursor.limit {
            cursor.position = .recorded(after: nil); cursor.candidates = []; cursor.afterKey = key
            return cursor
        }
        guard query.lane != .upcoming, let earlier = cursor.earlier else { return nil }
        let band = try TaskAttentionQuery.pastBand(through: earlier)
        return .init(query: query, stamp: cursor.stamp, limit: cursor.limit, band: band, filter: cursor.filter)
    }

    private mutating func readRecorded(after: OccurrenceRef?, in db: Database) throws {
        guard let occurrence = try store.nextPlanOccurrence(after: after, in: db) else {
            cursor.position = query.lane == .deadlineOverdue ? nil : .derived(task: nil, application: nil, after: nil)
            return
        }
        let next = TaskPlanRangeCursor.Position.recorded(after: occurrence.reference)
        guard let definition = try store.planDefinition(for: occurrence, in: db),
              try predicate.matches(definition, reminders: !occurrence.timing.reminders.isEmpty, in: db) else {
            cursor.position = next
            return
        }
        var work = 0
        if query.lane != .planPassed, case .date = occurrence.timing.deadline { work += TaskAttentionQuery.dateBoundaryWork }
        if query.lane != .deadlineOverdue, case .allDay = occurrence.timing.plan { work += TaskAttentionQuery.civilBoundaryWork }
        guard zoneWork >= work else { remaining = 0; return }
        zoneWork -= work
        cursor.position = next
        let schedule = occurrence.timing.schedule
        try noteChange(schedule, state: occurrence.state)
        guard let match = try query.match(schedule, state: occurrence.state) else { return }
        try record(match, reference: occurrence.reference, source: .recorded)
    }

    private mutating func readDerived(task: ObjectRef?, ordinal: Int?, after: RecurrenceCoordinate?, in db: Database) throws {
        guard let (object, application) = try store.planApplication(task: task, ordinal: ordinal, continuing: after != nil, in: db),
              let candidateWindow else { cursor.position = nil; return }
        let rule = application.rule
        let next = TaskPlanRangeCursor.Position.derived(task: object, application: application.ordinal, after: nil)
        guard let definition = try store.planDefinition(for: object, in: db),
              try predicate.matches(definition, reminders: false, in: db),
              query.lane != .planPassed || rule.hasPlanEnd else {
            cursor.position = next
            return
        }
        let planWork = rule.hasAllDayPlan ? TaskAttentionQuery.civilBoundaryWork : 0
        let perSlot = rule.slotTimeZoneWork * (definition.lifecycle == nil ? 1 : 2) + planWork
        let setup = rule.rangeTimeZoneWork * (earlierWindow != nil && after == nil ? 2 : 1)
        guard zoneWork >= setup + perSlot else { remaining = 0; return }
        zoneWork -= setup
        cursor.position = next
        if let earlierWindow, let earlierDay, after == nil,
           let range = try rule.candidateCoordinates(for: earlierWindow), let clipped = try application.clip(range),
           rule.hasCoordinates(in: clipped) {
            noteEarlier(earlierDay)
        }
        guard let coordinates = try rule.candidateCoordinates(for: candidateWindow),
              let range = try application.clip(coordinates) else { return }
        let page = try rule.derive(range, after: after, workLimit: min(remaining, zoneWork / perSlot))
        remaining -= page.inspected; zoneWork -= page.inspected * perSlot
        for slot in page.slots {
            let schedule = OccurrenceSchedule(plan: slot.plan, deadline: nil)
            let match = try query.match(schedule, state: .pending)
            let changes = try query.nextChange(schedule, state: .pending)
            guard match.map({ isInBand($0.sortDay) }) == true || changes != nil || candidateWindow.includesUnresolved(slot.plan),
                  let target = try store.plannedSelection(slot, definition: definition, application: application, in: db)
            else { continue }
            noteChange(changes)
            guard let match else { continue }
            try record(match, reference: target.reference, source: .derived(definition, target))
        }
        cursor.position = .derived(task: object, application: application.ordinal, after: page.next)
    }

    private func isInBand(_ day: CivilDate) -> Bool {
        query.lane == .upcoming || (cursor.band.start <= day && day < cursor.band.endExclusive)
    }

    private mutating func noteEarlier(_ day: CivilDate) {
        cursor.earlier = max(cursor.earlier ?? day, day)
    }

    private mutating func noteChange(_ schedule: OccurrenceSchedule, state: OccurrenceState) throws {
        noteChange(try query.nextChange(schedule, state: state))
    }

    private mutating func noteChange(_ instant: Instant?) {
        if let instant { change = min(change ?? instant, instant) }
    }

    private mutating func record(_ match: TaskAttentionMatch, reference: OccurrenceRef,
                                 source: TaskAttentionCursor.Source) throws {
        guard isInBand(match.sortDay) else {
            if query.lane != .upcoming, match.sortDay < cursor.band.start { noteEarlier(match.sortDay) }
            return
        }
        let key = TaskAttentionCursor.Key(match: match, reference: reference)
        if let after = cursor.afterKey, !after.precedes(key, lane: query.lane) { return }
        guard !cursor.candidates.contains(where: { $0.key.reference == reference }) else { throw TaskPersistenceError.corruptRecord }
        let lane = query.lane
        let index = cursor.candidates.firstIndex { key.precedes($0.key, lane: lane) } ?? cursor.candidates.endIndex
        guard index <= cursor.limit else { return }
        cursor.candidates.insert(.init(key: key, source: source), at: index)
        if cursor.candidates.count > cursor.limit + 1 { cursor.candidates.removeLast() }
    }
}

private extension TaskRecurrenceRule {
    var hasPlanEnd: Bool {
        switch schedule {
        case .calendar(_, _, .point), .elapsed(_, _, .point): false
        default: true
        }
    }

    var hasAllDayPlan: Bool {
        switch schedule {
        case .calendar(_, _, .allDay), .elapsed(_, _, .allDay): true
        default: false
        }
    }

    func hasCoordinates(in range: RecurrenceCoordinateRange) -> Bool {
        switch (schedule, range) {
        case (.calendar(let anchor, _, _), .civil(let dates)):
            if case .civilDay(let end) = endExclusive { return max(dates.start, anchor) < min(dates.endExclusive, end) }
            return anchor < dates.endExclusive
        case (.elapsed(let anchor, _, _), .elapsed(let times)):
            if case .instant(let end) = endExclusive { return max(times.lowerBound, anchor) < min(times.upperBound, end) }
            return anchor < times.upperBound
        default: return false
        }
    }
}
