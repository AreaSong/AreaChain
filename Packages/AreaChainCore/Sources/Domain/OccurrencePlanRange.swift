import Foundation

/// 计划查询读取当前安排的交叠。待处理机会没有可用区间，单独按其原日期发现。
public struct OccurrencePlanRange: Hashable, Sendable {
    public let dates: CivilDateInterval
    public let zone: PlanningTimeZone
    package let instantSpans: [Range<Instant>]
    private let zoneDataVersion: String

    public init(dates: CivilDateInterval, zone: PlanningTimeZone) throws {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        let version = TimeZone.timeZoneDataVersion
        let spans = try CivilTimeZoneDay.absoluteSpans(for: Self.nominal(dates.start)..<Self.nominal(dates.endExclusive), in: timeZone)
        guard version == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
        self.dates = dates
        self.zone = zone
        instantSpans = try spans.map { try Instant($0.lowerBound)..<Instant($0.upperBound) }
        zoneDataVersion = version
    }

    public func contains(_ plan: OccurrencePlan) -> Bool {
        switch plan {
        case .unscheduled, .unresolved: false
        case .allDay(let span): span.start < dates.endExclusive && dates.start < span.endExclusive
        case .point(let point): instantSpans.contains { $0.contains(point.instant) }
        case .interval(let span): instantSpans.contains { $0.lowerBound < span.endExclusive && span.start < $0.upperBound }
        }
    }

    public func includesUnresolved(_ plan: OccurrencePlan) -> Bool {
        guard case .unresolved(let pending) = plan else { return false }
        return dates.start <= pending.originalDay && pending.originalDay < dates.endExclusive
    }

    static func nominal(_ date: CivilDate) -> Date {
        Date(timeIntervalSince1970: TimeInterval(date.daysSinceUnixEpoch) * CivilTimeZoneDay.secondsPerDay)
    }

    package func verifyZoneData() throws {
        guard zoneDataVersion == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
    }

    // 投影只用于生成候选。绝对边缘跨出民事日期支持域时，域外没有有效坐标。
    func civilEnvelope(in zone: TimeZone) throws -> CivilDateInterval {
        guard let first = instantSpans.first, let last = instantSpans.last else { return dates }
        var start = dates.start, end = dates.endExclusive
        let latest = try CivilDate(daysSinceUnixEpoch: CivilDate.supportedOrdinals.upperBound)
        let absolute = first.lowerBound.value..<last.upperBound.value
        var work = 0
        for span in CivilTimeZoneDay.edges(of: absolute, width: 2 * CivilTimeZoneDay.maximumOffset) {
            var current = span.lowerBound
            while current < span.upperBound {
                guard work < CivilTimeZoneDay.maximumZoneProbes else { throw TaskRecurrenceValidation.workBudget }
                work += 1
                let following = zone.nextDaylightSavingTimeTransition(after: current) ?? span.upperBound
                let stop = min(following, span.upperBound)
                guard current < stop else { throw DomainValidation.invalidTimeZone }
                let offset = zone.secondsFromGMT(for: current)
                let left = try RecurrenceWallClock.civilDay(at: current, offset: offset, clampingToSupportedDates: true)
                let right = try RecurrenceWallClock.civilDay(at: stop, offset: offset, clampingToSupportedDates: true)
                start = min(start, left)
                end = max(end, right == latest ? latest : try right.nextDay())
                current = stop
            }
        }
        return try .init(start: start, endExclusive: end)
    }
}

extension TaskRecurrenceRule {
    // 固定上界用于读取预算。没有为查询日期设永久范围上限。
    package var rangeTimeZoneWork: Int {
        switch schedule {
        case .calendar(_, _, .allDay), .elapsed(_, _, .point), .elapsed(_, _, .interval): 0
        case .calendar: CivilTimeZoneDay.maximumZoneProbes
        case .elapsed(_, _, .allDay): CivilTimeZoneDay.maximumZoneProbes * 2
        }
    }

    package var slotTimeZoneWork: Int {
        switch schedule {
        case .calendar(_, _, .interval): CivilTimeZoneDay.maximumZoneProbes * 2
        case .calendar: CivilTimeZoneDay.maximumZoneProbes
        case .elapsed: 1
        }
    }

    /// 此坐标窗口仅供候选生成。最后仍须以计划范围核实际交叠和待处理状态。
    package func candidateCoordinates(for query: OccurrencePlanRange) throws -> RecurrenceCoordinateRange? {
        try query.verifyZoneData()
        guard let timeZone = TimeZone(identifier: timeZone.identifier) else { throw DomainValidation.invalidTimeZone }
        switch schedule {
        case .calendar(_, _, let timing):
            let dates: CivilDateInterval
            switch timing {
            case .allDay(let count):
                dates = try preceding(query.dates, days: count - 1)
            case .point:
                dates = try query.civilEnvelope(in: timeZone)
            case .interval(_, _, let offset):
                dates = try preceding(query.civilEnvelope(in: timeZone), days: offset)
            }
            return .civil(dates)
        case .elapsed(_, _, let timing):
            switch timing {
            case .allDay(let count):
                let days = try preceding(query.dates, days: count - 1)
                let source = try OccurrencePlanRange(dates: days, zone: self.timeZone)
                return try Self.elapsedEnvelope(source.instantSpans, lookBehind: 0)
            case .point: return try Self.elapsedEnvelope(query.instantSpans, lookBehind: 0)
            case .interval(let seconds): return try Self.elapsedEnvelope(query.instantSpans, lookBehind: seconds)
            }
        }
    }

    private func preceding(_ dates: CivilDateInterval, days: Int) throws -> CivilDateInterval {
        let oldest = try CivilDate(year: 1, month: 1, day: 1)
        let lookBehind = min(dates.start.daysSinceUnixEpoch - oldest.daysSinceUnixEpoch, days)
        return try .init(start: dates.start.adding(days: -lookBehind), endExclusive: dates.endExclusive)
    }

    private static func elapsedEnvelope(_ spans: [Range<Instant>], lookBehind: Int) throws -> RecurrenceCoordinateRange? {
        guard let first = spans.first, let last = spans.last else { return nil }
        let start = try Instant(first.lowerBound.value.addingTimeInterval(-TimeInterval(lookBehind)))
        return .elapsed(start..<last.upperBound)
    }
}
