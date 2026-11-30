/// 公历排版使用民事日序。展示时区的跳日和钟表变化只影响实际计划交叠。
public enum CivilCalendarGrid {
    /// 与 Foundation Calendar.firstWeekday 一致：星期日为 1。
    public static func weekday(_ date: CivilDate) -> Int {
        ((date.daysSinceUnixEpoch + 4) % 7 + 7) % 7 + 1
    }

    public static func week(containing date: CivilDate, firstWeekday: Int) throws -> CivilDateInterval {
        guard (1...7).contains(firstWeekday) else { throw DomainValidation.invalidDate }
        let start = try date.adding(days: -((weekday(date) - firstWeekday + 7) % 7))
        return try .init(start: start, endExclusive: start.adding(days: 7))
    }

    public static func month(containing date: CivilDate) throws -> CivilDateInterval {
        let start = try CivilDate(year: date.year, month: date.month, day: 1)
        return try .init(start: start, endExclusive: shiftMonth(start, by: 1))
    }

    public static func shiftMonth(_ date: CivilDate, by months: Int) throws -> CivilDate {
        let (index, overflow) = ((date.year - 1) * 12 + date.month - 1).addingReportingOverflow(months)
        guard !overflow, index >= 0, index < 9999 * 12 else { throw DomainValidation.invalidDate }
        let year = index / 12 + 1, month = index % 12 + 1
        return try CivilDate(year: year, month: month, day: min(date.day, CivilDate.days(in: month, year: year)))
    }

    public static func shift(_ date: CivilDate, by days: Int) throws -> CivilDate { try date.adding(days: days) }
}
