import Domain
import Foundation
import XCTest

final class DomainTaskPlanningTests: XCTestCase {
    func testSingleDayUsesNextCivilDayAsExclusiveEnd() throws {
        let day = try CivilDate(year: 2026, month: 11, day: 8)
        let single = try CivilDateInterval.singleDay(day)
        XCTAssertEqual(single.start, day)
        XCTAssertEqual(single.endExclusive, try CivilDate(year: 2026, month: 11, day: 9))
    }

    func testInclusiveDateRangeCoversFinalDayAcrossMonthBoundary() throws {
        let start = try CivilDate(year: 2024, month: 2, day: 28)
        let range = try CivilDateInterval(start: start, inclusiveEnd: CivilDate(year: 2024, month: 2, day: 29))
        XCTAssertEqual(range.endExclusive, try CivilDate(year: 2024, month: 3, day: 1))
        XCTAssertEqual(try CivilDate(year: 2026, month: 12, day: 31).nextDay(),
                       try CivilDate(year: 2027, month: 1, day: 1))
    }

    func testGregorianDateValidationRejectsNormalizationAndInvalidLeapDays() {
        let invalid = [(2026, 2, 29), (1900, 2, 29), (2026, 4, 31), (2026, 0, 1),
                       (2026, 13, 1), (2026, 11, 0), (0, 1, 1), (10000, 1, 1)]
        for (year, month, day) in invalid {
            XCTAssertThrowsError(try CivilDate(year: year, month: month, day: day)) { error in
                XCTAssertEqual(error as? DomainValidation, .invalidDate)
            }
        }
        XCTAssertNoThrow(try CivilDate(year: 2000, month: 2, day: 29))
    }

    func testDateRangeRejectsEmptyAndReversedExclusiveRanges() throws {
        let first = try CivilDate(year: 2026, month: 11, day: 8)
        let previous = try CivilDate(year: 2026, month: 11, day: 7)
        for end in [first, previous] {
            XCTAssertThrowsError(try CivilDateInterval(start: first, endExclusive: end)) { error in
                XCTAssertEqual(error as? DomainValidation, .invalidInterval)
            }
        }
        XCTAssertThrowsError(try CivilDateInterval(start: first, inclusiveEnd: previous))
        XCTAssertThrowsError(try CivilDateInterval.singleDay(CivilDate(year: 9999, month: 12, day: 31)))
    }

    func testTimedRangeRequiresEndAfterStartAndPointIsSeparate() throws {
        let start = try DomainExamples.instant(1_000)
        let zone = try PlanningTimeZone("Asia/Shanghai")
        let range = try PlannedInterval(start: start, endExclusive: DomainExamples.instant(1_600), timeZone: zone)
        XCTAssertEqual(range.endExclusive.value.timeIntervalSince1970, 1_600)
        XCTAssertNotEqual(OccurrencePlan.point(.init(instant: start, timeZone: zone)), .interval(range))
        for end in [1_000.0, 999.0] {
            XCTAssertThrowsError(try PlannedInterval(start: start,
                endExclusive: DomainExamples.instant(end), timeZone: zone)) { error in
                XCTAssertEqual(error as? DomainValidation, .invalidInterval)
            }
        }
    }

    func testInvalidInstantAndTimeZoneAreRejectedWithoutFallback() {
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try Instant(Date(timeIntervalSince1970: value))) { error in
                XCTAssertEqual(error as? DomainValidation, .invalidInstant)
            }
        }
        for identifier in ["", " ", "AreaChain/Unknown", " Asia/Shanghai "] {
            XCTAssertThrowsError(try PlanningTimeZone(identifier)) { error in
                XCTAssertEqual(error as? DomainValidation, .invalidTimeZone)
            }
        }
    }

    func testUnscheduledDoesNotInventDatesDeadlinesOrReminders() {
        let timing = OccurrenceTiming()
        XCTAssertEqual(timing.plan, .unscheduled)
        XCTAssertNil(timing.deadline)
        XCTAssertEqual(timing.reminders, [])
    }

    func testReplacingPlanPreservesIndependentDeadlineAndAbsoluteReminders() throws {
        let deadline = OccurrenceDeadline.instant(try DomainExamples.instant(10_000))
        let reminder = try DomainExamples.instant(500)
        let old = OccurrenceTiming(deadline: deadline, reminders: [reminder])
        let newPlan = OccurrencePlan.allDay(try .singleDay(CivilDate(year: 2026, month: 11, day: 8)))
        let changed = old.replacingPlan(newPlan)
        XCTAssertEqual(changed.plan, newPlan)
        XCTAssertEqual(changed.deadline, deadline)
        XCTAssertEqual(changed.reminders, [reminder])
        XCTAssertEqual(old.plan, .unscheduled)
    }

    func testDateDeadlinePreservesCivilDateAndItsExplicitTimeZone() throws {
        let date = try CivilDate(year: 2026, month: 11, day: 8)
        let zone = try PlanningTimeZone("Asia/Shanghai")
        let timing = OccurrenceTiming(deadline: .date(date, timeZone: zone))
        XCTAssertEqual(timing.deadline, .date(date, timeZone: zone))
        XCTAssertEqual(timing.plan, .unscheduled)
        XCTAssertEqual(zone.identifier, "Asia/Shanghai")
    }
}
