import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import XCTest

final class TaskAttentionTests: XCTestCase {
    func testReasonBoundariesAndTheLastCivilDateInTheUpcomingWindow() throws {
        let utc = try PlanningTimeZone("UTC")
        let at = try instant("2026-01-01T12:00:00Z")
        let plan = try OccurrencePlan.interval(.init(start: instant("2025-12-31T20:00:00Z"), endExclusive: at, timeZone: utc))
        let deadline = OccurrenceDeadline.instant(at)
        let value = OccurrenceSchedule(plan: plan, deadline: deadline)
        let passed = try TaskAttentionQuery(lane: .planPassed, observedAt: at, zone: utc)
        let overdue = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: at, zone: utc)
        XCTAssertEqual(try passed.match(value, state: .pending)?.plan, true)
        XCTAssertNil(try overdue.match(value, state: .pending))
        XCTAssertNil(try passed.match(value, state: .cancelled))
        XCTAssertNil(try passed.match(.init(plan: .point(.init(instant: at, timeZone: utc)), deadline: nil), state: .pending))
        let upcoming = try TaskAttentionQuery(lane: .upcoming, observedAt: at, zone: utc)
        XCTAssertEqual(try upcoming.match(value, state: .inProgress)?.deadline, true)
        XCTAssertEqual(try upcoming.match(value, state: .inProgress)?.plan, false)

        let last = try date(7), lastLocal = OccurrenceDeadline.date(last, timeZone: utc)
        let outside = try OccurrenceDeadline.date(last, timeZone: .init("Etc/GMT+12"))
        let crosses = try OccurrenceDeadline.date(last, timeZone: .init("Pacific/Kiritimati"))
        let end = try instant("2026-01-08T00:00:00Z")
        XCTAssertEqual(try upcoming.match(.init(plan: .unscheduled, deadline: lastLocal), state: .pending)?.orderInstant, end)
        XCTAssertNil(try upcoming.match(.init(plan: .unscheduled, deadline: .instant(end)), state: .pending))
        XCTAssertNil(try upcoming.match(.init(plan: .unscheduled, deadline: outside), state: .pending))
        XCTAssertEqual(try upcoming.match(.init(plan: .unscheduled, deadline: crosses), state: .pending)?.orderInstant,
            try instant("2026-01-07T10:00:00Z"))
        let atEnd = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: end, zone: utc)
        XCTAssertNotNil(try atEnd.match(.init(plan: .unscheduled, deadline: lastLocal), state: .pending))
        XCTAssertNil(try atEnd.match(.init(plan: .unscheduled, deadline: .instant(end)), state: .pending))
    }

    func testDateDeadlineOrderingUsesTheRealBoundaryAndNeverChangesTheStoredDeadline() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let observed = try instant("2026-01-02T10:30:00Z")
        let query = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: observed, zone: .init("Etc/GMT+12"))
        let dayAcrossLine = try OccurrenceDeadline.date(date(2), timeZone: .init("Pacific/Kiritimati"))
        let smallerCivil = try OccurrenceDeadline.date(date(1), timeZone: .init("Etc/GMT+11"))
        let first = try seed(0, timing: .init(deadline: dayAcrossLine), in: store)
        let second = try seed(1, timing: .init(deadline: smallerCivil), in: store)
        let early = try all(query, in: store, limit: 1)
        XCTAssertEqual(early.map { $0.item.reference }, [first.occurrence.reference])
        let later = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: instant("2026-01-02T12:30:00Z"), zone: query.zone)
        let rows = try all(later, in: store, limit: 1)
        XCTAssertEqual(rows.map { $0.item.reference }, [second.occurrence.reference, first.occurrence.reference])
        XCTAssertEqual(rows.map(\.match.orderInstant), try [instant("2026-01-02T11:00:00Z"), instant("2026-01-02T10:00:00Z")])
        let stored = try XCTUnwrap(store.readTask(first.occurrence.reference))
        XCTAssertEqual(stored.occurrence.timing.deadline, dayAcrossLine)
    }

    func testSkippedDayAndDSTUseActualCrossings() throws {
        let apia = try PlanningTimeZone("Pacific/Apia"), utc = try PlanningTimeZone("UTC")
        let skipped = try CivilDate(year: 2011, month: 12, day: 30)
        let jump = try instant("2011-12-30T10:00:00Z")
        let due = OccurrenceSchedule(plan: .unscheduled, deadline: .date(skipped, timeZone: apia))
        let before = try TaskAttentionQuery(lane: .upcoming, observedAt: instant("2011-12-30T09:59:59Z"), zone: utc)
        XCTAssertEqual(try before.match(due, state: .pending)?.orderInstant, jump)
        let after = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: jump, zone: utc)
        XCTAssertEqual(try after.match(due, state: .pending)?.orderInstant, jump)
        for (month, day, boundary) in [(3, 8, "2026-03-09T04:00:00Z"), (11, 1, "2026-11-02T05:00:00Z")] {
            let end = try instant(boundary)
            let query = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: end, zone: utc)
            let deadline = try OccurrenceDeadline.date(.init(year: 2026, month: month, day: day), timeZone: .init("America/New_York"))
            XCTAssertEqual(try query.match(.init(plan: .unscheduled, deadline: deadline), state: .pending)?.orderInstant, end)
        }
    }

    func testPastBandsReachBeyondLegacyLimitAndIncludeVirtualAndPhysicalBoundaryRows() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let now = try instant("2026-01-28T10:00:00Z"), utc = try PlanningTimeZone("UTC")
        let ancient = try CivilDate(year: 2014, month: 1, day: 1)
        let recurring = try addRepeating(from: ancient, to: ancient.nextDay(), pattern: .daily, in: store)
        let edge = try instant("2026-01-01T00:00:00Z")
        let boxed = try OccurrencePlan.interval(.init(start: instant("2025-12-31T22:00:00Z"), endExclusive: edge, timeZone: utc))
        let physical = try seed(0, timing: .init(plan: boxed), in: store)
        let today = try addRepeating(from: CivilDate(year: 2025, month: 12, day: 31), to: date(1), pattern: .daily, in: store)
        let query = try TaskAttentionQuery(lane: .planPassed, observedAt: now, zone: utc)
        let rows = try all(query, in: store, limit: 2)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.prefix(2).contains { $0.item.reference == physical.occurrence.reference })
        XCTAssertTrue(rows.prefix(2).contains { $0.item.reference.task == today })
        let oldest = try XCTUnwrap(rows.last)
        XCTAssertEqual(oldest.item.reference.task, recurring)
        XCTAssertEqual(oldest.match.orderDay, try ancient.nextDay())
        XCTAssertNil(try store.readTask(oldest.item.reference))
    }

    func testPlanPassedCalendarIntervalsWorkAcrossDisplayAndRuleZones() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let timing = try CalendarRecurrenceTiming.interval(start: .init(hour: 9, minute: 0),
            end: .init(hour: 10, minute: 0), endDayOffset: 0)
        let object = try addRepeating(from: date(1), to: date(2), pattern: .daily, timing: timing, in: store)
        let query = try TaskAttentionQuery(lane: .planPassed, observedAt: instant("2026-01-03T12:00:00Z"),
            zone: .init("Asia/Shanghai"))
        let rows = try all(query, in: store, limit: 1)
        XCTAssertEqual(rows.map { $0.item.reference.task }, [object])
        XCTAssertEqual(rows.map(\.match.orderInstant), [try instant("2026-01-01T10:00:00Z")])
    }

    func testLastRepresentableDateDeadlineDoesNotBlockCurrentReads() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let due = try OccurrenceDeadline.date(.init(year: 9999, month: 12, day: 31), timeZone: .init("Pacific/Kiritimati"))
        _ = try seed(0, timing: .init(deadline: due), in: store)
        let now = try instant("2026-01-01T12:00:00Z"), utc = try PlanningTimeZone("UTC")
        for lane in [TaskAttentionLane.upcoming, .deadlineOverdue] {
            let query = try TaskAttentionQuery(lane: lane, observedAt: now, zone: utc)
            XCTAssertTrue(try all(query, in: store, limit: 1).isEmpty)
        }
        let cutoff = try instant("9999-12-31T10:00:00Z"), west = try PlanningTimeZone("Etc/GMT+12")
        let upcoming = try TaskAttentionQuery(lane: .upcoming, observedAt: instant("9999-12-31T09:59:59Z"),
            zone: west, upcomingDays: 1)
        XCTAssertEqual(try all(upcoming, in: store, limit: 1).first?.match.orderInstant, cutoff)
        let overdue = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: cutoff, zone: west, upcomingDays: 1)
        XCTAssertEqual(try all(overdue, in: store, limit: 1).first?.match.orderInstant, cutoff)
    }

    func testAbsoluteCutoffOrderingAndDateDeadlineRecrossingAtMidnightRollback() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let source = try PlanningTimeZone("America/St_Johns"), utc = try PlanningTimeZone("UTC")
        let first = try instant("1988-10-30T01:30:00Z"), second = try instant("1988-10-30T02:00:00Z")
        let firstItem = try seed(0, timing: .init(deadline: .instant(first)), in: store)
        let secondItem = try seed(1, timing: .init(deadline: .instant(second)), in: store)
        let upcoming = try TaskAttentionQuery(lane: .upcoming, observedAt: instant("1988-10-30T01:00:00Z"), zone: source)
        let past = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: instant("1988-10-30T03:40:00Z"), zone: source)
        let pastOverBand = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: instant("1988-11-26T16:00:00Z"), zone: source)
        XCTAssertEqual(try all(upcoming, in: store, limit: 1).map { $0.item.reference },
            [firstItem.occurrence.reference, secondItem.occurrence.reference])
        XCTAssertEqual(try all(past, in: store, limit: 1).map { $0.item.reference },
            [secondItem.occurrence.reference, firstItem.occurrence.reference])
        XCTAssertEqual(try all(pastOverBand, in: store, limit: 1).map { $0.item.reference },
            [secondItem.occurrence.reference, firstItem.occurrence.reference])
        let laterPlan = try OccurrencePlan.point(.init(instant: second, timeZone: source))
        let both = OccurrenceSchedule(plan: laterPlan, deadline: .instant(first))
        let match = try XCTUnwrap(upcoming.match(both, state: .pending))
        XCTAssertTrue(match.plan && match.deadline)
        XCTAssertEqual(match.orderInstant, first)

        let due = try OccurrenceDeadline.date(.init(year: 1988, month: 10, day: 29), timeZone: source)
        let schedule = OccurrenceSchedule(plan: .unscheduled, deadline: due)
        let rewind = try instant("1988-10-30T01:31:00Z"), last = try instant("1988-10-30T03:30:00Z")
        let brieflyOverdue = try TaskAttentionQuery(lane: .deadlineOverdue, observedAt: instant("1988-10-30T01:30:30Z"), zone: utc)
        XCTAssertEqual(try brieflyOverdue.match(schedule, state: .pending)?.orderInstant, first)
        XCTAssertEqual(try brieflyOverdue.nextChange(schedule, state: .pending), rewind)
        let effectiveAgain = try brieflyOverdue.observing(at: rewind)
        XCTAssertNil(try effectiveAgain.match(schedule, state: .pending))
        XCTAssertEqual(try effectiveAgain.nextChange(schedule, state: .pending), last)
    }

    func testEmptyScanDoesNotPretendCompleteAndExactContinuationChecksConnectionAndCancellation() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        for i in 0..<65 { _ = try seed(i, timing: .init(deadline: .date(date(2), timeZone: .init("UTC"))), in: store) }
        let query = try TaskAttentionQuery(lane: .upcoming, observedAt: instant("2026-01-01T12:00:00Z"), zone: .init("UTC"))
        let page = try store.listTaskAttention(query, limit: 2, after: nil, cancellation: .init())
        XCTAssertTrue(page.rows.isEmpty)
        let cursor = try XCTUnwrap(page.next)
        XCTAssertThrowsError(try other.listTaskAttention(query, limit: 2, after: cursor, cancellation: .init())) {
            XCTAssertEqual($0 as? TaskPlanDayQueryError, .staleCursor)
        }
        let cancelled = ContentSearchCancellation(); cancelled.cancel()
        XCTAssertThrowsError(try store.listTaskAttention(query, limit: 2, after: cursor, cancellation: cancelled)) {
            XCTAssertEqual($0 as? ContentSearchError, .cancelled)
        }
        let continued = try store.listTaskAttention(query, limit: 2, after: cursor, cancellation: .init())
        XCTAssertNotEqual(continued.next, cursor)
        _ = try seed(99, timing: .init(), in: other)
        XCTAssertThrowsError(try store.listTaskAttention(query, limit: 2, after: cursor, cancellation: .init())) {
            XCTAssertEqual($0 as? TaskPlanDayQueryError, .staleCursor)
        }
    }

    func testPauseAndMovedOccurrenceKeepBothDistinctExecutionsOnOneCivilDay() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let object = try addRepeating(from: date(1), to: date(10), pattern: .daily, in: store)
        let head = try store.readRecurringTask(.definition(object))
        let pause = try TaskRecurrenceChange(reference: .init(library: object.library, invocation: .fresh(), request: .fresh()),
            task: object, expected: head.commit, boundary: .init(track: head.rule.track, coordinate: .civil(date(4))), edit: .pause)
        guard case .committed = try store.changeRecurringTask(pause) else { return XCTFail("Expected the original rule's pause") }
        let query = try TaskAttentionQuery(lane: .planPassed, observedAt: instant("2026-01-06T03:00:00Z"), zone: .init("UTC"))
        let before = try all(query, in: store, limit: 2)
        XCTAssertEqual(before.map(\.match.orderDay.day), [4, 3, 2])
        let first = try XCTUnwrap(before.last)
        guard case .derived(_, let selection) = first.item else { return XCTFail("Expected an unmaterialized execution") }
        let movedPlan = try PlannedInterval(start: instant("2026-01-03T15:00:00Z"), endExclusive: instant("2026-01-03T16:00:00Z"),
            timeZone: .init("UTC"))
        let edit = TaskAggregateTimingEdit(reference: selection.reference, patch: .init(plan: .set(movedPlan)),
            context: .init(expectedRevision: .fresh(), newRevision: .fresh()), recurrenceTarget: selection)
        let stored = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.timing(edit))))
        XCTAssertEqual(stored.occurrence.reference, selection.reference)
        let after = try all(query, in: store, limit: 2)
        XCTAssertEqual(after.map(\.match.orderDay.day), [4, 3, 3])
        XCTAssertEqual(Set(after.map { $0.item.reference }).count, 3)
        XCTAssertEqual(after.filter { $0.item.reference == selection.reference }.first?.item, .recorded(stored))
        let remaining = try XCTUnwrap(after.first)
        XCTAssertNil(try store.readTask(remaining.item.reference))
    }

    private func all(_ query: TaskAttentionQuery, in store: TemporaryTaskStore, limit: Int) throws -> [TaskAttentionRow] {
        var cursor: TaskAttentionCursor?, rows: [TaskAttentionRow] = []
        for _ in 0..<220 {
            let page = try store.listTaskAttention(query, limit: limit, after: cursor, cancellation: .init())
            rows += page.rows
            guard let next = page.next else { return rows }
            XCTAssertNotEqual(next, cursor)
            cursor = next
        }
        XCTFail("Expected full query coverage")
        return rows
    }

    private func seed(_ i: Int, timing: OccurrenceTiming, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let initial = try TaskAggregateExamples.snapshot(i)
        let occurrence = try TaskOccurrence(definition: initial.definition, id: initial.occurrence.reference.occurrence,
            revision: initial.occurrence.revision, timing: timing)
        let value = try TaskAggregateSnapshot(definition: initial.definition, occurrence: occurrence, document: initial.document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(value))))
    }

    private func addRepeating(from: CivilDate, to: CivilDate, pattern: CalendarRecurrencePattern,
                              timing: CalendarRecurrenceTiming = .allDay(dayCount: 1),
                              in store: TemporaryTaskStore) throws -> ObjectRef {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Scheduled", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: from, pattern: pattern, timing: timing), endExclusive: .civilDay(to))
        let ref = CommitRequestRef(library: object.library, invocation: .fresh(), request: .fresh())
        let request = try TaskRecurrenceCreation(reference: ref, input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try store.createRecurringTask(request) else {
            XCTFail("Expected a committed rule"); throw TaskPersistenceError.unavailable
        }
        return object
    }

    private func date(_ day: Int) throws -> CivilDate { try .init(year: 2026, month: 1, day: day) }

    private func instant(_ text: String) throws -> Instant {
        try .init(XCTUnwrap(ISO8601DateFormatter().date(from: text)))
    }
}
