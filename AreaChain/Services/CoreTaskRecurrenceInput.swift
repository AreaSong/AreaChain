import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTaskRecurrenceInput {
    static let ruleKeys = ["repeat", "repeat-from", "repeat-until", "repeat-zone", "repeat-plan", "repeat-days",
        "repeat-clock", "repeat-end-clock", "repeat-end-day-offset", "repeat-weekdays", "repeat-month", "repeat-day",
        "repeat-weekday", "repeat-ordinal", "repeat-seconds", "repeat-duration"]
    static let rangeKeys = ["plan-from", "plan-through"]

    static var ruleParameters: [CommandParameter] { ruleKeys.map { .init(key: $0, type: .text) } }

    static func creation(_ fields: [String: String], library: LibraryID) throws -> TaskRecurrenceCreation {
        guard Set(fields.keys).isSubset(of: Set(ruleKeys + ["title", "body", "priority", "allow-skip"])) else {
            throw CoreTaskFailure.invalidRecurrence
        }
        let (definition, document) = try CoreTaskRequests.draftDefinition(fields, library: library, kind: .repeating)
        return try .init(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            input: .init(definition: definition, document: document, rule: rule(fields, track: .fresh())))
    }

    static func rule(_ fields: [String: String], track: RecurrenceTrackID) throws -> TaskRecurrenceRule {
        guard let pattern = fields["repeat"], let start = fields["repeat-from"], let zone = fields["repeat-zone"],
              let shape = fields["repeat-plan"] else { throw CoreTaskFailure.invalidRecurrence }
        let schedule: TaskRecurrenceRule.Schedule
        let end: TaskRecurrenceRule.End?
        if pattern == "elapsed" {
            guard let seconds = fields["repeat-seconds"].flatMap(Int.init) else { throw CoreTaskFailure.invalidRecurrence }
            let timing = try elapsedTiming(shape, fields: fields)
            schedule = try .elapsed(anchor: CoreTaskTimingInput.instant(start), everySeconds: seconds, timing: timing)
            end = try fields["repeat-until"].map { .instant(try CoreTaskTimingInput.instant($0)) }
        } else {
            schedule = try .calendar(anchor: civil(start), pattern: calendarPattern(pattern, fields: fields),
                timing: calendarTiming(shape, fields: fields))
            end = try fields["repeat-until"].map { .civilDay(try civil($0)) }
        }
        let accepted = ["repeat", "repeat-from", "repeat-until", "repeat-zone", "repeat-plan"]
            + usedKeys(pattern: pattern, shape: shape)
        guard fields.keys.filter({ $0.hasPrefix("repeat") }).allSatisfy(accepted.contains) else {
            throw CoreTaskFailure.invalidRecurrence
        }
        return try .init(revision: .fresh(), track: track, timeZone: .init(zone), schedule: schedule, endExclusive: end)
    }

    static func range(_ fields: [String: String]) throws -> OccurrencePlanRange {
        guard let from = fields["plan-from"], let through = fields["plan-through"], let zone = fields["zone"],
              fields["plan-day"] == nil else { throw CoreTaskFailure.invalidPlanDay }
        do { return try .init(dates: .init(start: civil(from), inclusiveEnd: civil(through)), zone: .init(zone)) }
        catch { throw CoreTaskFailure.invalidPlanDay }
    }

    static func change(_ operation: CoreTaskOperation, head: TaskRecurrenceHead, fields: [String: String]) throws -> TaskRecurrenceChange {
        guard let raw = fields["from-slot"] else { throw CoreTaskFailure.invalidRecurrence }
        let boundary: RecurrenceCoordinate
        switch head.rule.schedule {
        case .calendar: boundary = try .civil(civil(raw))
        case .elapsed:
            guard raw.hasPrefix("elapsed:"), let index = UInt64(raw.dropFirst("elapsed:".count)) else {
                throw CoreTaskFailure.invalidRecurrence
            }
            boundary = .elapsed(index)
        }
        let edit: TaskRecurrenceChange.Edit
        let start: TaskRecurrenceChange.NewTrackStart?
        switch operation {
        case .pauseRepeat: edit = .pause; start = nil
        case .resumeRepeat: edit = .resume; start = nil
        case .endRepeat: edit = .end; start = nil
        case .repeatRule:
            let candidate = try rule(fields, track: head.rule.track)
            let sameTrack = head.rule.sharesRecurrenceTrack(with: candidate)
            let replacement = sameTrack ? candidate : try rule(fields, track: .fresh())
            edit = .replace(replacement)
            if let value = fields["new-from"], let zone = fields["new-from-zone"] { start = try .civilDay(civil(value), .init(zone)) }
            else if let value = fields["new-from"], fields["new-from-zone"] == nil {
                start = try .instant(CoreTaskTimingInput.instant(value))
            } else {
                guard fields["new-from"] == nil, fields["new-from-zone"] == nil else { throw CoreTaskFailure.invalidRecurrence }
                start = nil
            }
        default: throw CoreTaskFailure.invalidRecurrence
        }
        return try .init(reference: .init(library: head.task.library, invocation: .fresh(), request: .fresh()), task: head.task,
            expected: head.commit, boundary: .init(track: head.rule.track, coordinate: boundary), edit: edit,
            newTrackStart: start, lifecycleRevision: head.lifecycleRevision)
    }

    private static func calendarPattern(_ pattern: String, fields: [String: String]) throws -> CalendarRecurrencePattern {
        switch pattern {
        case "daily": return .daily
        case "weekly":
            guard let raw = fields["repeat-weekdays"] else { throw CoreTaskFailure.invalidRecurrence }
            let weekdays = try raw.split(separator: ",", omittingEmptySubsequences: false).map { try weekday(String($0)) }
            guard Set(weekdays).count == weekdays.count else { throw CoreTaskFailure.invalidRecurrence }
            return .weekly(Set(weekdays))
        case "month-day":
            guard let day = fields["repeat-day"].flatMap(Int.init) else { throw CoreTaskFailure.invalidRecurrence }
            return .monthly(.day(day))
        case "month-end": return .monthly(.lastDay)
        case "month-weekday":
            guard let day = fields["repeat-weekday"], let ordinal = fields["repeat-ordinal"].flatMap(Int.init) else {
                throw CoreTaskFailure.invalidRecurrence
            }
            return try .monthly(.weekday(weekday(day), ordinal: ordinal))
        case "yearly":
            guard let month = fields["repeat-month"].flatMap(Int.init), let day = fields["repeat-day"].flatMap(Int.init) else {
                throw CoreTaskFailure.invalidRecurrence
            }
            return .yearly(month: month, .day(day))
        default: throw CoreTaskFailure.invalidRecurrence
        }
    }

    private static func elapsedTiming(_ shape: String, fields: [String: String]) throws -> ElapsedRecurrenceTiming {
        switch shape {
        case "all-day": return try .allDay(dayCount: optionalInteger("repeat-days", fields: fields, default: 1))
        case "point": return .point
        case "interval":
            guard let length = fields["repeat-duration"].flatMap(Int.init) else { throw CoreTaskFailure.invalidRecurrence }
            return .interval(seconds: length)
        default: throw CoreTaskFailure.invalidRecurrence
        }
    }

    private static func calendarTiming(_ shape: String, fields: [String: String]) throws -> CalendarRecurrenceTiming {
        switch shape {
        case "all-day": return try .allDay(dayCount: optionalInteger("repeat-days", fields: fields, default: 1))
        case "point": return try .point(clock(fields["repeat-clock"]))
        case "interval":
            return try .interval(start: clock(fields["repeat-clock"]), end: clock(fields["repeat-end-clock"]),
                endDayOffset: optionalInteger("repeat-end-day-offset", fields: fields, default: 0))
        default: throw CoreTaskFailure.invalidRecurrence
        }
    }

    static func usedKeys(pattern: String, shape: String) -> [String] {
        let cadence: [String] = switch pattern {
        case "weekly": ["repeat-weekdays"]
        case "month-day": ["repeat-day"]
        case "month-weekday": ["repeat-weekday", "repeat-ordinal"]
        case "yearly": ["repeat-month", "repeat-day"]
        case "elapsed": ["repeat-seconds"]
        default: []
        }
        let timing: [String] = switch (pattern == "elapsed", shape) {
        case (_, "all-day"): ["repeat-days"]
        case (false, "point"): ["repeat-clock"]
        case (false, "interval"): ["repeat-clock", "repeat-end-clock", "repeat-end-day-offset"]
        case (true, "interval"): ["repeat-duration"]
        default: []
        }
        return cadence + timing
    }

    private static func optionalInteger(_ key: String, fields: [String: String], default fallback: Int) throws -> Int {
        guard let raw = fields[key] else { return fallback }
        guard let value = Int(raw) else { throw CoreTaskFailure.invalidRecurrence }
        return value
    }

    private static func clock(_ raw: String?) throws -> RecurrenceClock {
        let parts = raw?.split(separator: ":", omittingEmptySubsequences: false) ?? []
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]) else { throw CoreTaskFailure.invalidRecurrence }
        return try .init(hour: hour, minute: minute, second: parts.count == 3 ? Int(parts[2]) ?? 0 : 0)
    }

    private static func weekday(_ raw: String) throws -> RecurrenceWeekday {
        let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        guard let index = names.firstIndex(of: raw) else { throw CoreTaskFailure.invalidRecurrence }
        return RecurrenceWeekday.allCases[index]
    }

    private static func civil(_ raw: String) throws -> CivilDate {
        try CoreRecordDates.explicitDay(raw, validation: .storedCivilDate)
    }
}
