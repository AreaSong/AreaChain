import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum StoreCoding {
    static func uuid(_ text: String) throws -> UUID {
        guard let uuid = UUID(uuidString: text) else { throw TaskPersistenceError.corruptRecord }
        return uuid
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw TaskPersistenceError.corruptRecord }
    }

    static func object(library: String, object: String) throws -> ObjectRef {
        try ObjectRef(library: .init(rawValue: uuid(library)), object: .init(rawValue: uuid(object)))
    }
}

struct StoredDefinition: Codable {
    let format: Int
    let library: String
    let object: String
    let revision: String
    let title: String
    let kind: String
    let availability: String
    let allowsSkipping: Bool
    let priority: String?
    private let lifecycle: StoredTaskLifecycle?

    init(_ definition: TaskDefinition) {
        lifecycle = definition.lifecycle.map(StoredTaskLifecycle.init)
        priority = definition.priority == .unmarked ? nil : definition.priority.rawValue
        format = priority == nil ? 1 : 2; library = definition.reference.object.library.rawValue.uuidString
        object = definition.reference.object.object.rawValue.uuidString
        revision = definition.reference.revision.rawValue.uuidString; title = definition.title
        kind = definition.kind == .oneTime ? "oneTime" : "repeating"
        switch definition.availability {
        case .active: availability = "active"
        case .paused: availability = "paused"
        case .ended: availability = "ended"
        }
        allowsSkipping = definition.allowsSkipping
    }

    func value() throws -> TaskDefinition {
        guard ["oneTime", "repeating"].contains(kind) else { throw TaskPersistenceError.corruptRecord }
        let parsedPriority: TaskPriority
        if format == 1, priority == nil { parsedPriority = .unmarked }
        else if format == 2, let priority, let value = TaskPriority(rawValue: priority), value != .unmarked { parsedPriority = value }
        else { throw TaskPersistenceError.corruptRecord }
        let status: TaskDefinition.Availability
        switch availability {
        case "active": status = .active
        case "paused": status = .paused
        case "ended": status = .ended
        default: throw TaskPersistenceError.corruptRecord
        }
        return try TaskDefinition(reference: .init(object: StoreCoding.object(library: library, object: object),
            revision: .init(rawValue: StoreCoding.uuid(revision))), title: title,
            kind: kind == "oneTime" ? .oneTime : .repeating, availability: status, allowsSkipping: allowsSkipping, priority: parsedPriority,
            lifecycle: lifecycle?.value())
    }
}

private struct StoredTaskLifecycle: Codable {
    let revision: String
    let recycled: Bool
    let effectiveAt: Double

    init(_ value: TaskDefinition.Lifecycle) {
        revision = value.revision.rawValue.uuidString
        recycled = value.isRecycled
        effectiveAt = value.effectiveAt.value.timeIntervalSinceReferenceDate
    }

    func value() throws -> TaskDefinition.Lifecycle {
        try .init(revision: .init(validating: revision), isRecycled: recycled,
            effectiveAt: Instant(Date(timeIntervalSinceReferenceDate: effectiveAt)))
    }
}

struct StoredOccurrence: Codable {
    let format: Int
    let library: String
    let task: String
    let occurrence: String
    let definitionRevision: String
    let allowsSkipping: Bool
    let revision: String
    let timing: StoredTiming
    let state: String
    let facts: [StoredFact]
    let recurrence: StoredOccurrenceRecurrence?

    init(_ occurrence: TaskOccurrence) {
        recurrence = occurrence.recurrence.map(StoredOccurrenceRecurrence.init)
        format = recurrence == nil ? 1 : 2; library = occurrence.reference.task.library.rawValue.uuidString
        task = occurrence.reference.task.object.rawValue.uuidString
        self.occurrence = occurrence.reference.occurrence.rawValue.uuidString
        definitionRevision = occurrence.definitionRevision.revision.rawValue.uuidString
        allowsSkipping = occurrence.allowsSkipping; revision = occurrence.revision.rawValue.uuidString
        timing = StoredTiming(occurrence.timing)
        switch occurrence.state {
        case .pending: state = "pending"
        case .inProgress: state = "inProgress"
        case .completed: state = "completed"
        case .skipped: state = "skipped"
        case .cancelled: state = "cancelled"
        }
        facts = occurrence.facts.map { StoredFact($0) }
    }

    func value() throws -> TaskOccurrence {
        guard format == (recurrence == nil ? 1 : 2) else { throw TaskPersistenceError.corruptRecord }
        let stateValue: OccurrenceState
        switch state {
        case "pending": stateValue = .pending
        case "inProgress": stateValue = .inProgress
        case "completed": stateValue = .completed
        case "skipped": stateValue = .skipped
        case "cancelled": stateValue = .cancelled
        default: throw TaskPersistenceError.corruptRecord
        }
        let object = try StoreCoding.object(library: library, object: task)
        let snapshot = try OccurrenceSnapshot(reference: .init(task: object, occurrence: .init(rawValue: StoreCoding.uuid(occurrence))),
            definitionRevision: .init(object: object, revision: .init(rawValue: StoreCoding.uuid(definitionRevision))),
            allowsSkipping: allowsSkipping, revision: .init(rawValue: StoreCoding.uuid(revision)),
            timing: timing.value(), state: stateValue, facts: facts.map { try $0.value() }, recurrence: recurrence?.value())
        return try TaskOccurrence(restoring: snapshot)
    }
}

struct StoredFact: Codable {
    let command: String
    let occurredAt: Double?
    let recordedAt: Double
    let source: String
    let restoration: StoredOccurrenceHistory?

    init(_ fact: OccurrenceFact) {
        switch fact.command {
        case .start: command = "start"
        case .complete: command = "complete"
        case .skip: command = "skip"
        case .cancel: command = "cancel"
        case .reopen: command = "reopen"
        case .historyRestore: command = "historyRestore"
        }
        if case .known(let instant) = fact.time.occurredAt { occurredAt = instant.value.timeIntervalSinceReferenceDate }
        else { occurredAt = nil }
        recordedAt = fact.time.recordedAt.value.timeIntervalSinceReferenceDate
        source = fact.time.source == .user ? "user" : "imported"
        restoration = fact.restoration.map(StoredOccurrenceHistory.init)
    }

    func value() throws -> OccurrenceSnapshot.Fact {
        let commandValue: OccurrenceCommand
        switch command {
        case "start": commandValue = .start
        case "complete": commandValue = .complete
        case "skip": commandValue = .skip
        case "cancel": commandValue = .cancel
        case "reopen": commandValue = .reopen
        case "historyRestore": commandValue = .historyRestore
        default: throw TaskPersistenceError.corruptRecord
        }
        guard ["user", "imported"].contains(source) else { throw TaskPersistenceError.corruptRecord }
        let occurred: FactTime = try occurredAt.map { .known(try Instant(Date(timeIntervalSinceReferenceDate: $0))) } ?? .unknown
        return try .init(command: commandValue, time: .init(occurredAt: occurred,
            recordedAt: Instant(Date(timeIntervalSinceReferenceDate: recordedAt)), source: source == "user" ? .user : .imported),
            restoration: restoration?.value())
    }
}
