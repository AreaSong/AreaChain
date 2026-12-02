import Foundation

public enum TaskAttentionLane: String, CaseIterable, Hashable, Sendable {
    case planPassed = "plan-passed"
    case deadlineOverdue = "deadline-overdue"
    case upcoming
}

public struct TaskAttentionQuery: Hashable, Sendable {
    public let lane: TaskAttentionLane
    public let observedAt: Instant
    public let zone: PlanningTimeZone
    public let today: CivilDate
    public let upcomingEnd: CivilDate
    private let upcomingWindow: OccurrencePlanRange

    public init(lane: TaskAttentionLane, observedAt: Instant, zone: PlanningTimeZone, upcomingDays: Int = 7) throws {
        guard upcomingDays > 0 else { throw DomainValidation.invalidInterval }
        let today = try RecurrenceWallClock.civilDay(of: observedAt, in: zone)
        let end = try today.adding(days: upcomingDays)
        self.lane = lane; self.observedAt = observedAt; self.zone = zone
        self.today = today; upcomingEnd = end
        upcomingWindow = try .init(dates: .init(start: today, endExclusive: end), zone: zone)
    }

    package func verifyZoneData() throws { try upcomingWindow.verifyZoneData() }

    public func observing(at instant: Instant) throws -> Self {
        guard try RecurrenceWallClock.civilDay(of: instant, in: zone) == today else {
            throw DomainValidation.invalidDate
        }
        return .init(lane: lane, observedAt: instant, zone: zone, today: today, upcomingEnd: upcomingEnd, upcomingWindow: upcomingWindow)
    }

    private init(lane: TaskAttentionLane, observedAt: Instant, zone: PlanningTimeZone, today: CivilDate,
                 upcomingEnd: CivilDate, upcomingWindow: OccurrencePlanRange) {
        self.lane = lane; self.observedAt = observedAt; self.zone = zone; self.today = today
        self.upcomingEnd = upcomingEnd; self.upcomingWindow = upcomingWindow
    }

    package static func firstSupportedDay() throws -> CivilDate { try .init(year: 1, month: 1, day: 1) }

    package static func pastBand(through day: CivilDate) throws -> CivilDateInterval {
        let earliest = try firstSupportedDay()
        let days = min(day.daysSinceUnixEpoch - earliest.daysSinceUnixEpoch, 27)
        return try .init(start: day.adding(days: -days), inclusiveEnd: day)
    }

    package var futureBand: CivilDateInterval { upcomingWindow.dates }

    package var currentPastBand: CivilDateInterval { get throws { try Self.pastBand(through: Self.sortDay(observedAt)) } }

    package func pastPlanWindow(_ utcDates: CivilDateInterval) throws -> OccurrencePlanRange {
        guard let display = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        let absolute = try OccurrencePlanRange(dates: utcDates, zone: .init("UTC"))
        return try .init(dates: absolute.civilEnvelope(in: display), zone: zone)
    }

    private static func sortDay(_ instant: Instant) throws -> CivilDate {
        let day = try RecurrenceWallClock.civilDay(at: instant.value, offset: 0, clampingToSupportedDates: true)
        // 最末 UTC 日可以在显示区仍是前一天；把它放在最后一个可表示的半开排序带。
        if day.daysSinceUnixEpoch == CivilDate.supportedOrdinals.upperBound { return try day.previousDay() }
        return day
    }

    package static var civilBoundaryWork: Int { CivilTimeZoneDay.maximumZoneProbes }
    package static var dateBoundaryWork: Int { civilBoundaryWork * 6 }
}

/// 日期值保有原民事含义。排序可以使用实际交叠日，不能用临时时刻改写截止。
public struct TaskAttentionMatch: Hashable, Sendable {
    public let plan: Bool
    public let deadline: Bool
    public let orderDay: CivilDate
    public let orderInstant: Instant?
    package let sortInstant: Instant
    package let sortDay: CivilDate
}

extension TaskAttentionQuery {
    public func match(_ schedule: OccurrenceSchedule, state: OccurrenceState) throws -> TaskAttentionMatch? {
        guard state == .pending || state == .inProgress else { return nil }
        let plan = lane == .deadlineOverdue ? nil : try planEvent(schedule.plan)
        let deadline = lane == .planPassed ? nil : try schedule.deadline.flatMap(deadlineEvent)
        guard let first = [plan, deadline].compactMap({ $0 }).min() else { return nil }
        return try .init(plan: plan != nil, deadline: deadline != nil, orderDay: first.day, orderInstant: first.instant,
            sortInstant: first.sortInstant, sortDay: Self.sortDay(first.sortInstant))
    }

    package func nextChange(_ schedule: OccurrenceSchedule, state: OccurrenceState) throws -> Instant? {
        guard state == .pending || state == .inProgress else { return nil }
        var changes: [Instant] = []
        switch (lane, schedule.plan) {
        case (.planPassed, .interval(let value)): changes.append(value.endExclusive)
        case (.upcoming, .interval(let value)): changes.append(value.start)
        case (.upcoming, .point(let value)): changes.append(value.instant)
        default: break // 全天计划在观察时区的民事日界处理。
        }
        if lane != .planPassed, let deadline = schedule.deadline {
            switch deadline {
            case .instant(let time):
                let strictlyAfter = time.value.timeIntervalSinceReferenceDate.nextUp
                if strictlyAfter.isFinite { changes.append(try .init(Date(timeIntervalSinceReferenceDate: strictlyAfter))) }
            case .date(let date, let ownZone):
                let threshold = try CivilThreshold(nominal: Self.after(date), zone: ownZone)
                if let change = try threshold.nextChange(after: observedAt) { changes.append(change) }
            }
        }
        return changes.filter { $0 > observedAt }.min()
    }

    private func planEvent(_ plan: OccurrencePlan) throws -> Event? {
        switch (lane, plan) {
        case (.planPassed, .interval(let interval)) where observedAt >= interval.endExclusive:
            return try event(at: interval.endExclusive)
        case (.planPassed, .allDay(let days)) where today >= days.endExclusive:
            return try civilEvent(on: days.endExclusive, elapsed: true)
        case (.upcoming, .interval(let interval)) where interval.start > observedAt:
            return try upcomingEvent(at: interval.start)
        case (.upcoming, .point(let point)) where point.instant > observedAt:
            return try upcomingEvent(at: point.instant)
        case (.upcoming, .allDay(let days)) where days.start > today && days.start < upcomingEnd:
            return try civilEvent(on: days.start, elapsed: false)
        default: return nil
        }
    }

    private func deadlineEvent(_ deadline: OccurrenceDeadline) throws -> Event? {
        switch deadline {
        case .instant(let time):
            if lane == .deadlineOverdue, observedAt > time { return try event(at: time) }
            if lane == .upcoming, observedAt <= time { return try upcomingEvent(at: time) }
            return nil
        case .date(let date, let ownZone):
            let threshold = try CivilThreshold(nominal: Self.after(date), zone: ownZone)
            let elapsed = threshold.hasCrossed(at: observedAt)
            if lane == .deadlineOverdue, elapsed {
                return try event(at: threshold.entry(relativeTo: observedAt, elapsed: true))
            }
            guard lane == .upcoming, !elapsed else { return nil }
            return try upcomingDate(threshold)
        }
    }

    private func upcomingDate(_ threshold: CivilThreshold) throws -> Event? {
        let boundary = try threshold.entry(relativeTo: observedAt, elapsed: false)
        // 日期截止在越界前仍有效。它可以落在最后一个有效日的右边界。
        guard observedAt < boundary, upcomingWindow.instantSpans.contains(where: {
            $0.lowerBound < boundary && boundary <= $0.upperBound
        }) else { return nil }
        return try event(at: boundary)
    }

    private static func after(_ date: CivilDate) -> Date {
        // 截止的实际边界仍可由其原日期推导，边界本身不需要编码为另一个 CivilDate。
        OccurrencePlanRange.nominal(date).addingTimeInterval(CivilTimeZoneDay.secondsPerDay)
    }

    private func civilEvent(on day: CivilDate, elapsed: Bool) throws -> Event {
        let threshold = try CivilThreshold(nominal: OccurrencePlanRange.nominal(day), zone: zone)
        return try .init(day: day, instant: nil, sortInstant: threshold.entry(relativeTo: observedAt, elapsed: elapsed))
    }

    private func upcomingEvent(at time: Instant) throws -> Event? {
        guard upcomingWindow.instantSpans.contains(where: { $0.contains(time) }) else { return nil }
        return try event(at: time)
    }

    private func event(at time: Instant) throws -> Event {
        try .init(day: RecurrenceWallClock.civilDay(of: time, in: zone), instant: time, sortInstant: time)
    }

    private struct Event: Comparable {
        let day: CivilDate
        let instant: Instant?
        let sortInstant: Instant

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.sortInstant != rhs.sortInstant { return lhs.sortInstant < rhs.sortInstant }
            if (lhs.instant == nil) != (rhs.instant == nil) { return lhs.instant == nil }
            return lhs.day < rhs.day
        }
    }
}

private struct CivilThreshold {
    private let nominal: Date
    private let zone: TimeZone
    private var window: Range<Date> {
        let offset = CivilTimeZoneDay.maximumOffset
        return nominal.addingTimeInterval(-offset)..<nominal.addingTimeInterval(offset + 1)
    }

    init(nominal: Date, zone: PlanningTimeZone) throws {
        guard let value = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        self.nominal = nominal; self.zone = value
    }

    func hasCrossed(at instant: Instant) -> Bool {
        instant.value.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: instant.value))) >= nominal
    }

    func entry(relativeTo observed: Instant, elapsed: Bool) throws -> Instant {
        let entries = try transitions().enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
        let value = elapsed ? entries.last { $0 <= observed.value } : entries.first { $0 > observed.value }
        guard let value else { throw DomainValidation.invalidTimeZone }
        return try .init(value)
    }

    func nextChange(after observed: Instant) throws -> Instant? {
        guard observed.value < window.upperBound else { return nil }
        return try transitions().first { $0 > observed.value }.map(Instant.init)
    }

    private func transitions() throws -> [Date] {
        let qualifying = nominal..<nominal.addingTimeInterval(CivilTimeZoneDay.maximumOffset * 2 + 1)
        let spans = try CivilTimeZoneDay.segments(qualifying, in: zone, searching: window)
        var changes: [Date] = [], lastEnd: Date?
        for span in spans {
            if span.absolute.lowerBound != lastEnd {
                // 不相邻的片段之间真的退回到截止日，进入和退出都必须唤醒观察。
                if let lastEnd { changes.append(lastEnd) }
                changes.append(span.absolute.lowerBound)
            }
            lastEnd = span.absolute.upperBound
        }
        return changes
    }
}
