import Foundation

/// 民事日期没有时刻或默认时区；公历无效输入不能被 Calendar 自动进位。
public struct CivilDate: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    static let supportedOrdinals = (-daysBeforeYear(1970))...(daysBeforeYear(10000) - daysBeforeYear(1970) - 1)

    public init(year: Int, month: Int, day: Int) throws {
        guard (1...9999).contains(year), (1...12).contains(month),
              (1...Self.days(in: month, year: year)).contains(day) else {
            throw DomainValidation.invalidDate
        }
        self.year = year
        self.month = month
        self.day = day
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public func nextDay() throws -> Self {
        if day < Self.days(in: month, year: year) {
            return try Self(year: year, month: month, day: day + 1)
        }
        if month < 12 { return try Self(year: year, month: month + 1, day: 1) }
        return try Self(year: year + 1, month: 1, day: 1)
    }

    public func previousDay() throws -> Self {
        if day > 1 { return try Self(year: year, month: month, day: day - 1) }
        let previousYear = month == 1 ? year - 1 : year
        let previousMonth = month == 1 ? 12 : month - 1
        return try Self(year: previousYear, month: previousMonth, day: Self.days(in: previousMonth, year: previousYear))
    }

    /// 使用同一前推公历，把已校验民事日转换为相对 UTC 纪元的整数日序。
    var daysSinceUnixEpoch: Int {
        let precedingMonths = (1..<month).reduce(0) { $0 + Self.days(in: $1, year: year) }
        return Self.daysBeforeYear(year) - Self.daysBeforeYear(1970) + precedingMonths + day - 1
    }

    init(daysSinceUnixEpoch value: Int) throws {
        let (ordinal, overflow) = Self.daysBeforeYear(1970).addingReportingOverflow(value)
        guard !overflow, ordinal >= 0, ordinal < Self.daysBeforeYear(10000) else { throw DomainValidation.invalidDate }
        var first = 1, end = 10000
        while first + 1 < end {
            let mid = (first + end) / 2
            if Self.daysBeforeYear(mid) <= ordinal { first = mid } else { end = mid }
        }
        var dayIndex = ordinal - Self.daysBeforeYear(first)
        var month = 1
        while dayIndex >= Self.days(in: month, year: first) {
            dayIndex -= Self.days(in: month, year: first)
            month += 1
        }
        try self.init(year: first, month: month, day: dayIndex + 1)
    }

    func adding(days: Int) throws -> Self {
        let (value, overflow) = daysSinceUnixEpoch.addingReportingOverflow(days)
        guard !overflow else { throw DomainValidation.invalidDate }
        return try Self(daysSinceUnixEpoch: value)
    }

    private static func daysBeforeYear(_ year: Int) -> Int {
        let completed = year - 1
        return 365 * completed + completed / 4 - completed / 100 + completed / 400
    }

    static func days(in month: Int, year: Int) -> Int {
        if month == 2 {
            let leap = year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
            return leap ? 29 : 28
        }
        return [4, 6, 9, 11].contains(month) ? 30 : 31
    }
}

public struct CivilDateInterval: Hashable, Sendable {
    public let start: CivilDate
    public let endExclusive: CivilDate

    public init(start: CivilDate, endExclusive: CivilDate) throws {
        guard endExclusive > start else { throw DomainValidation.invalidInterval }
        self.start = start
        self.endExclusive = endExclusive
    }

    public init(start: CivilDate, inclusiveEnd: CivilDate) throws {
        guard inclusiveEnd >= start else { throw DomainValidation.invalidInterval }
        try self.init(start: start, endExclusive: inclusiveEnd.nextDay())
    }

    public static func singleDay(_ date: CivilDate) throws -> Self {
        try Self(start: date, inclusiveEnd: date)
    }
}

public struct Instant: Hashable, Comparable, Sendable {
    public let value: Date

    public init(_ value: Date) throws {
        guard value.timeIntervalSinceReferenceDate.isFinite else { throw DomainValidation.invalidInstant }
        self.value = value
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}

public struct PlanningTimeZone: Hashable, Sendable {
    public let identifier: String

    public init(_ identifier: String) throws {
        guard !identifier.isEmpty, TimeZone(identifier: identifier) != nil else {
            throw DomainValidation.invalidTimeZone
        }
        self.identifier = identifier
    }
}

public struct ZonedInstant: Hashable, Sendable {
    public let instant: Instant
    public let timeZone: PlanningTimeZone

    public init(instant: Instant, timeZone: PlanningTimeZone) {
        self.instant = instant
        self.timeZone = timeZone
    }
}

public struct PlannedInterval: Hashable, Sendable {
    public let start: Instant
    public let endExclusive: Instant
    public let timeZone: PlanningTimeZone

    public init(start: Instant, endExclusive: Instant, timeZone: PlanningTimeZone) throws {
        guard endExclusive > start else { throw DomainValidation.invalidInterval }
        self.start = start
        self.endExclusive = endExclusive
        self.timeZone = timeZone
    }
}

public enum OccurrencePlan: Hashable, Sendable {
    case unscheduled
    case unresolved(UnresolvedRecurrencePlan)
    case allDay(CivilDateInterval)
    case point(ZonedInstant)
    case interval(PlannedInterval)
}

public enum OccurrenceDeadline: Hashable, Sendable {
    case date(CivilDate, timeZone: PlanningTimeZone)
    case instant(Instant)
}

public struct OccurrenceSchedule: Hashable, Sendable {
    public let plan: OccurrencePlan
    public let deadline: OccurrenceDeadline?

    public init(plan: OccurrencePlan, deadline: OccurrenceDeadline?) {
        self.plan = plan
        self.deadline = deadline
    }
}

/// 这里只表达独立绝对提醒；相对锚点规则及系统投递由后续能力接入。
public struct OccurrenceTiming: Hashable, Sendable {
    public let plan: OccurrencePlan
    public let deadline: OccurrenceDeadline?
    public let reminders: [Instant]
    public var schedule: OccurrenceSchedule { .init(plan: plan, deadline: deadline) }

    public init(plan: OccurrencePlan = .unscheduled, deadline: OccurrenceDeadline? = nil, reminders: [Instant] = []) {
        self.plan = plan
        self.deadline = deadline
        self.reminders = reminders
    }

    public func replacingPlan(_ plan: OccurrencePlan) -> Self {
        Self(plan: plan, deadline: deadline, reminders: reminders)
    }
}

/// 当前区间与截止分别补丁式更新；不触碰独立提醒，也不会把已有时间点或全天计划改成空值。
public struct OccurrenceTimingPatch: Equatable, Sendable {
    public enum Plan: Equatable, Sendable { case keep, set(PlannedInterval), clear }
    public enum Deadline: Equatable, Sendable { case keep, set(OccurrenceDeadline), clear }

    public let plan: Plan
    public let deadline: Deadline

    public init(plan: Plan = .keep, deadline: Deadline = .keep) {
        self.plan = plan; self.deadline = deadline
    }

    public func applying(to current: OccurrenceTiming) -> OccurrenceTiming {
        let updatedPlan: OccurrencePlan = switch plan {
        case .keep: current.plan
        case .set(let interval): .interval(interval)
        case .clear: .unscheduled
        }
        let updatedDeadline: OccurrenceDeadline? = switch deadline {
        case .keep: current.deadline
        case .set(let value): value
        case .clear: nil
        }
        return .init(plan: updatedPlan, deadline: updatedDeadline, reminders: current.reminders)
    }
}
