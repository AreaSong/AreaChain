import Foundation

extension TaskRecurrenceRule {
    package func originalDay(of instant: Instant) throws -> CivilDate { try RecurrenceWallClock.civilDay(of: instant, in: timeZone) }

    package func originalInstant(at ordinal: UInt64) throws -> Instant? {
        guard case .elapsed(let anchor, let period, _) = schedule else { return nil }
        return try Self.elapsedInstant(anchor: anchor, period: period, ordinal: ordinal)
    }
    /// 只解析原始机会。是否采用此规则版本，由调用方按原坐标的生效范围及暂停区间核定。
    public func slot(at coordinate: RecurrenceCoordinate) throws -> DerivedTaskRecurrenceSlot? {
        guard let zone = TimeZone(identifier: timeZone.identifier) else { throw DomainValidation.invalidTimeZone }
        let version = TimeZone.timeZoneDataVersion
        let plan: OccurrencePlan?
        switch (schedule, coordinate) {
        case (.calendar(let anchor, let pattern, let timing), .civil(let day)):
            guard day >= anchor, pattern.matches(day) else { return nil }
            if case .civilDay(let end) = endExclusive, day >= end { return nil }
            plan = try calendarPlan(day, timing: timing, zone: zone)
        case (.elapsed(let anchor, let everySeconds, let timing), .elapsed(let ordinal)):
            let start = try Self.elapsedInstant(anchor: anchor, period: everySeconds, ordinal: ordinal)
            if case .instant(let end) = endExclusive, start >= end { return nil }
            plan = try elapsedPlan(start, timing: timing, zone: zone)
        default: throw TaskRecurrenceValidation.invalidSlot
        }
        guard version == TimeZone.timeZoneDataVersion else { throw DomainValidation.invalidTimeZone }
        return plan.map { .init(key: .init(track: track, coordinate: coordinate), ruleRevision: revision, plan: $0) }
    }

    private func calendarPlan(_ day: CivilDate, timing: CalendarRecurrenceTiming, zone: TimeZone) throws -> OccurrencePlan? {
        let actualDay = try CivilTimeZoneDay(day, in: zone)
        guard !actualDay.segments.isEmpty else { return nil }
        switch timing {
        case .allDay(let count):
            return try .allDay(.init(start: day, endExclusive: day.adding(days: count)))
        case .point(let clock):
            guard let instant = try actualDay.firstOrNext(clock) else { throw TaskRecurrenceValidation.invalidClock }
            return .point(.init(instant: instant, timeZone: timeZone))
        case .interval(let start, let end, let endDayOffset):
            guard let first = try actualDay.firstOrNext(start) else {
                return .unresolved(.init(originalDay: day, timeZone: timeZone, timing: timing, problem: .noStartOnOriginalDay))
            }
            let finalDay = endDayOffset == 0 ? actualDay : try CivilTimeZoneDay(day.adding(days: endDayOffset), in: zone)
            guard let last = try finalDay.firstOrNext(end) else {
                return .unresolved(.init(originalDay: day, timeZone: timeZone, timing: timing, problem: .noEndOnOriginalDay))
            }
            guard first < last else {
                return .unresolved(.init(originalDay: day, timeZone: timeZone, timing: timing, problem: .invalidAdjustedInterval))
            }
            return try .interval(.init(start: first, endExclusive: last, timeZone: timeZone))
        }
    }

    private func elapsedPlan(_ start: Instant, timing: ElapsedRecurrenceTiming, zone: TimeZone) throws -> OccurrencePlan {
        switch timing {
        case .allDay(let count):
            let day = try RecurrenceWallClock.civilDay(of: start, in: zone)
            return try .allDay(.init(start: day, endExclusive: day.adding(days: count)))
        case .point: return .point(.init(instant: start, timeZone: timeZone))
        case .interval(let seconds):
            let end = try Instant(start.value.addingTimeInterval(TimeInterval(seconds)))
            return try .interval(.init(start: start, endExclusive: end, timeZone: timeZone))
        }
    }

    package static func elapsedInstant(anchor: Instant, period: Int, ordinal: UInt64) throws -> Instant {
        let (offset, overflow) = ordinal.multipliedReportingOverflow(by: UInt64(period))
        guard !overflow, let exact = TimeInterval(exactly: offset) else { throw TaskRecurrenceValidation.invalidSlot }
        return try Instant(anchor.value.addingTimeInterval(exact))
    }
}

extension CalendarRecurrencePattern {
    func matches(_ day: CivilDate) -> Bool {
        switch self {
        case .daily: true
        case .weekly(let days): days.contains(.init(on: day))
        case .monthly(let pattern): pattern.matches(day)
        case .yearly(let month, let pattern): day.month == month && pattern.matches(day)
        }
    }
}

private extension CalendarRecurrenceDay {
    func matches(_ day: CivilDate) -> Bool {
        switch self {
        case .day(let specific): day.day == specific
        case .lastDay: day.day == CivilDate.days(in: day.month, year: day.year)
        case .weekday(let weekday, let ordinal):
            weekday == RecurrenceWeekday(on: day) && (day.day - 1) / 7 + 1 == ordinal
        }
    }
}
