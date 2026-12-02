import CoreContracts
import Domain

public struct TaskGroupHistoryMember: Equatable, Sendable {
    public let current: OccurrenceRevisionRef
    public let lifecycle: ObjectRevision?

    package init(current: OccurrenceRevisionRef, lifecycle: ObjectRevision?) {
        self.current = current; self.lifecycle = lifecycle
    }
}

public struct TaskGroupHistoryCandidate: Equatable, Sendable {
    public let head: Int64
    public let source: Int64
    public let root: ObjectRef
    public let members: [TaskGroupHistoryMember]

    package init(head: Int64, source: Int64, root: ObjectRef, members: [TaskGroupHistoryMember]) {
        self.head = head; self.source = source; self.root = root; self.members = members
    }

    public func prepare(reference: CommitRequestRef, direction: BusinessHistoryDirection, at time: Instant) -> TaskGroupHistoryCommand {
        .init(reference: reference, direction: direction, candidate: self,
            edits: members.map { .init(target: $0.current.occurrence, newRevision: .fresh()) }, time: time)
    }
}

public struct TaskGroupHistoryCommand: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let direction: BusinessHistoryDirection
    public let candidate: TaskGroupHistoryCandidate
    public let edits: [GroupCompletionEdit]
    public let time: Instant

    package init(reference: CommitRequestRef, direction: BusinessHistoryDirection, candidate: TaskGroupHistoryCandidate,
                 edits: [GroupCompletionEdit], time: Instant) {
        self.reference = reference; self.direction = direction; self.candidate = candidate; self.edits = edits; self.time = time
    }
}

public struct TaskGroupHistoryApplied: Equatable, Sendable {
    public let command: TaskGroupHistoryCommand
    public let event: BusinessHistoryEvent
    public let output: [TaskAggregateSnapshot]

    package init(command: TaskGroupHistoryCommand, event: BusinessHistoryEvent, output: [TaskAggregateSnapshot]) {
        self.command = command; self.event = event; self.output = output
    }
}

public protocol TaskGroupHistoryPersistencePort: Sendable {
    func commitTaskGroupHistory(_ command: TaskGroupHistoryCommand, cancellation: ContentSearchCancellation?)
        throws -> CommitOutcome<TaskGroupHistoryApplied>
    func resolveTaskGroupHistory(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskGroupHistoryApplied>?
}

public extension TaskGroupHistoryPersistencePort {
    func commitTaskGroupHistory(_ command: TaskGroupHistoryCommand) throws -> CommitOutcome<TaskGroupHistoryApplied> {
        try commitTaskGroupHistory(command, cancellation: nil)
    }
}
