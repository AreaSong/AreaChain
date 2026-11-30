import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum TaskRecurrenceCoding {
    package static func encode(_ creation: TaskRecurrenceCreation) throws -> Data {
        try canonical(StoredRecurrenceCreation(creation))
    }

    package static func creation(from data: Data) throws -> TaskRecurrenceCreation {
        let value = try StoreCoding.decode(StoredRecurrenceCreation.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ rule: TaskRecurrenceRule) throws -> Data { try canonical(StoredRecurrenceRule(rule)) }

    package static func rule(from data: Data) throws -> TaskRecurrenceRule {
        let value = try StoreCoding.decode(StoredRecurrenceRule.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ change: TaskRecurrenceChange) throws -> Data { try canonical(StoredRecurrenceChange(change)) }
    package static func change(from data: Data) throws -> TaskRecurrenceChange {
        let value = try StoreCoding.decode(StoredRecurrenceChange.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ head: TaskRecurrenceHead) throws -> Data { try canonical(StoredRecurrenceHead(head)) }
    package static func head(from data: Data) throws -> TaskRecurrenceHead {
        let value = try StoreCoding.decode(StoredRecurrenceHead.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ position: RecurrenceCoordinate) throws -> Data { try canonical(StoredRecurrenceCoordinate(position)) }
    package static func position(from data: Data) throws -> RecurrenceCoordinate {
        let value = try StoreCoding.decode(StoredRecurrenceCoordinate.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredRecurrenceCreation: Codable {
    let format: Int
    let library: String
    let invocation: String
    let request: String
    let definition: StoredDefinition
    let document: StoredDocument
    let rule: StoredRecurrenceRule

    init(_ creation: TaskRecurrenceCreation) {
        format = 1
        library = creation.reference.library.rawValue.uuidString
        invocation = creation.reference.invocation.rawValue.uuidString
        request = creation.reference.request.rawValue.uuidString
        definition = .init(creation.input.definition)
        document = .init(creation.input.document)
        rule = .init(creation.input.rule)
    }

    func value() throws -> TaskRecurrenceCreation {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: .init(library: .init(validating: library),
            invocation: .init(validating: invocation), request: .init(validating: request)),
            input: .init(definition: definition.value(), document: document.value(), rule: rule.value()))
    }
}

private struct StoredRecurrenceRule: Codable {
    enum Schedule: Codable {
        case calendar(StoredDate, StoredRecurrencePattern, StoredCalendarRecurrenceTiming)
        case elapsed(Double, Int, StoredElapsedRecurrenceTiming)
    }
    enum End: Codable { case civilDay(StoredDate), instant(Double) }

    let revision: String
    let track: String
    let zone: String
    let schedule: Schedule
    let endExclusive: End?

    init(_ rule: TaskRecurrenceRule) {
        revision = rule.revision.rawValue.uuidString
        track = rule.track.rawValue.uuidString
        zone = rule.timeZone.identifier
        schedule = switch rule.schedule {
        case .calendar(let anchor, let pattern, let timing): .calendar(.init(anchor), .init(pattern), .init(timing))
        case .elapsed(let anchor, let period, let timing):
            .elapsed(anchor.value.timeIntervalSinceReferenceDate, period, .init(timing))
        }
        endExclusive = switch rule.endExclusive {
        case .civilDay(let value): .civilDay(.init(value))
        case .instant(let value): .instant(value.value.timeIntervalSinceReferenceDate)
        case nil: nil
        }
    }

    func value() throws -> TaskRecurrenceRule {
        let decoded: TaskRecurrenceRule.Schedule = switch schedule {
        case .calendar(let anchor, let pattern, let timing):
            try .calendar(anchor: anchor.value(), pattern: pattern.value(), timing: timing.value())
        case .elapsed(let anchor, let period, let timing):
            try .elapsed(anchor: .init(Date(timeIntervalSinceReferenceDate: anchor)), everySeconds: period, timing: timing.value)
        }
        let end: TaskRecurrenceRule.End? = switch endExclusive {
        case .civilDay(let value): try .civilDay(value.value())
        case .instant(let value): try .instant(.init(Date(timeIntervalSinceReferenceDate: value)))
        case nil: nil
        }
        return try .init(revision: .init(validating: revision), track: .init(validating: track), timeZone: .init(zone),
            schedule: decoded, endExclusive: end)
    }
}

private enum StoredRecurrencePattern: Codable {
    case daily, weekly([Int]), monthly(StoredMonthlyDay), yearly(Int, StoredMonthlyDay)

    init(_ value: CalendarRecurrencePattern) {
        switch value {
        case .daily: self = .daily
        case .weekly(let days): self = .weekly(days.map(\.rawValue).sorted())
        case .monthly(let day): self = .monthly(.init(day))
        case .yearly(let month, let day): self = .yearly(month, .init(day))
        }
    }

    func value() throws -> CalendarRecurrencePattern {
        switch self {
        case .daily: return .daily
        case .weekly(let days):
            let resolved = days.compactMap(RecurrenceWeekday.init(rawValue:))
            guard resolved.count == days.count, Set(resolved).count == days.count else {
                throw TaskPersistenceError.corruptRecord
            }
            return .weekly(Set(resolved))
        case .monthly(let pattern): return try .monthly(pattern.value())
        case .yearly(let month, let pattern): return try .yearly(month: month, pattern.value())
        }
    }
}

private enum StoredMonthlyDay: Codable {
    case day(Int), lastDay, weekday(Int, Int)
    init(_ value: CalendarRecurrenceDay) {
        self = switch value {
        case .day(let day): .day(day)
        case .lastDay: .lastDay
        case .weekday(let day, let ordinal): .weekday(day.rawValue, ordinal)
        }
    }

    func value() throws -> CalendarRecurrenceDay {
        switch self {
        case .day(let day): return .day(day)
        case .lastDay: return .lastDay
        case .weekday(let day, let ordinal):
            guard let weekday = RecurrenceWeekday(rawValue: day) else { throw TaskPersistenceError.corruptRecord }
            return .weekday(weekday, ordinal: ordinal)
        }
    }
}

private enum StoredElapsedRecurrenceTiming: Codable {
    case allDay(Int), point, interval(Int)
    init(_ timing: ElapsedRecurrenceTiming) {
        self = switch timing {
        case .allDay(let count): .allDay(count)
        case .point: .point
        case .interval(let length): .interval(length)
        }
    }

    var value: ElapsedRecurrenceTiming {
        switch self {
        case .allDay(let count): .allDay(dayCount: count)
        case .point: .point
        case .interval(let length): .interval(seconds: length)
        }
    }
}

enum StoredCalendarRecurrenceTiming: Codable {
    case allDay(Int), point(Int), interval(Int, Int, Int)
    init(_ timing: CalendarRecurrenceTiming) {
        self = switch timing {
        case .allDay(let count): .allDay(count)
        case .point(let clock): .point(clock.secondsFromMidnight)
        case .interval(let start, let end, let offset): .interval(start.secondsFromMidnight, end.secondsFromMidnight, offset)
        }
    }

    func value() throws -> CalendarRecurrenceTiming {
        switch self {
        case .allDay(let count): return .allDay(dayCount: count)
        case .point(let value): return try .point(Self.clock(value))
        case .interval(let start, let end, let offset):
            return try .interval(start: Self.clock(start), end: Self.clock(end), endDayOffset: offset)
        }
    }

    private static func clock(_ value: Int) throws -> RecurrenceClock {
        try .init(hour: value / 3600, minute: value % 3600 / 60, second: value % 60)
    }
}

enum StoredRecurrenceCoordinate: Codable {
    case civil(StoredDate), elapsed(UInt64)
    init(_ value: RecurrenceCoordinate) {
        self = switch value {
        case .civil(let day): .civil(.init(day))
        case .elapsed(let index): .elapsed(index)
        }
    }

    func value() throws -> RecurrenceCoordinate {
        switch self {
        case .civil(let date): return try .civil(date.value())
        case .elapsed(let index): return .elapsed(index)
        }
    }
}

struct StoredRecurrenceSlot: Codable {
    let track: String
    let revision: String
    let coordinate: StoredRecurrenceCoordinate
    let plan: StoredPlan

    init(_ value: DerivedTaskRecurrenceSlot) {
        track = value.key.track.rawValue.uuidString
        revision = value.ruleRevision.rawValue.uuidString
        coordinate = .init(value.key.coordinate)
        plan = .init(value.plan)
    }

    func value() throws -> DerivedTaskRecurrenceSlot {
        try .init(key: .init(track: .init(validating: track), coordinate: coordinate.value()),
            ruleRevision: .init(validating: revision), plan: plan.value())
    }
}

struct StoredOccurrenceRecurrence: Codable {
    let slot: StoredRecurrenceSlot
    let application: Int
    let manuallyAdjusted: Bool
    let explicitlyFixed: Bool

    init(_ value: TaskOccurrenceRecurrence) {
        slot = .init(value.origin)
        application = value.application
        manuallyAdjusted = value.manuallyAdjusted
        explicitlyFixed = value.explicitlyFixed
    }

    func value() throws -> TaskOccurrenceRecurrence {
        guard application >= 0 else { throw TaskPersistenceError.corruptRecord }
        return try .init(origin: slot.value(), application: application, manuallyAdjusted: manuallyAdjusted, explicitlyFixed: explicitlyFixed)
    }
}

private struct StoredRecurrenceChange: Codable {
    enum Edit: Codable { case replace(StoredRecurrenceRule), pause, resume, end }
    enum NewTrackStart: Codable { case civilDay(StoredDate, String), instant(Double) }
    let format: Int
    let library: String
    let task: String
    let invocation: String
    let request: String
    let expected: String
    let track: String
    let coordinate: StoredRecurrenceCoordinate
    let edit: Edit
    let newTrackStart: NewTrackStart?
    let lifecycleRevision: String?

    init(_ value: TaskRecurrenceChange) {
        format = 1
        library = value.task.library.rawValue.uuidString
        task = value.task.object.rawValue.uuidString
        invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString
        expected = value.expected.rawValue.uuidString
        track = value.boundary.track.rawValue.uuidString
        coordinate = .init(value.boundary.coordinate)
        edit = switch value.edit {
        case .replace(let rule): .replace(.init(rule))
        case .pause: .pause
        case .resume: .resume
        case .end: .end
        }
        lifecycleRevision = value.lifecycleRevision?.rawValue.uuidString
        newTrackStart = switch value.newTrackStart {
        case .civilDay(let day, let zone): .civilDay(.init(day), zone.identifier)
        case .instant(let instant): .instant(instant.value.timeIntervalSinceReferenceDate)
        case nil: nil
        }
    }

    func value() throws -> TaskRecurrenceChange {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let action: TaskRecurrenceChange.Edit = switch edit {
        case .replace(let rule): try .replace(rule.value())
        case .pause: .pause
        case .resume: .resume
        case .end: .end
        }
        let start: TaskRecurrenceChange.NewTrackStart? = switch newTrackStart {
        case .civilDay(let day, let zone): try .civilDay(day.value(), .init(zone))
        case .instant(let instant): try .instant(.init(Date(timeIntervalSinceReferenceDate: instant)))
        case nil: nil
        }
        return try .init(reference: .init(library: .init(validating: library), invocation: .init(validating: invocation),
            request: .init(validating: request)), task: StoreCoding.object(library: library, object: task),
            expected: .init(validating: expected), boundary: .init(track: .init(validating: track), coordinate: coordinate.value()),
            edit: action, newTrackStart: start, lifecycleRevision: lifecycleRevision.map { try .init(validating: $0) })
    }
}

private struct StoredRecurrenceHead: Codable {
    let library: String
    let task: String
    let commit: String
    let availability: String
    let rule: StoredRecurrenceRule
    let ordinal: Int
    let boundary: StoredRecurrenceCoordinate?
    let activeApplication: Int?

    init(_ value: TaskRecurrenceHead) {
        library = value.task.library.rawValue.uuidString
        task = value.task.object.rawValue.uuidString
        commit = value.commit.rawValue.uuidString
        availability = switch value.availability {
        case .active: "active"
        case .paused: "paused"
        case .ended: "ended"
        }
        rule = .init(value.rule)
        ordinal = value.ordinal
        boundary = value.boundary.map(StoredRecurrenceCoordinate.init)
        activeApplication = value.activeApplication
    }

    func value() throws -> TaskRecurrenceHead {
        let status: TaskDefinition.Availability
        switch availability {
        case "active": status = .active
        case "paused": status = .paused
        case "ended": status = .ended
        default: throw TaskPersistenceError.corruptRecord
        }
        guard ordinal >= 0, (status == .active) == (activeApplication != nil),
              activeApplication.map({ (0...ordinal).contains($0) }) ?? true else { throw TaskPersistenceError.corruptRecord }
        return try .init(task: StoreCoding.object(library: library, object: task), commit: .init(validating: commit),
            rule: rule.value(), availability: status, ordinal: ordinal, boundary: boundary?.value(), activeApplication: activeApplication)
    }
}
