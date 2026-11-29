import Foundation

/// 查询创建时冻结所选民事日的绝对时刻范围，分页可重复使用同一解释。
public struct OccurrencePlanDay: Hashable, Sendable {
    public let day: CivilDate
    public let zone: PlanningTimeZone
    package let instantSpans: [Range<Instant>]
    private let timeZoneDataVersion: String

    public init(day: CivilDate, zone: PlanningTimeZone) throws {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        let version = TimeZone.timeZoneDataVersion
        var spans: [Range<Instant>] = []
        for segment in try CivilTimeZoneDay(day, in: timeZone).segments {
            try Self.append(segment.absolute.lowerBound, segment.absolute.upperBound, to: &spans)
        }
        guard version == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
        self.day = day; self.zone = zone; self.instantSpans = spans; self.timeZoneDataVersion = version
    }

    public func contains(_ plan: OccurrencePlan) -> Bool {
        switch plan {
        case .unscheduled, .unresolved: false
        case .allDay(let dates): dates.start <= day && day < dates.endExclusive
        case .point(let point): instantSpans.contains { $0.contains(point.instant) }
        case .interval(let interval): instantSpans.contains { $0.lowerBound < interval.endExclusive && interval.start < $0.upperBound }
        }
    }

    private static func append(_ start: Date, _ stop: Date, to spans: inout [Range<Instant>]) throws {
        let lower = try Instant(start), upper = try Instant(stop)
        if let last = spans.last, last.upperBound == lower {
            spans[spans.count - 1] = last.lowerBound..<upper
        } else { spans.append(lower..<upper) }
    }
}
