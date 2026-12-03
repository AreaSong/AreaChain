import CoreContracts
import Domain

public struct TaskParentHistoryCandidate: Equatable, Sendable {
    public let head: Int64
    public let source: Int64
    public let sourceRequest: CommitRequestRef
    public let sourceCommit: CommitID
    public let assignment: TaskParentAssignment
    public let destination: ObjectRef?
    public let childLifecycle: TaskDefinition.Lifecycle?
    public let parentLifecycle: TaskDefinition.Lifecycle?
    public let destinationLifecycle: TaskDefinition.Lifecycle?

    package init(head: Int64, source: Int64, sourceRequest: CommitRequestRef, sourceCommit: CommitID,
                 assignment: TaskParentAssignment, destination: ObjectRef?, childLifecycle: TaskDefinition.Lifecycle?,
                 parentLifecycle: TaskDefinition.Lifecycle?, destinationLifecycle: TaskDefinition.Lifecycle?) {
        self.head = head; self.source = source; self.sourceRequest = sourceRequest; self.sourceCommit = sourceCommit
        self.assignment = assignment; self.destination = destination; self.childLifecycle = childLifecycle
        self.parentLifecycle = parentLifecycle; self.destinationLifecycle = destinationLifecycle
    }

    public func prepare(reference: CommitRequestRef, direction: BusinessHistoryDirection, at time: Instant) -> TaskParentHistoryCommand {
        .init(reference: reference, direction: direction, candidate: self, newGraphRevision: .fresh(), time: time)
    }
}

public struct TaskParentHistoryCommand: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let direction: BusinessHistoryDirection
    public let candidate: TaskParentHistoryCandidate
    public let newGraphRevision: ObjectRevision
    public let time: Instant

    package init(reference: CommitRequestRef, direction: BusinessHistoryDirection, candidate: TaskParentHistoryCandidate,
                 newGraphRevision: ObjectRevision, time: Instant) {
        self.reference = reference; self.direction = direction; self.candidate = candidate
        self.newGraphRevision = newGraphRevision; self.time = time
    }
}

public struct TaskParentHistoryApplied: Equatable, Sendable {
    public let command: TaskParentHistoryCommand
    public let event: BusinessHistoryEvent
    public let assignment: TaskParentAssignment

    package init(command: TaskParentHistoryCommand, event: BusinessHistoryEvent, assignment: TaskParentAssignment) {
        self.command = command; self.event = event; self.assignment = assignment
    }
}

public protocol TaskParentHistoryPersistencePort: Sendable {
    func commitTaskParentHistory(_ command: TaskParentHistoryCommand) throws -> CommitOutcome<TaskParentHistoryApplied>
    func resolveTaskParentHistory(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskParentHistoryApplied>?
}
