import CoreContracts
import Domain

/// 当前定义、已落盘的明确执行与说明；不代表访问资格或跨页冻结快照。
public struct TaskAggregateSnapshot: Equatable, Sendable {
    public let definition: TaskDefinition
    public let occurrence: TaskOccurrence
    public let document: ContentDocument
    public var sharedDefinitionContent: TaskDefinitionContent { .init(self) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.definition == rhs.definition && lhs.definition.title.utf8.elementsEqual(rhs.definition.title.utf8) &&
            lhs.occurrence == rhs.occurrence && lhs.document == rhs.document
    }

    public init(definition: TaskDefinition, occurrence: TaskOccurrence, document: ContentDocument) throws {
        guard (definition.kind == .oneTime) == (occurrence.recurrence == nil), occurrence.reference.task == definition.reference.object,
              document.owner == DocumentOwner(object: definition.reference.object, kind: .taskDescription) else {
            throw TaskAggregateError.invalidAggregate
        }
        self.definition = definition; self.occurrence = occurrence; self.document = document
    }
}

public enum TaskAggregateError: Error, Equatable, Sendable {
    case invalidAggregate, incompleteAggregate, invalidPageSize
}

public struct TaskAggregateEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let title: String
    public let expectedDefinition: ObjectRevision
    public let newDefinition: ObjectRevision
    public let documentContext: DocumentEditContext
    public let documentEdits: [DocumentEdit]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.title.utf8.elementsEqual(rhs.title.utf8) &&
            lhs.expectedDefinition == rhs.expectedDefinition && lhs.newDefinition == rhs.newDefinition &&
            lhs.documentContext == rhs.documentContext && lhs.documentEdits == rhs.documentEdits
    }

    public init(reference: OccurrenceRef, title: String, expectedDefinition: ObjectRevision,
                newDefinition: ObjectRevision, documentContext: DocumentEditContext, documentEdits: [DocumentEdit]) {
        self.reference = reference; self.title = title; self.expectedDefinition = expectedDefinition
        self.newDefinition = newDefinition; self.documentContext = documentContext; self.documentEdits = documentEdits
    }
}

public struct TaskAggregateStateEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let command: OccurrenceCommand
    public let context: OccurrenceEditContext
    public let fact: OccurrenceFactInput
    public let completionTarget: TaskCompletionTargetRevision?
    public let recurrenceTarget: TaskRecurrenceSelection?

    public init(reference: OccurrenceRef, command: OccurrenceCommand, context: OccurrenceEditContext,
                fact: OccurrenceFactInput, completionTarget: TaskCompletionTargetRevision? = nil,
                recurrenceTarget: TaskRecurrenceSelection? = nil) {
        self.reference = reference; self.command = command; self.context = context; self.fact = fact
        self.completionTarget = completionTarget
        self.recurrenceTarget = recurrenceTarget
    }
}

/// 与同一状态请求的执行身份和预期修订共同约束搜索所得目标。
public struct TaskCompletionTargetRevision: Equatable, Sendable {
    public let definition: ObjectRevision
    public let document: ContentRevision

    public init(definition: ObjectRevision, document: ContentRevision) {
        self.definition = definition; self.document = document
    }
}

public struct TaskAggregateTimingEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let patch: OccurrenceTimingPatch
    public let context: OccurrenceEditContext
    public let recurrenceTarget: TaskRecurrenceSelection?
    public let fixesRecurrence: Bool

    public init(reference: OccurrenceRef, patch: OccurrenceTimingPatch, context: OccurrenceEditContext,
                recurrenceTarget: TaskRecurrenceSelection? = nil, fixesRecurrence: Bool = false) {
        self.reference = reference; self.patch = patch; self.context = context
        self.recurrenceTarget = recurrenceTarget
        self.fixesRecurrence = fixesRecurrence
    }
}

public enum LocalTaskMutation: Equatable, Sendable {
    case create(TaskAggregateSnapshot)
    case edit(TaskAggregateEdit)
    case state(TaskAggregateStateEdit)
    case timing(TaskAggregateTimingEdit)
    case scheduleHistory(TaskScheduleHistoryEdit)
    case reminders(TaskRemindersEdit)
    case remindersHistory(TaskRemindersEdit)
    case stateHistory(TaskAggregateHistoryEdit)
    case descriptionHistory(TaskDescriptionHistoryEdit)
    case priority(TaskPriorityEdit)
    case priorityHistory(TaskPriorityEdit)
}

public struct TaskScheduleHistoryEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let context: OccurrenceEditContext
    public let schedule: OccurrenceSchedule

    package init(reference: OccurrenceRef, context: OccurrenceEditContext, schedule: OccurrenceSchedule) {
        self.reference = reference
        self.context = context
        self.schedule = schedule
    }
}

public struct TaskRemindersEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let context: OccurrenceEditContext
    public let reminders: [Instant]
    public let recurrenceTarget: TaskRecurrenceSelection?

    public init(reference: OccurrenceRef, context: OccurrenceEditContext, reminders: [Instant],
                recurrenceTarget: TaskRecurrenceSelection? = nil) {
        self.reference = reference
        self.context = context
        self.reminders = reminders
        self.recurrenceTarget = recurrenceTarget
    }
}

public struct TaskPriorityEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let expectedDefinition: ObjectRevision
    public let newDefinition: ObjectRevision
    public let priority: TaskPriority

    public init(reference: OccurrenceRef, expectedDefinition: ObjectRevision, newDefinition: ObjectRevision, priority: TaskPriority) {
        self.reference = reference; self.expectedDefinition = expectedDefinition; self.newDefinition = newDefinition; self.priority = priority
    }
}

public struct TaskAggregateHistoryEdit: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let context: OccurrenceEditContext
    public let restoration: OccurrenceHistoryRestoration
    public let time: Instant

    package init(reference: OccurrenceRef, context: OccurrenceEditContext, restoration: OccurrenceHistoryRestoration, time: Instant) {
        self.reference = reference; self.context = context; self.restoration = restoration; self.time = time
    }
}

public struct LocalTaskRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: LocalTaskMutation
    public let lifecycleRevision: ObjectRevision?
    public var frozenLifecycleRevision: ObjectRevision? { mutation.recurrenceSelection?.lifecycleRevision ?? lifecycleRevision }

    public init(reference: CommitRequestRef, mutation: LocalTaskMutation, lifecycleRevision: ObjectRevision? = nil) {
        self.reference = reference; self.mutation = mutation
        self.lifecycleRevision = lifecycleRevision
    }
}

public struct TaskAggregatePage: Equatable, Sendable {
    public let items: [TaskAggregateSnapshot]
    public let next: OccurrenceRef?

    public init(items: [TaskAggregateSnapshot], next: OccurrenceRef?) { self.items = items; self.next = next }
}

/// 仅合成临时库的本地原子组；不承担生产访问、安全、同步或外部效果。
public protocol TaskAggregatePersistencePort: Sendable {
    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot?
    /// 同一读取事务内完成同库目标唯一性判断与聚合组装，不依赖已加载的界面页。
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot
    /// 每页是独立一致读取；期间发生增删时须重新读取，不承诺跨页冻结。
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage
    /// 按指定民事日与时区匹配已有一次性执行的计划，返回全域筛选后的页。
    func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor?) throws -> TaskPlanDayPage
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot>
    /// nil 明确表示本次读取未找到结果；读取失败必须抛错，不能伪装成未提交。
    func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>?
}

extension TaskAggregatePersistencePort {
    public func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor?) throws -> TaskPlanDayPage {
        throw TaskPlanDayQueryError.unavailable
    }
}
