import CoreContracts
import Domain

public enum BusinessEffectKind: String, Equatable, Sendable {
    case task, taskState, taskGroup, taskEdit, record, recordEdit, resource, bookmark, collection, taskParent, collectionParent, collectionRename, ocrRevision
    case collectionQueryEdit
    case primitiveTask, primitiveDefinition, primitiveOccurrence, primitiveDocumentCreate, primitiveDocumentEdit
    case bookmarkOffline, undo, redo
    case tag, taskPriority, taskReminders, taskSchedule, taskRecurrence, taskRecurrenceChange, taskDefinitionEdit
    case taskDerivedReminders
    case recordRecycle, recordRestore, resourceRecycle, resourceRestore, taskLifecycle, taskRecycle, taskRestore
    case bookmarkRecycle, bookmarkRestore, collectionRecycle, collectionRestore, tagRecycle, tagRestore
}

public struct BusinessHistoryEvent: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let kind: BusinessEffectKind
    public let request: CommitRequestRef?
    public let commit: CommitID?
    public let object: ObjectRef?
    public let occurrence: OccurrenceRef?
    public let source: Int64?
    public let previousTitle: String?
    public let title: String?
    public let previousState: OccurrenceState?
    public let state: OccurrenceState?
    public let previousPriority: TaskPriority?
    public let priority: TaskPriority?
    public let previousReminders: [Instant]?
    public let reminders: [Instant]?
    public let previousSchedule: OccurrenceSchedule?
    public let schedule: OccurrenceSchedule?

    package init(id: Int64, kind: BusinessEffectKind, request: CommitRequestRef?, commit: CommitID?, object: ObjectRef?,
                 occurrence: OccurrenceRef? = nil, source: Int64? = nil, previousTitle: String? = nil, title: String? = nil,
                 previousState: OccurrenceState? = nil, state: OccurrenceState? = nil,
                 previousPriority: TaskPriority? = nil, priority: TaskPriority? = nil,
                 previousReminders: [Instant]? = nil, reminders: [Instant]? = nil,
                 previousSchedule: OccurrenceSchedule? = nil, schedule: OccurrenceSchedule? = nil) {
        self.id = id; self.kind = kind; self.request = request; self.commit = commit; self.object = object
        self.occurrence = occurrence; self.source = source; self.previousTitle = previousTitle; self.title = title
        self.previousState = previousState; self.state = state
        self.previousPriority = previousPriority; self.priority = priority
        self.previousReminders = previousReminders; self.reminders = reminders
        self.previousSchedule = previousSchedule; self.schedule = schedule
    }
}

public struct OccurrenceRevisionRef: Hashable, Sendable {
    public let occurrence: OccurrenceRef
    public let revision: ObjectRevision

    public init(occurrence: OccurrenceRef, revision: ObjectRevision) { self.occurrence = occurrence; self.revision = revision }
}

public struct EditedDocumentRevisionRef: Hashable, Sendable {
    public let metadata: ObjectRevisionRef
    public let content: ContentVersionRef

    public init(metadata: ObjectRevisionRef, content: ContentVersionRef) { self.metadata = metadata; self.content = content }
}

public enum BusinessHistoryTarget: Hashable, Sendable {
    case collection(ObjectRevisionRef)
    case occurrence(OccurrenceRevisionRef)
    case taskReminders(OccurrenceRevisionRef)
    case taskSchedule(OccurrenceRevisionRef)
    case taskDescription(OccurrenceRevisionRef, EditedDocumentRevisionRef)
    case taskPriority(ObjectRevisionRef)
    case taskDefinition(EditedDocumentRevisionRef)
    case recordContent(EditedDocumentRevisionRef)

    public var object: ObjectRef {
        switch self {
        case .collection(let reference), .taskPriority(let reference): reference.object
        case .occurrence(let reference), .taskReminders(let reference), .taskSchedule(let reference): reference.occurrence.task
        case .taskDescription(_, let reference), .taskDefinition(let reference), .recordContent(let reference): reference.metadata.object
        }
    }

    public var revision: ObjectRevision {
        switch self {
        case .collection(let reference), .taskPriority(let reference): reference.revision
        case .occurrence(let reference), .taskReminders(let reference), .taskSchedule(let reference): reference.revision
        case .taskDescription(_, let reference), .taskDefinition(let reference), .recordContent(let reference): reference.metadata.revision
        }
    }

    public var document: EditedDocumentRevisionRef? {
        switch self {
        case .taskDescription(_, let value), .taskDefinition(let value), .recordContent(let value): value
        case .occurrence, .collection, .taskPriority, .taskReminders, .taskSchedule: nil
        }
    }
}

public enum BusinessHistoryDirection: String, CaseIterable, Equatable, Sendable { case undo, redo }

public struct BusinessHistoryCandidate: Equatable, Sendable {
    public let head: Int64
    public let source: Int64
    public let current: BusinessHistoryTarget

    public init(head: Int64, source: Int64, current: BusinessHistoryTarget) {
        self.head = head; self.source = source; self.current = current
    }
}

public enum BusinessHistoryAvailability: Equatable, Sendable {
    case empty, blocked(BusinessHistoryEvent), ready(BusinessHistoryCandidate), readyTaskGroup(TaskGroupHistoryCandidate)
    case readyTaskParent(TaskParentHistoryCandidate)
}

public struct BusinessHistorySnapshot: Equatable, Sendable {
    public let events: [BusinessHistoryEvent]
    public let total: Int
    public let undo: BusinessHistoryAvailability
    public let redo: BusinessHistoryAvailability

    package init(events: [BusinessHistoryEvent], total: Int, undo: BusinessHistoryAvailability, redo: BusinessHistoryAvailability) {
        self.events = events; self.total = total; self.undo = undo; self.redo = redo
    }

    public func availability(_ direction: BusinessHistoryDirection) -> BusinessHistoryAvailability { direction == .undo ? undo : redo }
}

public struct BusinessHistoryCommand: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let direction: BusinessHistoryDirection
    public let candidate: BusinessHistoryCandidate
    public let newRevision: ObjectRevision
    public let newContentRevision: ContentRevision?
    public let time: Instant

    public init(reference: CommitRequestRef, direction: BusinessHistoryDirection, candidate: BusinessHistoryCandidate,
                newRevision: ObjectRevision, newContentRevision: ContentRevision? = nil, time: Instant) {
        self.reference = reference; self.direction = direction; self.candidate = candidate; self.newRevision = newRevision; self.time = time
        self.newContentRevision = newContentRevision
    }
}

public struct BusinessHistoryApplied: Equatable, Sendable {
    public let command: BusinessHistoryCommand
    public let event: BusinessHistoryEvent
    public let output: BusinessHistoryOutput

    package init(command: BusinessHistoryCommand, event: BusinessHistoryEvent, output: BusinessHistoryOutput) {
        self.command = command; self.event = event; self.output = output
    }
}

public enum BusinessHistoryOutput: Equatable, Sendable {
    case collection(CollectionSnapshot)
    case occurrence(TaskAggregateSnapshot)
    case taskReminders(TaskAggregateSnapshot)
    case taskSchedule(TaskAggregateSnapshot)
    case taskDescription(TaskAggregateSnapshot)
    case taskPriority(TaskAggregateSnapshot)
    case taskDefinition(TaskDefinitionContent)
    case recordContent(RecordAggregateSnapshot)
}

/// 普通合成库的同库提交历史。操作选择和当前修订由提交事务重新检查。
public protocol BusinessHistoryPersistencePort: Sendable {
    func readBusinessHistory() throws -> BusinessHistorySnapshot
    func commitBusinessHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied>
    func resolveBusinessHistory(_ request: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>?
}
