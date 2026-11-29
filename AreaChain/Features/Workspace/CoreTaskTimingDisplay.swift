import Domain
import Foundation
import SwiftUI

struct CoreTaskTimingRows: View {
    @Environment(\.locale) private var locale
    let timing: OccurrenceTiming
    var identifierPrefix = "core.task"
    var showsEmptyFields = false

    var body: some View {
        if let plan = CoreTaskTimingDisplay.plan(timing.plan, locale: locale) {
            line(plan, id: identifierPrefix + ".plan")
        } else if showsEmptyFields {
            line(CoreTaskTimingDisplay.noPlan(locale: locale), id: identifierPrefix + ".plan")
        }
        if let deadline = timing.deadline {
            line(CoreTaskTimingDisplay.deadline(deadline, locale: locale), id: identifierPrefix + ".deadline")
        } else if showsEmptyFields {
            line(CoreTaskTimingDisplay.noDeadline(locale: locale), id: identifierPrefix + ".deadline")
        }
    }

    private func line(_ value: String, id: String) -> some View {
        Text(verbatim: value).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: value))
            .accessibilityIdentifier(id)
    }
}

enum CoreTaskTimingDisplay {
    static func plan(_ plan: OccurrencePlan, locale: Locale) -> String? {
        switch plan {
        case .unscheduled: return nil
        case .unresolved(let value):
            return L10n.format("core.task.plan.unresolved", locale: locale, CoreRecordDates.key(value.originalDay), value.timeZone.identifier)
        case .allDay(let value):
            let start = CoreRecordDates.key(value.start)
            guard let last = try? value.endExclusive.previousDay() else { return nil }
            if last == value.start { return L10n.format("core.task.plan.day", locale: locale, start) }
            return L10n.format("core.task.plan.days", locale: locale, start, CoreRecordDates.key(last))
        case .point(let value):
            let zone = TimeZone(identifier: value.timeZone.identifier) ?? .gmt
            return L10n.format("core.task.plan.point", locale: locale,
                clock(value.instant, zone: zone, locale: locale), value.timeZone.identifier)
        case .interval(let value):
            let zone = TimeZone(identifier: value.timeZone.identifier) ?? .gmt
            return L10n.format("core.task.plan.interval", locale: locale,
                clock(value.start, zone: zone, locale: locale), clock(value.endExclusive, zone: zone, locale: locale), value.timeZone.identifier)
        }
    }

    static func deadline(_ deadline: OccurrenceDeadline, locale: Locale) -> String {
        switch deadline {
        case .date(let day, let zone):
            L10n.format("core.task.deadline.date", locale: locale, CoreRecordDates.key(day), zone.identifier)
        case .instant(let value):
            L10n.format("core.task.deadline.instant", locale: locale, clock(value, zone: .gmt, locale: locale))
        }
    }

    static func noPlan(locale: Locale) -> String { L10n.string("core.task.plan.none", locale: locale) }
    static func noDeadline(locale: Locale) -> String { L10n.string("core.task.deadline.none", locale: locale) }

    static func schedule(_ value: OccurrenceSchedule, locale: Locale) -> String {
        let planned = plan(value.plan, locale: locale) ?? noPlan(locale: locale)
        let due = value.deadline.map { deadline($0, locale: locale) } ?? noDeadline(locale: locale)
        return planned + " · " + due
    }

    static func reminder(_ instant: Instant, locale: Locale) -> String { clock(instant, zone: .gmt, locale: locale) }

    private static func historicalClock(_ date: Date, zone: TimeZone, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.gregorianStartDate = .distantPast
        let seconds = date.timeIntervalSinceReferenceDate
        formatter.setLocalizedDateFormatFromTemplate(seconds.rounded(.towardZero) == seconds ? "yMdjms" : "yMdjmsSSS")
        let local = formatter.string(from: date)
        formatter.dateFormat = "XXXXX"
        return local + " " + formatter.string(from: date)
    }

    // 包含最后一个可查询日的次日零时，以便显示止于该边界的半开区间。
    private static let civilSeconds: ClosedRange<Double> = -62_135_596_800...253_402_300_800

    private static func clock(_ instant: Instant, zone: TimeZone, locale: Locale) -> String {
        let date = instant.value, utc = date.timeIntervalSince1970
        let offsetLimit = Double(Int32.max)
        guard civilSeconds.lowerBound - offsetLimit <= utc, utc <= civilSeconds.upperBound + offsetLimit else {
            return L10n.string("core.task.timing.unavailable", locale: locale)
        }
        let offset = Double(zone.secondsFromGMT(for: date)), local = utc + offset
        guard abs(offset) <= offsetLimit, civilSeconds.contains(local) else {
            return L10n.string("core.task.timing.unavailable", locale: locale)
        }
        // 本地 1582-10-15 零时之前，默认 Calendar 的儒略历日期与前推公历不一致。
        if local < -12_219_292_800 { return historicalClock(date, zone: zone, locale: locale) }
        var format = Date.FormatStyle(date: .numeric, time: .standard, locale: locale,
            calendar: Calendar(identifier: .gregorian), timeZone: zone).timeZone(.iso8601(.long))
        let seconds = instant.value.timeIntervalSinceReferenceDate
        if seconds.rounded(.towardZero) != seconds { format = format.secondFraction(.fractional(3)) }
        return date.formatted(format)
    }
}
