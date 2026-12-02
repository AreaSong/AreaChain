import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class TaskOrderedPlanReadTests: XCTestCase {
    func testPriorityPagesProveAllSourcesBeforeEmittingAndKeepUnresolvedLast() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let query = try range()
        let first = try seed(1, priority: .unmarked, in: store)
        let second = try seed(2, priority: .important, in: store)
        let third = try seed(3, priority: .importantAndUrgent, in: store)
        for index in 20..<533 {
            _ = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot(index)))))
        }
        let ordinaryRule = try repeatTask(4, timing: .allDay(dayCount: 1), zone: "UTC", in: store)
        let gap = try CalendarRecurrenceTiming.interval(start: .init(hour: 2, minute: 10),
            end: .init(hour: 2, minute: 40), endDayOffset: 0)
        let gapRule = try repeatTask(5, timing: gap, zone: "America/New_York", ending: 9, in: store)
        let otherGap = try repeatTask(6, timing: gap, zone: "America/New_York", ending: 9, in: store)
        let filter = TaskListFilter(reminders: .unset)

        let clock = ContinuousClock()
        let stableStart = clock.now
        let stable = try collect(.stable, query: query, filter: filter, in: store)
        let stableTime = stableStart.duration(to: clock.now)
        let orderedStart = clock.now
        let ordered = try collect(.priority, query: query, filter: filter, in: store)
        let orderedTime = orderedStart.duration(to: clock.now)
        print("plan-priority-comparison physical=516 applications=3 matches=7 limit=2 stable_calls=\(stable.count)"
            + " stable_time=\(stableTime) priority_calls=\(ordered.count) priority_time=\(orderedTime)")

        XCTAssertTrue(ordered.first?.items.isEmpty == true && ordered.first?.unresolved.isEmpty == true)
        XCTAssertNotNil(ordered.first?.next)
        let unsorted = stable.flatMap(\.items), sorted = ordered.flatMap(\.items)
        XCTAssertEqual(Array(unsorted.prefix(3)).map(\.reference), [first, second, third])
        let repeatRefs = unsorted.filter { $0.reference.task == ordinaryRule }.map(\.reference)
            .sorted { $0.occurrence.rawValue.uuidString < $1.occurrence.rawValue.uuidString }
        XCTAssertEqual(repeatRefs.count, 2)
        XCTAssertEqual(sorted.map(\.reference), [third] + repeatRefs + [second, first])
        let unresolved = ordered.flatMap(\.unresolved)
        XCTAssertEqual(unresolved.map { $0.reference.task }, [gapRule, otherGap])
        let firstUnresolved = try XCTUnwrap(ordered.firstIndex { !$0.unresolved.isEmpty })
        XCTAssertTrue(ordered.dropFirst(firstUnresolved + 1).allSatisfy { $0.items.isEmpty })
        XCTAssertEqual(Set(stable.flatMap(\.unresolved).map(\.reference)), Set(unresolved.map(\.reference)))
        for ref in repeatRefs + unresolved.map(\.reference) { XCTAssertNil(try store.readTask(ref)) }
    }

    func testPriorityCursorBindsAllInputsAndRejectsCancellationDuringTheScan() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), external = try fixture.open()
        defer { try? store.close(); try? external.close() }
        for index in 1...3 { _ = try seed(index, priority: .important, in: store) }
        let query = try range(), filter = TaskListFilter(priority: .p2)
        let first = try store.listTaskPlans(in: query, filter: filter, order: .priority, limit: 1, after: nil, cancellation: .init())
        let cursor = try XCTUnwrap(first.next)
        XCTAssertEqual(first.items.count, 1)
        XCTAssertEqual(first.filterEvidence?.filter, filter)
        XCTAssertThrowsError(try store.listTaskPlans(in: query, limit: 1, after: cursor)) {
            XCTAssertEqual($0 as? TaskPlanDayQueryError, .cursorMismatch)
        }
        let differentZone = try OccurrencePlanRange(dates: query.dates, zone: .init("Asia/Shanghai"))
        let narrower = try OccurrencePlanRange(dates: .init(start: query.dates.start, endExclusive: day(9)), zone: query.zone)
        for (scope, conditions, order, limit) in [
            (differentZone, filter, TaskPlanRangeOrder.priority, 1),
            (narrower, filter, .priority, 1),
            (query, TaskListFilter(), .priority, 1),
            (query, filter, .priority, 2),
            (query, filter, .stable, 1)
        ] {
            XCTAssertThrowsError(try store.listTaskPlans(in: scope, filter: conditions, order: order, limit: limit,
                after: cursor, cancellation: .init())) { XCTAssertEqual($0 as? TaskPlanDayQueryError, .cursorMismatch) }
        }
        XCTAssertThrowsError(try external.listTaskPlans(in: query, filter: filter, order: .priority, limit: 1,
            after: cursor, cancellation: .init())) { XCTAssertEqual($0 as? TaskPlanDayQueryError, .staleCursor) }
        _ = try seed(8, priority: .important, in: external)
        XCTAssertThrowsError(try store.listTaskPlans(in: query, filter: filter, order: .priority, limit: 1,
            after: cursor, cancellation: .init())) { XCTAssertEqual($0 as? TaskPlanDayQueryError, .staleCursor) }

        let token = ContentSearchCancellation()
        store.queue.writeWithoutTransaction { db in
            db.trace { event in
                if case .statement(let statement) = event, statement.sql.contains("ORDER BY task,occurrence LIMIT 1") { token.cancel() }
            }
        }
        defer { store.queue.writeWithoutTransaction { $0.trace(options: []) } }
        XCTAssertFalse(token.isCancelled)
        XCTAssertThrowsError(try store.listTaskPlans(in: query, filter: filter, order: .priority, limit: 1,
            after: nil, cancellation: token)) { XCTAssertEqual($0 as? ContentSearchError, .cancelled) }
        XCTAssertTrue(token.isCancelled)
    }

    private func collect(_ order: TaskPlanRangeOrder, query: OccurrencePlanRange, filter: TaskListFilter,
                         in store: TemporaryTaskStore) throws -> [TaskPlanRangePage] {
        var pages: [TaskPlanRangePage] = []
        for _ in 0..<50 {
            let previous = pages.last?.next
            let page = try store.listTaskPlans(in: query, filter: filter, order: order, limit: 2, after: previous, cancellation: .init())
            XCTAssertEqual(page.filterEvidence?.filter, filter)
            XCTAssertNotEqual(page.next, previous)
            pages.append(page)
            if page.next == nil { return pages }
        }
        throw TaskPersistenceError.unavailable
    }

    private func seed(_ index: Int, priority: TaskPriority, in store: TemporaryTaskStore) throws -> OccurrenceRef {
        let initial = try TaskAggregateExamples.snapshot(index)
        let definition = try TaskDefinition(reference: initial.definition.reference, title: initial.definition.title,
            kind: .oneTime, priority: priority)
        let plan = try OccurrencePlan.allDay(.init(start: day(8), endExclusive: day(9)))
        let occurrence = try TaskOccurrence(definition: definition, id: initial.occurrence.reference.occurrence,
            revision: initial.occurrence.revision, timing: .init(plan: plan))
        let item = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: initial.document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(item)))).occurrence.reference
    }

    private func repeatTask(_ index: Int, timing: CalendarRecurrenceTiming, zone: String, ending: Int = 10,
                            in store: TemporaryTaskStore) throws -> ObjectRef {
        let initial = try TaskAggregateExamples.snapshot(index)
        let definition = try TaskDefinition(reference: initial.definition.reference, title: "Rule \(index)", kind: .repeating,
            priority: .importantAndUrgent)
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init(zone),
            schedule: .calendar(anchor: day(8), pattern: .daily, timing: timing), endExclusive: .civilDay(day(ending)))
        let request = try TaskRecurrenceCreation(reference: .init(library: definition.reference.object.library, invocation: .fresh(),
            request: .fresh()), input: .init(definition: definition, document: initial.document, rule: rule))
        guard case .committed = try store.createRecurringTask(request) else { throw TaskPersistenceError.unavailable }
        return definition.reference.object
    }

    private func day(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 3, day: day) }
    private func range() throws -> OccurrencePlanRange { try .init(dates: .init(start: day(8), endExclusive: day(10)), zone: .init("UTC")) }
}
