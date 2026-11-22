import Domain
import Foundation
import SwiftUI

struct CoreTaskTimingRows: View {
    @Environment(\.locale) private var locale
    let timing: OccurrenceTiming

    var body: some View {
        if let plan = CoreTaskTimingDisplay.plan(timing.plan, locale: locale) {
            line(plan, id: "core.task.plan")
        }
        if let deadline = timing.deadline {
            line(CoreTaskTimingDisplay.deadline(deadline, locale: locale), id: "core.task.deadline")
        }
    }

    private func line(_ value: String, id: String) -> some View {
        Text(value).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
    }
}

enum CoreTaskTimingDisplay {
    static func plan(_ plan: OccurrencePlan, locale: Locale) -> String? {
        switch plan {
        case .unscheduled: return nil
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

    private static func clock(_ instant: Instant, zone: TimeZone, locale: Locale) -> String {
        var format = Date.FormatStyle(date: .numeric, time: .standard, locale: locale,
            calendar: Calendar(identifier: .gregorian), timeZone: zone).timeZone(.iso8601(.long))
        let seconds = instant.value.timeIntervalSinceReferenceDate
        if seconds.rounded(.towardZero) != seconds { format = format.secondFraction(.fractional(3)) }
        return instant.value.formatted(format)
    }
}
