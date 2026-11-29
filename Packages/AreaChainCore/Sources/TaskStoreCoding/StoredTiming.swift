import ApplicationCore
import Domain
import Foundation

struct StoredDate: Codable {
    let year: Int
    let month: Int
    let day: Int

    init(_ date: CivilDate) { year = date.year; month = date.month; day = date.day }
    func value() throws -> CivilDate { try CivilDate(year: year, month: month, day: day) }
}

enum StoredPlan: Codable {
    case unscheduled
    case unresolved(StoredDate, String, StoredCalendarRecurrenceTiming, String)
    case allDay(StoredDate, StoredDate)
    case point(Double, String)
    case interval(Double, Double, String)

    init(_ plan: OccurrencePlan) {
        switch plan {
        case .unscheduled: self = .unscheduled
        case .unresolved(let value):
            self = .unresolved(.init(value.originalDay), value.timeZone.identifier, .init(value.timing), value.problem.rawValue)
        case .allDay(let span): self = .allDay(StoredDate(span.start), StoredDate(span.endExclusive))
        case .point(let point): self = .point(point.instant.value.timeIntervalSinceReferenceDate, point.timeZone.identifier)
        case .interval(let span):
            self = .interval(span.start.value.timeIntervalSinceReferenceDate, span.endExclusive.value.timeIntervalSinceReferenceDate, span.timeZone.identifier)
        }
    }

    func value() throws -> OccurrencePlan {
        switch self {
        case .unscheduled: return .unscheduled
        case .unresolved(let day, let zone, let timing, let raw):
            guard let problem = UnresolvedRecurrencePlan.Problem(rawValue: raw) else { throw TaskPersistenceError.corruptRecord }
            let decoded = try timing.value()
            guard case .interval = decoded else { throw TaskPersistenceError.corruptRecord }
            return try .unresolved(.init(originalDay: day.value(), timeZone: .init(zone), timing: decoded, problem: problem))
        case .allDay(let start, let end): return try .allDay(.init(start: start.value(), endExclusive: end.value()))
        case .point(let seconds, let zone):
            return try .point(.init(instant: Instant(Date(timeIntervalSinceReferenceDate: seconds)), timeZone: PlanningTimeZone(zone)))
        case .interval(let start, let end, let zone):
            return try .interval(.init(start: Instant(Date(timeIntervalSinceReferenceDate: start)),
                endExclusive: Instant(Date(timeIntervalSinceReferenceDate: end)), timeZone: PlanningTimeZone(zone)))
        }
    }
}

enum StoredDeadline: Codable {
    case date(StoredDate, String)
    case instant(Double)

    init(_ deadline: OccurrenceDeadline) {
        switch deadline {
        case .date(let date, let zone): self = .date(StoredDate(date), zone.identifier)
        case .instant(let time): self = .instant(time.value.timeIntervalSinceReferenceDate)
        }
    }

    func value() throws -> OccurrenceDeadline {
        switch self {
        case .date(let date, let zone): return try .date(date.value(), timeZone: PlanningTimeZone(zone))
        case .instant(let seconds): return try .instant(Instant(Date(timeIntervalSinceReferenceDate: seconds)))
        }
    }
}

/// 私有格式直接保存 Foundation 参考日秒数，避免 epoch 偏移的浮点精度损失；不是同步/备份格式。
struct StoredTiming: Codable {
    let plan: StoredPlan
    let deadline: StoredDeadline?
    let reminders: [Double]

    init(_ timing: OccurrenceTiming) {
        plan = StoredPlan(timing.plan); deadline = timing.deadline.map(StoredDeadline.init)
        reminders = timing.reminders.map { $0.value.timeIntervalSinceReferenceDate }
    }

    func value() throws -> OccurrenceTiming {
        try OccurrenceTiming(plan: plan.value(), deadline: deadline?.value(),
            reminders: reminders.map { try Instant(Date(timeIntervalSinceReferenceDate: $0)) })
    }
}
