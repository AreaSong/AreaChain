import CoreContracts

public enum OccurrenceState: String, Hashable, Sendable {
    case pending, inProgress, completed, skipped, cancelled
}

public enum OccurrenceCommand: Hashable, Sendable {
    case start, complete, skip, cancel, reopen, historyRestore
}

public enum FactTime: Hashable, Sendable {
    case known(Instant)
    case unknown
}

public struct OccurrenceFactInput: Hashable, Sendable {
    public enum Source: Hashable, Sendable { case user, imported }
    public let occurredAt: FactTime
    public let recordedAt: Instant
    public let source: Source

    public init(occurredAt: FactTime, recordedAt: Instant, source: Source) {
        self.occurredAt = occurredAt
        self.recordedAt = recordedAt
        self.source = source
    }
}

public struct OccurrenceFact: Hashable, Sendable {
    public let command: OccurrenceCommand
    public let time: OccurrenceFactInput
    public let restoration: OccurrenceHistoryRestoration?

    init(command: OccurrenceCommand, time: OccurrenceFactInput, restoration: OccurrenceHistoryRestoration? = nil) {
        self.command = command
        self.time = time
        self.restoration = restoration
    }
}

public struct OccurrenceEditContext: Hashable, Sendable {
    public let expectedRevision: ObjectRevision
    public let newRevision: ObjectRevision

    public init(expectedRevision: ObjectRevision, newRevision: ObjectRevision) {
        self.expectedRevision = expectedRevision
        self.newRevision = newRevision
    }
}

public struct TaskOccurrence: Hashable, Sendable {
    public let reference: OccurrenceRef
    public let definitionRevision: ObjectRevisionRef
    public let allowsSkipping: Bool
    public package(set) var recurrence: TaskOccurrenceRecurrence?
    public internal(set) var revision: ObjectRevision
    public internal(set) var timing: OccurrenceTiming
    public internal(set) var state: OccurrenceState
    public internal(set) var facts: [OccurrenceFact]

    public init(definition: TaskDefinition, id: OccurrenceID, revision: ObjectRevision,
                timing: OccurrenceTiming = OccurrenceTiming()) throws {
        guard definition.availability == .active else { throw DomainValidation.inactiveDefinition }
        self.reference = OccurrenceRef(task: definition.reference.object, occurrence: id)
        self.definitionRevision = definition.reference
        self.allowsSkipping = definition.allowsSkipping
        self.revision = revision
        self.timing = timing
        self.state = .pending
        self.facts = []
    }

    package init(definition: TaskDefinition, id: OccurrenceID, revision: ObjectRevision, slot: DerivedTaskRecurrenceSlot, application: Int) throws {
        guard definition.kind == .repeating else { throw TaskRecurrenceValidation.invalidSlot }
        try self.init(definition: definition, id: id, revision: revision, timing: .init(plan: slot.plan))
        recurrence = .init(origin: slot, application: application)
    }

    func validate(_ context: OccurrenceEditContext, changing: Bool) throws {
        guard revision == context.expectedRevision else { throw DomainValidation.staleRevision }
        if changing && revision == context.newRevision { throw DomainValidation.unchangedRevision }
    }
}

public enum OccurrenceMutation: Equatable, Sendable {
    case changed(TaskOccurrence)
    case noChange(TaskOccurrence)

    public var occurrence: TaskOccurrence {
        switch self {
        case .changed(let occurrence), .noChange(let occurrence): occurrence
        }
    }
}
