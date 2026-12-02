import CoreContracts
import Domain

public struct TaskAttentionRow: Equatable, Sendable {
    public let item: TaskRecurrencePlanItem
    public let match: TaskAttentionMatch

    package init(item: TaskRecurrencePlanItem, match: TaskAttentionMatch) {
        self.item = item; self.match = match
    }
}

public struct TaskAttentionCursor: Equatable, Sendable {
    package struct Key: Equatable, Sendable {
        package let match: TaskAttentionMatch
        package let reference: OccurrenceRef

        package init(match: TaskAttentionMatch, reference: OccurrenceRef) {
            self.match = match; self.reference = reference
        }

        package func precedes(_ other: Self, lane: TaskAttentionLane) -> Bool {
            if match.sortInstant != other.match.sortInstant {
                return lane == .upcoming ? match.sortInstant < other.match.sortInstant : match.sortInstant > other.match.sortInstant
            }
            if match.orderDay != other.match.orderDay {
                return lane == .upcoming ? match.orderDay < other.match.orderDay : match.orderDay > other.match.orderDay
            }
            if match.orderInstant != other.match.orderInstant {
                let earlier: Bool
                if let left = match.orderInstant, let right = other.match.orderInstant { earlier = left < right }
                else { earlier = match.orderInstant == nil }
                return lane == .upcoming ? earlier : !earlier
            }
            return (reference.task.object.rawValue.uuidString, reference.occurrence.rawValue.uuidString)
                < (other.reference.task.object.rawValue.uuidString, other.reference.occurrence.rawValue.uuidString)
        }
    }

    package enum Source: Equatable, Sendable {
        case recorded
        case derived(TaskDefinition, TaskRecurrenceSelection)
    }

    package struct Candidate: Equatable, Sendable {
        package let key: Key
        package let source: Source

        package init(key: Key, source: Source) {
            self.key = key; self.source = source
        }
    }

    public let query: TaskAttentionQuery
    public let filter: TaskListFilter
    package let stamp: ListReadStamp
    package let limit: Int
    package var band: CivilDateInterval
    package var position: TaskPlanRangeCursor.Position?
    package var afterKey: Key?
    package var candidates: [Candidate]
    package var earlier: CivilDate?

    package init(query: TaskAttentionQuery, stamp: ListReadStamp, limit: Int, band: CivilDateInterval, filter: TaskListFilter = .init()) {
        self.query = query; self.filter = filter; self.stamp = stamp; self.limit = limit; self.band = band
        position = .recorded(after: nil); candidates = []
    }
}

public struct TaskAttentionPage: Equatable, Sendable {
    public let rows: [TaskAttentionRow]
    public let next: TaskAttentionCursor?
    public let nextChange: Instant?
    public let filterEvidence: TaskListFilterEvidence?

    package init(rows: [TaskAttentionRow], next: TaskAttentionCursor?, nextChange: Instant?, filterEvidence: TaskListFilterEvidence? = nil) {
        self.rows = rows; self.next = next; self.nextChange = nextChange; self.filterEvidence = filterEvidence
    }
}

public protocol TaskAttentionPersistencePort: Sendable {
    func listTaskAttention(_ query: TaskAttentionQuery, limit: Int, after: TaskAttentionCursor?,
                           cancellation: ContentSearchCancellation) throws -> TaskAttentionPage
}
