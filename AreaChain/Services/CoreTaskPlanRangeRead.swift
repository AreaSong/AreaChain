import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreTaskPlanRange: Sendable {
    let query: OccurrencePlanRange
    var items: [TaskRecurrencePlanItem]
    var unresolved: [TaskRecurrencePlanItem]
    var next: TaskPlanRangeCursor?
    var filterEvidence: TaskListFilterEvidence? = nil
    var order = TaskPlanRangeOrder.stable
    var filter: TaskListFilter { filterEvidence?.filter ?? .init() }

    var rows: [TaskRecurrencePlanItem] { items + unresolved }
    func item(_ reference: OccurrenceRef) -> TaskRecurrencePlanItem? { rows.first { $0.reference == reference } }
    func selection(_ reference: OccurrenceRef) -> TaskRecurrenceSelection? {
        if case .derived(_, let selection) = item(reference) { return selection }
        return nil
    }
}

struct CorePlanBrowseReturn: Equatable {
    let id = UUID()
    let origin: WorkspaceTab
    let context: CorePlanBrowseSession.Context
    let occurrence: OccurrenceRef
    let filter: TaskListFilter
    let order: TaskPlanRangeOrder
    let port: UUID
    let tab: UUID
    let editor: UUID
    let draft: UUID
}

enum CoreTaskPlanRangeRead {
    static func read(_ query: OccurrencePlanRange, library: LibraryID, port: any TaskRecurrencePersistencePort,
                     continuing previous: CoreTaskPlanRange? = nil, filter: TaskListFilter = .init(),
                     order: TaskPlanRangeOrder = .stable, cancellation: ContentSearchCancellation = .init()) throws -> CoreTaskPlanRange {
        let limit = 100, after = previous?.next
        let page: TaskPlanRangePage
        if order == .priority {
            guard let capable = port as? any TaskOrderedPlanReadingPort else { throw TaskPersistenceError.unavailable }
            page = try capable.listTaskPlans(in: query, filter: filter, order: order, limit: limit, after: after, cancellation: cancellation)
        } else if filter.isActive {
            guard let capable = port as? any TaskListFilterPersistencePort else { throw TaskPersistenceError.unavailable }
            page = try capable.listTaskPlans(in: query, filter: filter, limit: limit, after: after, cancellation: cancellation)
        } else {
            page = try port.listTaskPlans(in: query, limit: limit, after: after)
        }
        let rows = page.items + page.unresolved
        let seen = Set(previous?.rows.map(\.reference) ?? [])
        guard (page.filterEvidence?.filter ?? .init()) == filter, page.filterEvidence.map({ $0.library == library }) != false,
              previous.map({ $0.filterEvidence == page.filterEvidence && $0.order == order }) != false,
              rows.count <= limit, rows.allSatisfy({ validScope($0, library: library) && !seen.contains($0.reference) }),
              Set(rows.map(\.reference)).count == rows.count,
              page.items.allSatisfy({ query.contains($0.plan) }), page.unresolved.allSatisfy({ query.includesUnresolved($0.plan) }),
              page.next.map({ $0.query == query && $0.filter == filter && $0.order == order && $0 != after }) != false else {
            throw TaskPlanDayQueryError.cursorMismatch
        }
        return .init(query: query, items: (previous?.items ?? []) + page.items,
            unresolved: (previous?.unresolved ?? []) + page.unresolved, next: page.next, filterEvidence: page.filterEvidence, order: order)
    }

    static func validScope(_ row: TaskRecurrencePlanItem, library: LibraryID) -> Bool {
        guard row.reference.task.library == library else { return false }
        switch row {
        case .recorded(let value): return !value.definition.isRecycled && value.definition.reference.object == row.reference.task
        case .derived(let definition, let selection):
            return !definition.isRecycled && definition.reference.object == row.reference.task && definition.kind == .repeating &&
                definition.lifecycle?.revision == selection.lifecycleRevision
        }
    }
}
