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
        let midnight = Date(timeIntervalSince1970: TimeInterval(day.daysSinceUnixEpoch) * Self.secondsPerUTCDay)
        let spans = try Self.spans(utcDayStart: midnight, in: timeZone)
        guard version == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
        self.day = day; self.zone = zone; self.instantSpans = spans; self.timeZoneDataVersion = version
    }

    public func contains(_ plan: OccurrencePlan) -> Bool {
        switch plan {
        case .unscheduled: false
        case .allDay(let dates): dates.start <= day && day < dates.endExclusive
        case .point(let point): instantSpans.contains { $0.contains(point.instant) }
        case .interval(let interval): instantSpans.contains { $0.lowerBound < interval.endExclusive && interval.start < $0.upperBound }
        }
    }

    private static let secondsPerUTCDay: TimeInterval = 86_400

    private static func spans(utcDayStart: Date, in zone: TimeZone) throws -> [Range<Instant>] {
        // RFC 9636 的 TZif UTC 偏移为有符号 32 位秒数并排除 Int32.min。反移该界内的全部偏移即可覆盖所选日。
        let offsetLimit = TimeInterval(Int32.max)
        let utcDayEnd = utcDayStart.addingTimeInterval(secondsPerUTCDay)
        let end = utcDayEnd.addingTimeInterval(offsetLimit)
        var cursor = utcDayStart.addingTimeInterval(-offsetLimit)
        var result: [Range<Instant>] = []
        while cursor < end {
            let next = zone.nextDaylightSavingTimeTransition(after: cursor) ?? end
            let segmentEnd = min(next, end)
            let offset = zone.secondsFromGMT(for: cursor)
            let boundary = segmentEnd.timeIntervalSinceReferenceDate
            guard cursor < segmentEnd, boundary == boundary.rounded(.towardZero), abs(TimeInterval(offset)) <= offsetLimit,
                  offset == zone.secondsFromGMT(for: segmentEnd.addingTimeInterval(-1)) else {
                throw DomainValidation.invalidTimeZone
            }
            let start = max(cursor, utcDayStart.addingTimeInterval(-TimeInterval(offset)))
            let stop = min(segmentEnd, utcDayEnd.addingTimeInterval(-TimeInterval(offset)))
            if start < stop { try append(start, stop, to: &result) }
            cursor = segmentEnd
        }
        return result
    }

    private static func append(_ start: Date, _ stop: Date, to spans: inout [Range<Instant>]) throws {
        let lower = try Instant(start), upper = try Instant(stop)
        if let last = spans.last, last.upperBound == lower {
            spans[spans.count - 1] = last.lowerBound..<upper
        } else { spans.append(lower..<upper) }
    }
}
