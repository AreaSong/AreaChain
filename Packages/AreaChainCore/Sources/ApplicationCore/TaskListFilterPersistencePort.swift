import CoreContracts
import Domain

/// 一页的过滤依据可用于同一读版本的行操作；重新关联即使恢复相同内容也推进读版本。
public struct TaskListFilterEvidence: Equatable, Sendable {
    public let library: LibraryID
    public let filter: TaskListFilter
    package let stamp: ListReadStamp

    package init(library: LibraryID, filter: TaskListFilter, stamp: ListReadStamp) {
        self.library = library; self.filter = filter; self.stamp = stamp
    }
}

public struct TaskListFilterSelection: Equatable, Sendable {
    public let reference: OccurrenceRef
    public let evidence: TaskListFilterEvidence

    public init(reference: OccurrenceRef, evidence: TaskListFilterEvidence) {
        self.reference = reference; self.evidence = evidence
    }
}

public struct FilteredTaskListQuery: Equatable, Sendable {
    public let filter: TaskListFilter
    public let day: OccurrencePlanDay?

    public init(filter: TaskListFilter, day: OccurrencePlanDay? = nil) {
        self.filter = filter; self.day = day
    }
}

public struct FilteredTaskListCursor: Equatable, Sendable {
    public let query: FilteredTaskListQuery
    public let position: OccurrenceRef
    package let limit: Int
    package let stamp: ListReadStamp

    package init(query: FilteredTaskListQuery, position: OccurrenceRef, limit: Int, stamp: ListReadStamp) {
        self.query = query; self.position = position; self.limit = limit; self.stamp = stamp
    }
}

public struct FilteredTaskListPage: Equatable, Sendable {
    public let items: [TaskAggregateSnapshot]
    public let next: FilteredTaskListCursor?
    public let evidence: TaskListFilterEvidence

    package init(items: [TaskAggregateSnapshot], next: FilteredTaskListCursor?, evidence: TaskListFilterEvidence) {
        self.items = items; self.next = next; self.evidence = evidence
    }
}

public protocol TaskListFilterPersistencePort: Sendable {
    func listFilteredTasks(_ query: FilteredTaskListQuery, limit: Int, after: FilteredTaskListCursor?,
                           cancellation: ContentSearchCancellation) throws -> FilteredTaskListPage
    func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, limit: Int, after: TaskPlanRangeCursor?,
                       cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage
    func listTaskAttention(_ query: TaskAttentionQuery, filter: TaskListFilter, limit: Int, after: TaskAttentionCursor?,
                           cancellation: ContentSearchCancellation) throws -> TaskAttentionPage
    func verifyTaskListFilter(_ evidence: TaskListFilterEvidence) throws
}

public protocol TaskListFilteredCommitPort: Sendable {
    func commit(_ request: LocalTaskRequest, requiring selection: TaskListFilterSelection) throws -> CommitOutcome<TaskAggregateSnapshot>
}

/// 重复事项从已过滤的执行修改共有优先级，派生执行不因此生成。
public protocol TaskDefinitionFilteredPriorityPort: Sendable {
    func commitTaskDefinitionPriority(_ request: TaskDefinitionRequest, requiring selection: TaskListFilterSelection,
                                      derived: TaskRecurrenceSelection?) throws -> CommitOutcome<TaskDefinitionContent>
}
