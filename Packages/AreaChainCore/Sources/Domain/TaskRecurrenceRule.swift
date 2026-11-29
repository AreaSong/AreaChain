import CoreContracts
import Foundation

public enum TaskRecurrenceValidation: Error, Equatable, Sendable {
    case invalidPattern, invalidClock, invalidPeriod, invalidSlot, invalidBoundary, workBudget
}

public enum RecurrenceWeekday: Int, CaseIterable, Hashable, Sendable {
    case monday = 1, tuesday, wednesday, thursday, friday, saturday, sunday

    public init(on date: CivilDate) {
        let raw = (((date.daysSinceUnixEpoch + 3) % 7) + 7) % 7 + 1
        self = Self.allCases[raw - 1]
    }
}

public enum CalendarRecurrenceDay: Hashable, Sendable {
    case day(Int)
    case lastDay
    case weekday(RecurrenceWeekday, ordinal: Int)

    func validate() throws {
        switch self {
        case .day(let value):
            guard (1...31).contains(value) else { throw TaskRecurrenceValidation.invalidPattern }
        case .lastDay: break
        case .weekday(_, let ordinal):
            guard (1...5).contains(ordinal) else { throw TaskRecurrenceValidation.invalidPattern }
        }
    }
}

public enum CalendarRecurrencePattern: Hashable, Sendable {
    case daily
    case weekly(Set<RecurrenceWeekday>)
    case monthly(CalendarRecurrenceDay)
    case yearly(month: Int, CalendarRecurrenceDay)

    func validate() throws {
        switch self {
        case .daily: break
        case .weekly(let days):
            guard !days.isEmpty else { throw TaskRecurrenceValidation.invalidPattern }
        case .monthly(let day): try day.validate()
        case .yearly(let month, let day):
            guard (1...12).contains(month) else { throw TaskRecurrenceValidation.invalidPattern }
            try day.validate()
        }
    }
}

public struct RecurrenceClock: Hashable, Sendable {
    public let secondsFromMidnight: Int

    public init(hour: Int, minute: Int, second: Int = 0) throws {
        guard (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second) else {
            throw TaskRecurrenceValidation.invalidClock
        }
        secondsFromMidnight = hour * 3600 + minute * 60 + second
    }
}

public enum CalendarRecurrenceTiming: Hashable, Sendable {
    case allDay(dayCount: Int)
    case point(RecurrenceClock)
    case interval(start: RecurrenceClock, end: RecurrenceClock, endDayOffset: Int)

    func validate() throws {
        switch self {
        case .allDay(let days):
            guard days > 0 else { throw TaskRecurrenceValidation.invalidPeriod }
        case .point: break
        case .interval(let start, let end, let endDayOffset):
            guard endDayOffset >= 0, endDayOffset > 0 || start.secondsFromMidnight < end.secondsFromMidnight else {
                throw TaskRecurrenceValidation.invalidPeriod
            }
        }
    }
}

public enum ElapsedRecurrenceTiming: Hashable, Sendable {
    case allDay(dayCount: Int)
    case point
    case interval(seconds: Int)

    func validate() throws {
        switch self {
        case .allDay(let days):
            guard days > 0 else { throw TaskRecurrenceValidation.invalidPeriod }
        case .point: break
        case .interval(let seconds):
            guard seconds > 0, TimeInterval(exactly: seconds) != nil else { throw TaskRecurrenceValidation.invalidPeriod }
        }
    }
}

/// 原始机会坐标在该系列轨道内有意义。实际计划时间和规则修订分别保存。
public enum RecurrenceCoordinate: Hashable, Sendable {
    case civil(CivilDate)
    case elapsed(UInt64)
}

public struct TaskRecurrenceSlotKey: Hashable, Sendable {
    public let track: RecurrenceTrackID
    public let coordinate: RecurrenceCoordinate

    public init(track: RecurrenceTrackID, coordinate: RecurrenceCoordinate) {
        self.track = track
        self.coordinate = coordinate
    }
}

public struct TaskRecurrenceRule: Hashable, Sendable {
    public enum Schedule: Hashable, Sendable {
        case calendar(anchor: CivilDate, pattern: CalendarRecurrencePattern, timing: CalendarRecurrenceTiming)
        case elapsed(anchor: Instant, everySeconds: Int, timing: ElapsedRecurrenceTiming)
    }

    public enum End: Hashable, Sendable {
        case civilDay(CivilDate)
        case instant(Instant)
    }

    public let revision: RecurrenceRuleRevision
    public let track: RecurrenceTrackID
    public let timeZone: PlanningTimeZone
    public let schedule: Schedule
    public let endExclusive: End?

    public init(revision: RecurrenceRuleRevision, track: RecurrenceTrackID, timeZone: PlanningTimeZone,
                schedule: Schedule, endExclusive: End? = nil) throws {
        switch schedule {
        case .calendar(let anchor, let pattern, let timing):
            try pattern.validate()
            try timing.validate()
            if let endExclusive {
                guard case .civilDay(let day) = endExclusive, day > anchor else { throw TaskRecurrenceValidation.invalidBoundary }
            }
        case .elapsed(let anchor, let everySeconds, let timing):
            guard everySeconds > 0, TimeInterval(exactly: everySeconds) != nil else { throw TaskRecurrenceValidation.invalidPeriod }
            try timing.validate()
            _ = try RecurrenceWallClock.civilDay(of: anchor, in: timeZone)
            if let endExclusive {
                guard case .instant(let instant) = endExclusive, instant > anchor else { throw TaskRecurrenceValidation.invalidBoundary }
            }
        }
        self.revision = revision
        self.track = track
        self.timeZone = timeZone
        self.schedule = schedule
        self.endExclusive = endExclusive
    }
}

public struct DerivedTaskRecurrenceSlot: Hashable, Sendable {
    public let key: TaskRecurrenceSlotKey
    public let ruleRevision: RecurrenceRuleRevision
    public let plan: OccurrencePlan

    public init(key: TaskRecurrenceSlotKey, ruleRevision: RecurrenceRuleRevision, plan: OccurrencePlan) {
        self.key = key
        self.ruleRevision = ruleRevision
        self.plan = plan
    }
}

public struct UnresolvedRecurrencePlan: Hashable, Sendable {
    public enum Problem: String, Hashable, Sendable {
        case noStartOnOriginalDay, noEndOnOriginalDay, invalidAdjustedInterval
    }

    public let originalDay: CivilDate
    public let timeZone: PlanningTimeZone
    public let timing: CalendarRecurrenceTiming
    public let problem: Problem

    package init(originalDay: CivilDate, timeZone: PlanningTimeZone, timing: CalendarRecurrenceTiming, problem: Problem) {
        self.originalDay = originalDay
        self.timeZone = timeZone
        self.timing = timing
        self.problem = problem
    }
}
