import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTaskFilters {
    struct List {
        let query: FilteredTaskListQuery
        var items: [TaskAggregateSnapshot]
        let next: FilteredTaskListCursor?
        let evidence: TaskListFilterEvidence
    }

    private var values: [WorkspaceTab: TaskListFilter] = [:]
    private var tagNames: [WorkspaceTab: String] = [:]
    private(set) var generation = UUID()
    private(set) var list: List?
    var pendingSelection: TaskListFilterSelection?

    func value(for tab: WorkspaceTab) -> TaskListFilter { values[tab] ?? .init() }

    func selectedTagName(for tab: WorkspaceTab) -> String? { tagNames[tab] }

    func update(_ filter: TaskListFilter, tagName: String?, for tab: WorkspaceTab) {
        values[tab] = filter
        tagNames[tab] = tagName
        generation = UUID()
        if tab == .allItems { list = nil }
    }

    func readList(day: OccurrencePlanDay?, library: LibraryID, port: any TaskAggregatePersistencePort,
                  extending: Bool = false) throws {
        let query = FilteredTaskListQuery(filter: value(for: .allItems), day: day)
        guard let reader = port as? any TaskListFilterPersistencePort, query.filter.isActive else {
            throw TaskPersistenceError.unavailable
        }
        let previous = extending ? list : nil
        if extending {
            guard previous?.query == query, previous?.next != nil else { throw TaskPlanDayQueryError.staleCursor }
        } else { list = nil }
        let page = try reader.listFilteredTasks(query, limit: 100, after: previous?.next, cancellation: .init())
        let seen = Set(previous?.items.map(\.occurrence.reference) ?? [])
        let references = page.items.map(\.occurrence.reference)
        guard page.evidence.library == library, page.evidence.filter == query.filter,
              previous.map({ $0.evidence == page.evidence }) != false, references.count <= 100,
              Set(references).count == references.count, references.allSatisfy({ $0.task.library == library && !seen.contains($0) }),
              page.items.allSatisfy({ $0.definition.kind == .oneTime && query.day?.contains($0.occurrence.timing.plan) != false }),
              page.next.map({ $0.query == query && $0.position.task.library == library && $0 != previous?.next }) != false else {
            throw TaskPlanDayQueryError.cursorMismatch
        }
        list = .init(query: query, items: (previous?.items ?? []) + page.items, next: page.next, evidence: page.evidence)
    }

    func invalidateList() { list = nil }
}

extension CoreTaskSession {
    var listItems: [TaskAggregateSnapshot] {
        if usesTaskCatalog {
            return taskCatalog.items.compactMap { if case .oneTime(let item) = $0 { item } else { nil } }
        }
        return listIsFiltered ? taskFilters.list?.items ?? [] : planDayList?.items ?? items
    }

    var listHasMore: Bool {
        if usesTaskCatalog { return taskCatalog.messageKey == nil && taskCatalog.next != nil }
        return listIsFiltered ? taskFilters.list?.next != nil : planDayList.map { $0.next != nil } ?? (next != nil)
    }

    var visibleItems: [TaskAggregateSnapshot] {
        guard !query.isEmpty else { return listItems }
        return listItems.filter { $0.definition.title.localizedStandardContains(query) }
    }

    var taskFiltersAvailable: Bool {
        port is any TaskListFilterPersistencePort && port is any TaskListFilteredCommitPort
    }

    var listIsFiltered: Bool { taskFilters.value(for: .allItems).isActive }

    func readFilteredList(day: OccurrencePlanDay?, extending: Bool = false) throws {
        do { try taskFilters.readList(day: day, library: library, port: port, extending: extending) }
        catch { taskFilters.invalidateList(); throw error }
    }

    func commitPending(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        guard let selection = taskFilters.pendingSelection else { return try port.commit(request) }
        guard let capable = port as? any TaskListFilteredCommitPort else { throw TaskPersistenceError.unavailable }
        return try capable.commit(request, requiring: selection)
    }

    func captureTaskListSelection(_ reference: OccurrenceRef, from location: CorePlanReadLocation) throws -> TaskListFilterSelection? {
        try captureTaskListSelection(reference, evidence: taskFilterEvidence(from: location), filter: taskFilters.value(for: location.tab))
    }

    func taskFilterEvidence(from location: CorePlanReadLocation) -> TaskListFilterEvidence? {
        switch location {
        case .tab(.today): today.range?.filterEvidence
        case .todayPreview(.yesterday): todayPreviews.yesterday.range?.filterEvidence
        case .todayPreview(.upcoming): todayPreviews.upcoming.filterEvidence
        case .tab(.pending): attention.filterEvidence
        case .tab(.calendar): calendar.range?.filterEvidence
        case .tab(.quadrant): quadrant.range?.filterEvidence
        case .tab(.gantt): gantt.range?.filterEvidence
        case .tab(.allItems): usesTaskCatalog ? taskCatalog.evidence : recurrence.range?.filterEvidence ?? taskFilters.list?.evidence
        default: nil
        }
    }

    func captureTaskListSelection(_ reference: OccurrenceRef, evidence: TaskListFilterEvidence?,
                                  filter: TaskListFilter) throws -> TaskListFilterSelection? {
        guard filter.isActive else { return nil }
        guard let capable = port as? any TaskListFilterPersistencePort,
              let evidence, evidence.filter == filter, evidence.library == library, reference.task.library == library else {
            throw TaskPlanDayQueryError.staleCursor
        }
        try capable.verifyTaskListFilter(evidence)
        return .init(reference: reference, evidence: evidence)
    }

    var commandPlanLocation: CorePlanReadLocation? {
        if let location = planCommandAttention?.location ?? activePlanBrowse?.location { return location }
        if listIsFiltered, calendar.navigation?.selectedTab == .allItems { return .tab(.allItems) }
        return nil
    }

    func qualifyFilterInput(_ input: inout CoreTaskActionInput, item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> Bool {
        do { input.filterSelection = try captureTaskListSelection(item, source: source); return true }
        catch CoreCalendarPresentationError.staleSource { return false }
        catch { reportFeedback("core.task.list.refreshNeeded"); return false }
    }

    func captureTaskListSelection(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) throws -> TaskListFilterSelection? {
        guard acceptsPlanItem(item, source: source) else { throw CoreCalendarPresentationError.staleSource }
        let qualification = Result { try captureTaskListSelection(item.reference, from: source.location) }
        guard acceptsPlanItem(item, source: source) else { throw CoreCalendarPresentationError.staleSource }
        return try qualification.get()
    }

}
