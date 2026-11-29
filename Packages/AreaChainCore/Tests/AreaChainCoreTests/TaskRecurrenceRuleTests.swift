import CoreContracts
import Domain
import Foundation
@testable import LocalData
import XCTest

final class TaskRecurrenceRuleTests: XCTestCase {
    func testCalendarPatternsDoNotTurnInvalidDaysIntoMonthEnd() throws {
        let first = try day(2024, 1, 1), leap = try day(2024, 2, 29)
        let day31 = try calendar(.monthly(.day(31)), anchor: first)
        XCTAssertNil(try day31.slot(at: .civil(leap)))
        XCTAssertNotNil(try day31.slot(at: .civil(day(2024, 3, 31))))
        let last = try calendar(.monthly(.lastDay), anchor: first)
        XCTAssertNotNil(try last.slot(at: .civil(leap)))
        XCTAssertNil(try last.slot(at: .civil(day(2024, 2, 28))))
        let secondTuesday = try calendar(.monthly(.weekday(.tuesday, ordinal: 2)), anchor: first)
        XCTAssertNotNil(try secondTuesday.slot(at: .civil(day(2024, 2, 13))))
        XCTAssertNil(try secondTuesday.slot(at: .civil(day(2024, 2, 6))))
        let fifthMonday = try calendar(.monthly(.weekday(.monday, ordinal: 5)), anchor: first)
        XCTAssertNil(try fifthMonday.slot(at: .civil(day(2024, 2, 26))))
        let yearly = try calendar(.yearly(month: 2, .day(29)), anchor: first)
        XCTAssertNotNil(try yearly.slot(at: .civil(leap)))
        XCTAssertNil(try yearly.slot(at: .civil(day(2025, 2, 28))))
        XCTAssertNotNil(try yearly.slot(at: .civil(day(2028, 2, 29))))
    }

    func testLocalDSTGapMovesToFirstValidTimeAndFoldUsesFirstInstant() throws {
        let gap = try day(2026, 3, 8), fold = try day(2025, 11, 2)
        let shifted = try calendar(.daily, anchor: gap, zone: "America/New_York", timing: .point(.init(hour: 2, minute: 30)))
        XCTAssertEqual(try shifted.slot(at: .civil(gap))?.plan,
                       try .point(.init(instant: time("2026-03-08T07:00:00Z"), timeZone: shifted.timeZone)))
        let repeated = try calendar(.daily, anchor: fold, zone: "America/New_York", timing: .point(.init(hour: 1, minute: 30)))
        XCTAssertEqual(try repeated.slot(at: .civil(fold))?.plan,
                       try .point(.init(instant: time("2025-11-02T05:30:00Z"), timeZone: repeated.timeZone)))
        let interval = try calendar(.daily, anchor: gap, zone: "America/New_York",
            timing: .interval(start: .init(hour: 2, minute: 40), end: .init(hour: 4, minute: 0), endDayOffset: 0))
        XCTAssertEqual(try interval.slot(at: .civil(gap))?.plan,
            try .interval(.init(start: time("2026-03-08T07:00:00Z"), endExclusive: time("2026-03-08T08:00:00Z"), timeZone: interval.timeZone)))
    }

    func testDeletedCivilDayDoesNotProduceAnAllDayOrTimedOpportunity() throws {
        let skipped = try day(2011, 12, 30), prior = try day(2011, 12, 29)
        let rule = try calendar(.daily, anchor: prior, zone: "Pacific/Apia")
        let timed = try calendar(.daily, anchor: prior, zone: "Pacific/Apia", timing: .point(.init(hour: 9, minute: 0)))
        XCTAssertNotNil(try rule.slot(at: .civil(prior)))
        XCTAssertNil(try rule.slot(at: .civil(skipped)))
        XCTAssertNil(try timed.slot(at: .civil(skipped)))
        XCTAssertNotNil(try timed.slot(at: .civil(day(2011, 12, 31))))
    }

    func testElapsedAndCivilTimeAreIndependentAcrossDST() throws {
        let first = try day(2026, 3, 7), next = try day(2026, 3, 8), zone = try PlanningTimeZone("America/New_York")
        let civil = try calendar(.daily, anchor: first, zone: zone.identifier, timing: .point(.init(hour: 9, minute: 0)))
        let elapsed = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: zone,
            schedule: .elapsed(anchor: time("2026-03-07T14:00:00Z"), everySeconds: 86_400, timing: .point))
        XCTAssertEqual(try civil.slot(at: .civil(next))?.plan, try .point(.init(instant: time("2026-03-08T13:00:00Z"), timeZone: zone)))
        XCTAssertEqual(try elapsed.slot(at: .elapsed(1))?.plan, try .point(.init(instant: time("2026-03-08T14:00:00Z"), timeZone: zone)))
    }

    func testAnEmptyBoundedPageStillReturnsAnUnprocessedPosition() throws {
        let start = try day(2026, 3, 3), nextMonday = try day(2026, 3, 9)
        let weekly = try calendar(.weekly([.monday]), anchor: start)
        let range = try RecurrenceCoordinateRange.civil(.init(start: start, inclusiveEnd: nextMonday))
        let first = try weekly.derive(range, workLimit: 1)
        XCTAssertEqual(first.slots, [])
        XCTAssertEqual(first.inspected, 1)
        XCTAssertEqual(first.next, .civil(start))
        let second = try weekly.derive(range, after: first.next, workLimit: 10)
        XCTAssertEqual(second.slots.map(\.key.coordinate), [.civil(nextMonday)])
        XCTAssertEqual(second.inspected, 6)
        XCTAssertNil(second.next)
        XCTAssertThrowsError(try weekly.derive(range, workLimit: Int.max))
    }

    func testElapsedPagingJumpsToTheRequestedRangeAndRejectsAnUnrepresentablePeriod() throws {
        let anchor = try Instant(Date(timeIntervalSince1970: 0)), zone = try PlanningTimeZone("UTC")
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: zone, schedule: .elapsed(anchor: anchor,
            everySeconds: 60, timing: .interval(seconds: 25)))
        let lower = try Instant(Date(timeIntervalSince1970: 1_800_000_002))
        let upper = try Instant(Date(timeIntervalSince1970: 1_800_000_121))
        let first = try rule.derive(.elapsed(lower..<upper), workLimit: 1)
        XCTAssertEqual(first.inspected, 1)
        XCTAssertEqual(first.next, .elapsed(30_000_001))
        let second = try rule.derive(.elapsed(lower..<upper), after: first.next, workLimit: 1)
        XCTAssertEqual(second.slots.first?.key.coordinate, .elapsed(30_000_002))
        XCTAssertNil(second.next)
        XCTAssertThrowsError(try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: zone,
            schedule: .elapsed(anchor: anchor, everySeconds: Int.max, timing: .point)))
    }

    func testOccurrenceNamesAreStableAcrossChangedCalendarRulesAndMatchIndependentVectors() throws {
        let task = try ObjectRef(library: .init(validating: "11223344-5566-4788-99aa-bbccddeeff00"),
                                 object: .init(validating: "10000000-0000-4000-8000-000000000001"))
        let track = try RecurrenceTrackID(validating: "20000000-0000-4000-8000-000000000001")
        let coordinate = try RecurrenceCoordinate.civil(day(2026, 3, 8))
        let daily = try calendar(.daily, anchor: day(2026, 3, 1), track: track)
        let sunday = try calendar(.weekly([.sunday]), anchor: day(2026, 3, 1), track: track, timing: .point(.init(hour: 9, minute: 0)))
        let former = try XCTUnwrap(daily.slot(at: coordinate)), changed = try XCTUnwrap(sunday.slot(at: coordinate))
        XCTAssertEqual(former.key, changed.key)
        XCTAssertNotEqual(former.ruleRevision, changed.ruleRevision)
        XCTAssertNotEqual(former.plan, changed.plan)
        let named = RecurrenceOccurrenceIdentity.reference(task: task, key: former.key)
        XCTAssertEqual(named.occurrence.rawValue.uuidString, "21F9CFE7-4A01-88FE-8715-C61E825E8EF9")
        XCTAssertEqual(named, RecurrenceOccurrenceIdentity.reference(task: task, key: changed.key))
        let elapsed = RecurrenceOccurrenceIdentity.reference(task: task, key: .init(track: track, coordinate: .elapsed(987_654)))
        XCTAssertEqual(elapsed.occurrence.rawValue.uuidString, "EEBEA2F1-964C-871E-AF5B-43CE1723E425")
        XCTAssertNotEqual(named, RecurrenceOccurrenceIdentity.reference(task: task, key: .init(track: .fresh(), coordinate: coordinate)))
    }

    private func calendar(_ pattern: CalendarRecurrencePattern, anchor: CivilDate, track: RecurrenceTrackID = .fresh(), zone: String = "UTC",
                          timing: CalendarRecurrenceTiming = .allDay(dayCount: 1)) throws -> TaskRecurrenceRule {
        try .init(revision: .fresh(), track: track, timeZone: .init(zone), schedule: .calendar(anchor: anchor, pattern: pattern, timing: timing))
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) throws -> CivilDate {
        try .init(year: year, month: month, day: day)
    }

    private func time(_ iso: String) throws -> Instant { try .init(XCTUnwrap(ISO8601DateFormatter().date(from: iso))) }
}
