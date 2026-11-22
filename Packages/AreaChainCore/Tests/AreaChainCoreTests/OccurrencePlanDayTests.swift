import Domain
import XCTest

final class OccurrencePlanDayTests: XCTestCase {
    func testUTCUsesTheProlepticGregorianDayAtSupportedYearEdges() throws {
        for (year, month, day, epoch) in [
            (1, 1, 1, -62_135_596_800.0), (4, 2, 29, -62_035_891_200.0),
            (1582, 10, 10, -12_219_724_800.0), (1970, 1, 1, 0.0), (9999, 12, 31, 253_402_214_400.0)
        ] {
            let query = try selection(year, month, day, "UTC")
            let expected = try DomainExamples.instant(epoch)..<DomainExamples.instant(epoch + 86_400)
            XCTAssertEqual(query.instantSpans, [expected])
            XCTAssertTrue(query.contains(.point(.init(instant: expected.lowerBound, timeZone: query.zone))))
            XCTAssertFalse(query.contains(.point(.init(instant: expected.upperBound, timeZone: query.zone))))
        }
    }

    func testVariableLengthDaysAndMidnightGapHaveExactHalfOpenBoundaries() throws {
        let spring = try selection(2026, 3, 8, "America/Los_Angeles")
        let autumn = try selection(2026, 11, 1, "America/Los_Angeles")
        let midnightGap = try selection(2018, 11, 4, "America/Sao_Paulo")
        assertHours(spring, 23); assertHours(autumn, 25); assertHours(midnightGap, 23)
        XCTAssertEqual(spring.instantSpans.first?.lowerBound, try DomainExamples.instant(1_772_956_800))
        XCTAssertEqual(midnightGap.instantSpans.first?.lowerBound, try DomainExamples.instant(1_541_300_400))
        let bounds = try XCTUnwrap(spring.instantSpans.first)
        let previous = try offset(bounds.lowerBound, -1), following = try offset(bounds.upperBound, 1)
        let planZone = try PlanningTimeZone("Asia/Shanghai")
        XCTAssertFalse(spring.contains(.interval(try .init(start: previous, endExclusive: bounds.lowerBound, timeZone: planZone))))
        XCTAssertFalse(spring.contains(.interval(try .init(start: bounds.upperBound, endExclusive: following, timeZone: planZone))))
        XCTAssertTrue(spring.contains(.interval(try .init(start: previous, endExclusive: following, timeZone: planZone))))
        XCTAssertTrue(spring.contains(.point(.init(instant: bounds.lowerBound, timeZone: planZone))))
    }

    func testSkippedDateHasOnlyCivilAllDayMatches() throws {
        let skipped = try selection(2011, 12, 30, "Pacific/Apia")
        XCTAssertTrue(skipped.instantSpans.isEmpty)
        XCTAssertFalse(skipped.contains(.unscheduled))
        XCTAssertTrue(skipped.contains(.allDay(try .singleDay(skipped.day))))
        XCTAssertFalse(skipped.contains(.allDay(try .singleDay(skipped.day.nextDay()))))
        let before = try DomainExamples.instant(1_325_000_000), after = try DomainExamples.instant(1_325_500_000)
        XCTAssertFalse(skipped.contains(.interval(try .init(start: before, endExclusive: after, timeZone: skipped.zone))))
    }

    func testHistoricalBackshiftCanCreateADisjointOrExtendedLocalDay() throws {
        let juneau = try selection(1867, 10, 18, "America/Juneau"), kwajalein = try selection(1969, 9, 30, "Pacific/Kwajalein")
        let first = try XCTUnwrap(juneau.instantSpans.first), second = try XCTUnwrap(juneau.instantSpans.last)
        XCTAssertEqual(juneau.instantSpans.count, 2)
        XCTAssertEqual(first, try DomainExamples.instant(-3_225_366_139)..<DomainExamples.instant(-3_225_279_739))
        XCTAssertEqual(second, try DomainExamples.instant(-3_225_223_727)..<DomainExamples.instant(-3_225_193_339))
        XCTAssertLessThan(first.upperBound, second.lowerBound)
        XCTAssertTrue(juneau.contains(.point(.init(instant: first.lowerBound, timeZone: juneau.zone))))
        XCTAssertTrue(juneau.contains(.point(.init(instant: second.lowerBound, timeZone: juneau.zone))))
        XCTAssertFalse(juneau.contains(.interval(try .init(start: first.upperBound, endExclusive: second.lowerBound, timeZone: juneau.zone))))
        let nextDay = try selection(1867, 10, 19, "America/Juneau")
        XCTAssertTrue(nextDay.contains(.point(.init(instant: first.upperBound, timeZone: juneau.zone))))
        XCTAssertFalse(nextDay.contains(.point(.init(instant: second.lowerBound, timeZone: juneau.zone))))
        assertHours(kwajalein, 47)
    }

    private func selection(_ year: Int, _ month: Int, _ day: Int, _ zone: String) throws -> OccurrencePlanDay {
        try .init(day: .init(year: year, month: month, day: day), zone: .init(zone))
    }

    private func assertHours(_ query: OccurrencePlanDay, _ hours: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(query.instantSpans.count, 1, file: file, line: line)
        let span = query.instantSpans.first
        let duration = span.map { $0.upperBound.value.timeIntervalSince($0.lowerBound.value) }
        XCTAssertEqual(duration, hours * 3_600, file: file, line: line)
    }

    private func offset(_ instant: Instant, _ seconds: Double) throws -> Instant { try .init(instant.value.addingTimeInterval(seconds)) }
}
