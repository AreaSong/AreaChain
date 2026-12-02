import CoreContracts
import Domain

public struct TaskRecurrenceDefinition: Equatable, Sendable {
    public let definition: TaskDefinition
    public let document: ContentDocument
    public let rule: TaskRecurrenceRule

    public init(definition: TaskDefinition, document: ContentDocument, rule: TaskRecurrenceRule) throws {
        guard definition.kind == .repeating,
              document.owner == DocumentOwner(object: definition.reference.object, kind: .taskDescription) else {
            throw TaskAggregateError.invalidAggregate
        }
        self.definition = definition
        self.document = document
        self.rule = rule
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.definition == rhs.definition && lhs.definition.title.utf8.elementsEqual(rhs.definition.title.utf8)
            && lhs.document == rhs.document && lhs.rule == rhs.rule
    }
}

public struct TaskRecurrenceCreation: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let input: TaskRecurrenceDefinition

    public init(reference: CommitRequestRef, input: TaskRecurrenceDefinition) throws {
        try LibraryScope(library: reference.library).validate(input.definition.reference.object)
        self.reference = reference
        self.input = input
    }
}

/// 只读选择凭据包含原槽和所见规则依据。派生行不使用伪造物理修订。
public struct TaskRecurrenceSelection: Equatable, Sendable {
    public enum Basis: Equatable, Sendable {
        case absent
        case unprotected(ObjectRevision)
    }
    public let reference: OccurrenceRef
    public let slot: DerivedTaskRecurrenceSlot
    public let basis: Basis
    package let application: Int
    public let lifecycleRevision: ObjectRevision?

    package init(reference: OccurrenceRef, slot: DerivedTaskRecurrenceSlot, basis: Basis, application: Int = 0,
                 lifecycleRevision: ObjectRevision? = nil) {
        self.reference = reference
        self.slot = slot
        self.basis = basis
        self.application = application
        self.lifecycleRevision = lifecycleRevision
    }

    public func matchesOrigin(of occurrence: TaskOccurrence) -> Bool {
        occurrence.reference == reference && occurrence.recurrence?.origin == slot && occurrence.recurrence?.application == application
    }
}

public enum TaskRecurrencePlanItem: Equatable, Sendable {
    case derived(definition: TaskDefinition, target: TaskRecurrenceSelection)
    case recorded(TaskAggregateSnapshot)

    public var reference: OccurrenceRef {
        switch self {
        case .derived(_, let target): target.reference
        case .recorded(let item): item.occurrence.reference
        }
    }

    public var plan: OccurrencePlan {
        switch self {
        case .derived(_, let target): target.slot.plan
        case .recorded(let item): item.occurrence.timing.plan
        }
    }
}

public struct TaskPlanRangeCursor: Equatable, Sendable {
    package enum Position: Equatable, Sendable {
        case recorded(after: OccurrenceRef?)
        case derived(task: ObjectRef?, application: Int?, after: RecurrenceCoordinate?)
    }

    public let query: OccurrencePlanRange
    public let filter: TaskListFilter
    public let order: TaskPlanRangeOrder
    package let position: Position
    package let stamp: ListReadStamp
    package let filteredLimit: Int?
    package let priorityScan: TaskPlanPriorityScan?

    package init(query: OccurrencePlanRange, position: Position, stamp: ListReadStamp,
                 filter: TaskListFilter = .init(), filteredLimit: Int? = nil, priorityScan: TaskPlanPriorityScan? = nil) {
        self.query = query
        self.filter = filter
        self.position = position
        self.stamp = stamp
        self.filteredLimit = filteredLimit
        self.priorityScan = priorityScan
        order = priorityScan == nil ? .stable : .priority
    }
}

public struct TaskPlanRangePage: Equatable, Sendable {
    public let items: [TaskRecurrencePlanItem]
    public let unresolved: [TaskRecurrencePlanItem]
    /// 结果尚未覆盖整个范围时返回位置，包括本页没有项目的情况。
    public let next: TaskPlanRangeCursor?
    public let filterEvidence: TaskListFilterEvidence?

    package init(items: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem], next: TaskPlanRangeCursor?,
                 filterEvidence: TaskListFilterEvidence? = nil) {
        self.items = items
        self.unresolved = unresolved
        self.next = next
        self.filterEvidence = filterEvidence
    }
}

public protocol TaskRecurrencePersistencePort: Sendable {
    func createRecurringTask(_ request: TaskRecurrenceCreation) throws -> CommitOutcome<TaskRecurrenceDefinition>
    func resolveRecurringTaskCreation(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceDefinition>?
    func listTaskPlans(in query: OccurrencePlanRange, limit: Int, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage
    func checkTaskRecurrenceSelection(_ selection: TaskRecurrenceSelection) throws
    func readRecurringTask(_ lookup: TaskTargetLookup) throws -> TaskRecurrenceHead
    func changeRecurringTask(_ request: TaskRecurrenceChange) throws -> CommitOutcome<TaskRecurrenceHead>
    func resolveRecurringTaskChange(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceHead>?
}

extension TaskRecurrencePersistencePort {
    public func checkTaskRecurrenceSelection(_ selection: TaskRecurrenceSelection) throws { throw TaskPersistenceError.unavailable }

    public func listTaskPlans(in query: OccurrencePlanRange, limit: Int) throws -> TaskPlanRangePage {
        try listTaskPlans(in: query, limit: limit, after: nil)
    }
}
