import Domain
import Foundation
import XCTest

final class CivilCalendarGridTests: XCTestCase {
    func testWeeksUseCivilDaysAndExplicitFirstWeekdayAcrossYears() throws {
        let selected = try date(2027, 1, 1)
        let sunday = try CivilCalendarGrid.week(containing: selected, firstWeekday: 1)
        let monday = try CivilCalendarGrid.week(containing: selected, firstWeekday: 2)
        XCTAssertEqual(sunday.start, try date(2026, 12, 27))
        XCTAssertEqual(sunday.endExclusive, try date(2027, 1, 3))
        XCTAssertEqual(monday.start, try date(2026, 12, 28))
        XCTAssertEqual(monday.endExclusive, try date(2027, 1, 4))
        XCTAssertEqual(try CivilCalendarGrid.shiftMonth(date(2028, 1, 31), by: 1), try date(2028, 2, 29))
        XCTAssertEqual(try CivilCalendarGrid.month(containing: date(2028, 2, 29)).endExclusive, try date(2028, 3, 1))
        XCTAssertEqual(try CivilCalendarGrid.shift(date(2011, 12, 29), by: 1), try date(2011, 12, 30))
    }

    func testPlannedIntervalsAndPointsUseRealHalfOpenCivilBounds() throws {
        let spring = try range(date(2026, 3, 8), zone: "America/New_York")
        XCTAssertTrue(try spring.contains(point("2026-03-08T05:00:00Z")))
        XCTAssertTrue(try spring.contains(point("2026-03-09T03:59:59Z")))
        XCTAssertFalse(try spring.contains(point("2026-03-09T04:00:00Z")))
        let fall = try range(date(2026, 11, 1), zone: "America/New_York")
        XCTAssertTrue(try fall.contains(point("2026-11-02T04:59:59Z")))
        XCTAssertFalse(try fall.contains(point("2026-11-02T05:00:00Z")))
        XCTAssertFalse(try range(date(2011, 12, 30), zone: "Pacific/Apia").contains(point("2011-12-30T10:00:00Z")))
        let overnight = try OccurrencePlan.interval(.init(start: instant("2026-03-08T23:30:00Z"),
            endExclusive: instant("2026-03-09T00:15:00Z"), timeZone: PlanningTimeZone("UTC")))
        XCTAssertTrue(try range(date(2026, 3, 9), zone: "UTC").contains(overnight))
        XCTAssertFalse(try range(date(2026, 3, 9), zone: "America/New_York").contains(overnight))
        XCTAssertFalse(spring.contains(.unscheduled))
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> CivilDate {
        try .init(year: year, month: month, day: day)
    }

    private func range(_ day: CivilDate, zone: String) throws -> OccurrencePlanRange {
        try .init(dates: .init(start: day, endExclusive: day.nextDay()), zone: PlanningTimeZone(zone))
    }

    private func instant(_ raw: String) throws -> Instant {
        try .init(XCTUnwrap(ISO8601DateFormatter().date(from: raw)))
    }

    private func point(_ raw: String) throws -> OccurrencePlan {
        try .point(.init(instant: instant(raw), timeZone: PlanningTimeZone("UTC")))
    }
}
