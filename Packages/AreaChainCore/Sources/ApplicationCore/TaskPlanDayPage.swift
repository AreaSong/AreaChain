import CoreContracts
import Domain

public enum TaskPlanDayQueryError: Error, Equatable, Sendable {
    case unavailable, cursorMismatch, staleCursor
}

/// 仅沿相同计划日、时区解释及存储连接分页。
public struct TaskPlanDayListCursor: Equatable, Sendable {
    public let query: OccurrencePlanDay
    public let position: OccurrenceRef
    package let stamp: ListReadStamp

    package init(query: OccurrencePlanDay, position: OccurrenceRef, stamp: ListReadStamp) {
        self.query = query; self.position = position; self.stamp = stamp
    }
}

public struct TaskPlanDayPage: Equatable, Sendable {
    public let items: [TaskAggregateSnapshot]
    public let next: TaskPlanDayListCursor?

    public init(items: [TaskAggregateSnapshot], next: TaskPlanDayListCursor?) { self.items = items; self.next = next }
}
