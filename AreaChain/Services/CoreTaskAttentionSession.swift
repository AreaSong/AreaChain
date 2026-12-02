import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreTaskAttentionSession {
    struct Scope: Equatable {
        var lane: TaskAttentionLane = .planPassed
        var upcomingDays = 7
    }

    let location: CorePlanReadLocation
    private(set) var scope = Scope()
    private(set) var query: TaskAttentionQuery?
    private(set) var rows: [TaskAttentionRow] = []
    private(set) var next: TaskAttentionCursor?
    private(set) var nextChange: Instant?
    private(set) var filterEvidence: TaskListFilterEvidence?
    private var readFilter = TaskListFilter()
    private(set) var messageKey: String?
    private(set) var occurrence: OccurrenceRef?
    private(set) var generation = UUID()
    var returnedFrom: CoreAttentionReturn?
    @ObservationIgnored weak var workspace: CoreWorkspaceSession?
    private var reading = UUID()
    @ObservationIgnored private var readingTab: UUID?
    @ObservationIgnored private var cancellation: ContentSearchCancellation?
    private var hasPage = false

    init(location: CorePlanReadLocation = .tab(.pending)) { self.location = location }

    var isCurrentPage: Bool { workspace?.showsPlanLocation(location) == true }
    var source: CorePlanBrowseSource? { workspace?.planBrowseSource(location, generation: generation) }
    var work: Task<Void, Never>? { workspace?.tasks.planReads.work(for: location) }
    var isReading: Bool {
        workspace?.tasks.planReads.contains(reading) == true && readingTab == workspace?.navigation.tabGeneration
    }
    var complete: Bool { hasPage && next == nil && !isReading && messageKey == nil && currentEnvironment }
    var canExtend: Bool { next != nil && !isReading && messageKey == nil && currentEnvironment }
    var currentEnvironment: Bool { query.map { isCurrent($0, through: nextChange) } == true }

    func stopReading(from tab: UUID? = nil) {
        guard tab == nil || readingTab == tab else { return }
        cancellation?.cancel(); cancellation = nil
        workspace?.tasks.planReads.removePending(for: location)
        reading = UUID()
        readingTab = nil
    }

    func invalidate() {
        stopReading()
        rows = []; next = nil; nextChange = nil; hasPage = false; messageKey = nil; filterEvidence = nil
        generation = UUID()
    }

    func item(_ reference: OccurrenceRef) -> TaskRecurrencePlanItem? {
        guard isCurrentPage, currentEnvironment, messageKey == nil, let row = rows.first(where: { $0.item.reference == reference }),
              let query, let now = currentInstant, let current = try? query.observing(at: now), matches(row, in: current) else { return nil }
        return row.item
    }

    func explicitItem(_ word: CommandWord, library: LibraryID) throws -> TaskRecurrencePlanItem? {
        guard workspace?.navigation.selectedTab == location.tab else { return nil }
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current, .selected:
            guard let item = occurrence.flatMap(item) else { throw CoreTaskFailure.invalidInput }
            return item
        case .lookup(.occurrence(let ref)): return item(ref)
        default: return nil
        }
    }

    func select(_ newValue: OccurrenceRef?) {
        if let newValue, item(newValue) == nil { return }
        if occurrence != newValue { generation = UUID(); occurrence = newValue }
    }

    func read(_ desired: Scope, extending: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard let workspace, isCurrentPage, workspace.tasks.documentEditingAvailable,
              let port = workspace.tasks.port as? any TaskAttentionPersistencePort else { throw CoreTaskFailure.invalidInput }
        let requested: TaskAttentionQuery, after: TaskAttentionCursor?
        let filter = workspace.tasks.taskFilters.value(for: location.tab)
        if extending {
            guard desired == scope, readFilter == filter, canExtend, let query, let next else { throw TaskPlanDayQueryError.staleCursor }
            requested = query; after = next
        } else {
            requested = try makeQuery(desired); after = nil
            if desired != scope || query.map({ $0.zone != requested.zone || $0.today != requested.today }) == true {
                occurrence = nil
            }
            invalidate()
            scope = desired; query = requested
        }
        let job = UUID(), cancel = ContentSearchCancellation(), source = workspace.planBrowseSource(location, generation: generation)
        let storeScope = workspace.library
        reading = job; readingTab = source.tab; cancellation = cancel; readFilter = filter
        workspace.tasks.planReads.submit(location: location, job: job, accepts: { [weak self] in
            self?.accepts(job: job, source: source, query: requested) == true
        }) { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    if filter.isActive {
                        guard let capable = port as? any TaskListFilterPersistencePort else { throw TaskPersistenceError.unavailable }
                        return try capable.listTaskAttention(requested, filter: filter, limit: 50, after: after, cancellation: cancel)
                    }
                    return try port.listTaskAttention(requested, limit: 50, after: after, cancellation: cancel)
                }
            }.value
            self?.publish(result, intent: .init(job: job, source: source, query: requested, filter: filter, command: command),
                after: after, library: storeScope)
        }
    }

    private struct ReadIntent {
        let job: UUID
        let source: CorePlanBrowseSource
        let query: TaskAttentionQuery
        let filter: TaskListFilter
        let command: CoreCommandSubmission?
    }

    private func publish(_ result: Result<TaskAttentionPage, Error>, intent: ReadIntent, after: TaskAttentionCursor?, library: LibraryID) {
        guard accepts(job: intent.job, source: intent.source, query: intent.query), let workspace else { return }
        if location.preview == nil, let command = intent.command, !workspace.tasks.commandBuffer.matches(command) {
            // 刷新同一仍显示的查询，无需替已过期的命令确认输入。
            if after == nil { try? read(scope) }
            return
        }
        do {
            let page = try result.get()
            let existing = Set(rows.map { $0.item.reference }), references = page.rows.map { $0.item.reference }
            guard let now = currentInstant else { throw CoreTaskFailure.invalidInput }
            let current = try intent.query.observing(at: now)
            if let change = page.nextChange { nextChange = min(nextChange ?? change, change) }
            guard (page.filterEvidence?.filter ?? .init()) == intent.filter,
                  page.filterEvidence.map({ $0.library == library }) != false,
                  after == nil || page.filterEvidence == filterEvidence,
                  page.rows.count <= 50, Set(references).count == references.count,
                  page.rows.allSatisfy({ CoreTaskPlanRangeRead.validScope($0.item, library: library) && !existing.contains($0.item.reference) }),
                  page.next.map({ $0.query == intent.query && $0.filter == intent.filter && $0 != after }) != false,
                  nextChange.map({ now < $0 }) != false,
                  page.rows.allSatisfy({
                      $0.match == classification($0.item, in: intent.query) && matches($0, in: current)
                  }) else { throw TaskPlanDayQueryError.staleCursor }
            rows += page.rows; next = page.next; hasPage = true; filterEvidence = page.filterEvidence
            if next == nil, occurrence.flatMap(item) == nil { occurrence = nil }
            if let command = intent.command { workspace.tasks.commandBuffer.acknowledge(command) }
        } catch TaskRecurrenceValidation.invalidClock {
            messageKey = "core.calendar.unavailableTiming"
        } catch ContentSearchError.unavailableTag {
            messageKey = "core.task.filter.unavailable"
        } catch TaskPlanDayQueryError.staleCursor, TaskPlanDayQueryError.cursorMismatch {
            messageKey = "core.task.list.refreshNeeded"
        } catch {
            messageKey = "core.pending.readFailed"
        }
    }

    private func accepts(job: UUID, source: CorePlanBrowseSource, query: TaskAttentionQuery) -> Bool {
        guard reading == job, let workspace, isCurrentPage, workspace.tasks.documentEditingAvailable, isCurrent(query, through: nextChange),
              self.query == query, readFilter == workspace.tasks.taskFilters.value(for: location.tab) else { return false }
        let active = workspace.planBrowseSource(location, generation: generation)
        // 选择代次保护行操作。清除选择不会废弃同一页面和端口的读取。
        guard source.tab == active.tab, source.port == active.port else { return false }
        return true
    }

    func makeQuery(_ context: Scope) throws -> TaskAttentionQuery {
        guard let clock = workspace?.tasks.today else { throw CoreTaskFailure.invalidInput }
        return try .init(lane: context.lane, observedAt: .init(clock.clock()), zone: .init(clock.displayZone().identifier),
            upcomingDays: context.upcomingDays)
    }

    private var currentInstant: Instant? {
        guard let clock = workspace?.tasks.today else { return nil }
        return try? .init(clock.clock())
    }

    func isCurrent(_ observation: TaskAttentionQuery, through change: Instant?) -> Bool {
        guard let day = try? workspace?.tasks.today.currentDay(), let now = currentInstant else { return false }
        return day.zone == observation.zone && day.day == observation.today && now >= observation.observedAt &&
            change.map { now < $0 } != false
    }

    private func matches(_ row: TaskAttentionRow, in current: TaskAttentionQuery) -> Bool {
        guard let actual = classification(row.item, in: current) else { return false }
        return actual.plan == row.match.plan && actual.deadline == row.match.deadline
    }

    private func classification(_ item: TaskRecurrencePlanItem, in current: TaskAttentionQuery) -> TaskAttentionMatch? {
        let schedule: OccurrenceSchedule
        switch item {
        case .recorded(let item): schedule = item.occurrence.timing.schedule
        case .derived(_, let selection): schedule = .init(plan: selection.slot.plan, deadline: nil)
        }
        return try? current.match(schedule, state: item.planBrowseState)
    }
}
