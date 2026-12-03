import Foundation

/// 民事日的各个固定偏移片段。不合并相邻片段，以便区分回拨中的两次同名时刻。
struct CivilTimeZoneDay {
    struct Segment {
        let absolute: Range<Date>
        let offset: Int
    }

    static let secondsPerDay: TimeInterval = 86_400
    static let maximumOffset = TimeInterval(Int32.max)
    static let maximumZoneProbes = 2_048
    let nominalStart: Date
    let segments: [Segment]

    init(_ day: CivilDate, in zone: TimeZone) throws {
        nominalStart = Date(timeIntervalSince1970: TimeInterval(day.daysSinceUnixEpoch) * Self.secondsPerDay)
        segments = try Self.segments(nominalStart..<nominalStart.addingTimeInterval(Self.secondsPerDay), in: zone)
    }

    static func segments(_ nominal: Range<Date>, in zone: TimeZone, searching window: Range<Date>? = nil) throws -> [Segment] {
        // TZif 偏移是有符号 32 位秒数且排除 Int32.min；反移该界覆盖该民事日的所有候选。
        let end = window?.upperBound ?? nominal.upperBound.addingTimeInterval(maximumOffset)
        var cursor = window?.lowerBound ?? nominal.lowerBound.addingTimeInterval(-maximumOffset)
        var result: [Segment] = []
        var work = 0
        while cursor < end {
            guard work < maximumZoneProbes else { throw TaskRecurrenceValidation.workBudget }
            work += 1
            let next = zone.nextDaylightSavingTimeTransition(after: cursor) ?? end
            let segmentEnd = min(next, end)
            let offset = zone.secondsFromGMT(for: cursor)
            let boundary = segmentEnd.timeIntervalSinceReferenceDate
            guard cursor < segmentEnd, boundary == boundary.rounded(.towardZero), abs(TimeInterval(offset)) <= maximumOffset,
                  offset == zone.secondsFromGMT(for: segmentEnd.addingTimeInterval(-1)) else {
                throw DomainValidation.invalidTimeZone
            }
            let start = max(cursor, nominal.lowerBound.addingTimeInterval(-TimeInterval(offset)))
            let stop = min(segmentEnd, nominal.upperBound.addingTimeInterval(-TimeInterval(offset)))
            if start < stop { result.append(.init(absolute: start..<stop, offset: offset)) }
            cursor = segmentEnd
        }
        return result
    }

    static func edges(of range: Range<Date>, width: TimeInterval) -> [Range<Date>] {
        let firstEnd = range.lowerBound.addingTimeInterval(width)
        let lastStart = range.upperBound.addingTimeInterval(-width)
        if firstEnd >= lastStart { return [range] }
        return [range.lowerBound..<firstEnd, lastStart..<range.upperBound]
    }

    static func absoluteSpans(for nominal: Range<Date>, in zone: TimeZone) throws -> [Range<Date>] {
        let full = nominal.lowerBound.addingTimeInterval(-maximumOffset)..<nominal.upperBound.addingTimeInterval(maximumOffset)
        let windows = edges(of: full, width: 2 * maximumOffset)
        guard windows.count == 2 else { return try segments(nominal, in: zone).map(\.absolute) }
        let first = try segments(nominal, in: zone, searching: windows[0]).map(\.absolute)
        let last = try segments(nominal, in: zone, searching: windows[1]).map(\.absolute)
        // 在两侧可能越过日界的偏移窗之间，所有合法 TZif 偏移仍落在查询范围内。
        return first + [windows[0].upperBound..<windows[1].lowerBound] + last
    }

    func firstOrNext(_ clock: RecurrenceClock) throws -> Instant? {
        let nominal = nominalStart.addingTimeInterval(TimeInterval(clock.secondsFromMidnight))
        var best: (local: Date, absolute: Date)?
        for segment in segments {
            let offset = TimeInterval(segment.offset)
            let time = max(segment.absolute.lowerBound, nominal.addingTimeInterval(-offset))
            guard segment.absolute.contains(time) else { continue }
            let local = time.addingTimeInterval(offset)
            if let best, (best.local, best.absolute) <= (local, time) { continue }
            best = (local, time)
        }
        return try best.map { try Instant($0.absolute) }
    }
}

package enum RecurrenceWallClock {
    package static func civilDay(of instant: Instant, in zone: PlanningTimeZone) throws -> CivilDate {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        return try civilDay(of: instant, in: timeZone)
    }

    package static func isAfter(_ day: CivilDate, at instant: Instant, in zone: PlanningTimeZone) throws -> Bool {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        let tomorrow = Double(day.daysSinceUnixEpoch + 1)
        let boundary = tomorrow * CivilTimeZoneDay.secondsPerDay
        let time = instant.value.timeIntervalSince1970
        if time >= boundary + CivilTimeZoneDay.maximumOffset { return true }
        if time < boundary - CivilTimeZoneDay.maximumOffset { return false }
        return civilOrdinal(at: instant.value, offset: timeZone.secondsFromGMT(for: instant.value)) >= tomorrow
    }

    static func civilDay(of instant: Instant, in zone: TimeZone) throws -> CivilDate {
        try civilDay(at: instant.value, offset: zone.secondsFromGMT(for: instant.value))
    }

    static func civilDay(at date: Date, offset: Int) throws -> CivilDate {
        try civilDay(at: date, offset: offset, clampingToSupportedDates: false)
    }

    static func civilDay(at date: Date, offset: Int, clampingToSupportedDates: Bool) throws -> CivilDate {
        var ordinal = civilOrdinal(at: date, offset: offset)
        if clampingToSupportedDates {
            let limits = CivilDate.supportedOrdinals
            ordinal = min(max(ordinal, Double(limits.lowerBound)), Double(limits.upperBound))
        }
        guard let index = Int(exactly: ordinal) else { throw DomainValidation.invalidDate }
        return try CivilDate(daysSinceUnixEpoch: index)
    }

    private static func civilOrdinal(at date: Date, offset: Int) -> Double {
        floor((date.timeIntervalSince1970 + TimeInterval(offset)) / CivilTimeZoneDay.secondsPerDay)
    }
}
