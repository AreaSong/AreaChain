import CoreContracts
import Domain

public enum TaskPlanRangeOrder: String, CaseIterable, Sendable {
    case stable
    case priority
}

public protocol TaskOrderedPlanReadingPort: Sendable {
    func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, order: TaskPlanRangeOrder, limit: Int,
                       after: TaskPlanRangeCursor?, cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage
}

package struct TaskPlanCandidate: Equatable, Sendable {
    package enum Source: Equatable, Sendable {
        case recorded
        case derived(TaskRecurrenceSelection)
    }

    package struct Key: Comparable, Sendable {
        package let reference: OccurrenceRef
        package let priority: TaskPriority
        package let unresolved: Bool

        package init(reference: OccurrenceRef, priority: TaskPriority, unresolved: Bool) {
            self.reference = reference; self.priority = priority; self.unresolved = unresolved
        }

        package static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.unresolved != rhs.unresolved { return !lhs.unresolved }
            if lhs.priority != rhs.priority { return lhs.priority.rawValue < rhs.priority.rawValue }
            let left = lhs.reference, right = rhs.reference
            return (left.task.library.rawValue.uuidString, left.task.object.rawValue.uuidString, left.occurrence.rawValue.uuidString)
                < (right.task.library.rawValue.uuidString, right.task.object.rawValue.uuidString, right.occurrence.rawValue.uuidString)
        }
    }

    package let key: Key
    package let source: Source

    package init(key: Key, source: Source) { self.key = key; self.source = source }
}

package struct TaskPlanPriorityScan: Equatable, Sendable {
    package var after: TaskPlanCandidate.Key?
    package var candidates: [TaskPlanCandidate] = []

    package init(after: TaskPlanCandidate.Key? = nil) { self.after = after }
}
