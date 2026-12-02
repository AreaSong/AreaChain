import CoreContracts
import Domain

public struct TaskMixedListQuery: Equatable, Sendable {
    public enum Order: Equatable, Sendable { case objectReference }

    public let filter: TaskListFilter
    public let order: Order

    public init(filter: TaskListFilter = .init(), order: Order = .objectReference) {
        self.filter = filter; self.order = order
    }
}

public enum TaskMixedListItem: Equatable, Sendable {
    case oneTime(TaskAggregateSnapshot)
    case repeating(TaskDefinitionPage.Candidate, availability: TaskDefinition.Availability)

    public var definition: TaskDefinition {
        switch self {
        case .oneTime(let snapshot): snapshot.definition
        case .repeating(let candidate, _): candidate.definition
        }
    }

    public var object: ObjectRef { definition.reference.object }

    public var recurrenceAvailability: TaskDefinition.Availability? {
        if case .repeating(_, let availability) = self { return availability }
        return nil
    }

    public var repeatingCandidate: TaskDefinitionPage.Candidate? {
        if case .repeating(let candidate, _) = self { return candidate }
        return nil
    }
}

public struct TaskMixedListCursor: Equatable, Sendable {
    public let query: TaskMixedListQuery
    public let position: ObjectRef
    package let limit: Int
    package let stamp: ListReadStamp

    package init(query: TaskMixedListQuery, position: ObjectRef, limit: Int, stamp: ListReadStamp) {
        self.query = query; self.position = position; self.limit = limit; self.stamp = stamp
    }
}

public struct TaskMixedListPage: Equatable, Sendable {
    public let items: [TaskMixedListItem]
    public let next: TaskMixedListCursor?
    public let evidence: TaskListFilterEvidence

    package init(items: [TaskMixedListItem], next: TaskMixedListCursor?, evidence: TaskListFilterEvidence) {
        self.items = items; self.next = next; self.evidence = evidence
    }
}

/// 普通活动列表按对象读取。提醒筛选只适用于一次性事项的执行，重复定义仅在提醒未筛选时列出。
public protocol TaskMixedListPersistencePort: TaskListFilterPersistencePort {
    func listTaskCatalog(_ query: TaskMixedListQuery, limit: Int, after: TaskMixedListCursor?,
                         cancellation: ContentSearchCancellation) throws -> TaskMixedListPage
}
