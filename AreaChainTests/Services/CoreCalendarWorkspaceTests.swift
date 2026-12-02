import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCalendarWorkspaceTests {
    @Test func confirmedCalendarFilterPublishesMatchingOverlapsWithoutClearingLaterInput() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let interval = " --plan-start 2026-03-08T22:00:00Z --plan-end 2026-03-09T02:00:00Z --plan-zone UTC"
        try #require(fixture.command("/task create Crosses --priority p1" + interval))
        try #require(fixture.command("/task create Excluded --priority p2" + interval))
        let port = BlockingCalendarPort(fixture.task.store)
        let tasks = CoreTaskSession(port: port, library: fixture.task.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.task.store,
            objects: fixture.task.store, search: fixture.task.store, navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try #require(submit("/calendar day 2026-03-08 --zone UTC", to: tasks))
        let lane = tasks.calendar
        await lane.work?.value
        let context = try #require(lane.context)
        #expect(lane.openCounts()["2026-03-08"] == 2 && lane.openCounts()["2026-03-09"] == 2)
        let oldSource = workspace.calendarSource
        let old = try #require(lane.rows.first { $0.definition.title == "Excluded" })
        let hold = CoreSearchBarrier(); defer { hold.release() }
        port.hold(hold)
        try #require(submit("/task filter --priority p1", to: tasks))
        try await hold.wait()
        #expect(tasks.commandDraft.isEmpty && lane.openCounts().isEmpty)
        tasks.commandDraft = "/record create Later"
        hold.release(); await lane.work?.value
        #expect(lane.context == context && lane.isComplete)
        #expect(lane.rows.map(\.definition.title) == ["Crosses"])
        #expect(lane.openCounts()["2026-03-08"] == 1 && lane.openCounts()["2026-03-09"] == 1)
        var oldAction = old.executionInput
        #expect(!tasks.qualifyFilterInput(&oldAction, item: old, source: oldSource))
        #expect(tasks.commandDraft == "/record create Later")

        try #require(submit("/quadrant day 2026-03-09 --zone UTC", to: tasks))
        try #require(submit("/task filter --priority p2", to: tasks))
        await tasks.quadrant.work?.value
        #expect(tasks.quadrant.rows.map(\.definition.title) == ["Excluded"])
        #expect(tasks.taskFilters.value(for: .calendar).priority == .p1)
        #expect(tasks.taskFilters.value(for: .quadrant).priority == .p2 && lane.context == context)
    }

    private func submit(_ source: String, to tasks: CoreTaskSession) -> Bool {
        tasks.commandDraft = source
        return tasks.submitCommand()
    }

    @Test func calendarKeepsRealCivilIntersectionsAndReturnsToTheOriginalDerivedExecution() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let overnight = "/task create Overnight --plan-start 2026-03-08T23:30:00Z --plan-end 2026-03-09T00:15:00Z --plan-zone UTC"
        try #require(f.command(overnight))
        try #require(f.command("/task create No-plan --deadline-at 2026-03-09T00:00:00Z"))
        let review = "/task create Review --repeat daily --repeat-from 2026-03-08 --repeat-zone America/New_York"
            + " --repeat-plan interval --repeat-clock 02:10 --repeat-end-clock 02:40"
        try #require(f.command(review))
        try #require(f.command("/task list --plan-from 2026-02-01 --plan-through 2026-02-07 --zone UTC"))
        let separate = try #require(f.workspace.tasks.recurrence.range)
        try #require(f.command("/calendar day 2026-03-09 --zone UTC"))
        let calendar = f.workspace.tasks.calendar
        await calendar.work?.value
        let expectedOvernight = try f.workspace.tasks.readTarget(.name("Overnight")).occurrence.timing.plan
        #expect(calendar.dayRows().scheduled.contains { $0.plan == expectedOvernight })
        #expect(calendar.dayRows().scheduled.count == 2)
        let oldDay = f.workspace.calendarSource
        try #require(f.command("/calendar day 2026-03-09 --zone America/New_York"))
        await calendar.work?.value
        #expect(calendar.dayRows().scheduled.count == 1 && calendar.dayRows().unresolved.isEmpty)
        #expect(!f.workspace.invokeCalendar(.today, input: .init(source: oldDay)))
        try #require(f.command("/calendar day 2026-03-08 --zone America/New_York"))
        await calendar.work?.value
        let slot = try #require(calendar.dayRows().unresolved.first)
        let source = f.workspace.calendarSource
        try #require(f.workspace.invokeCalendar(.open, input: .init(item: slot, source: source)))
        let opened = try #require(f.workspace.currentCalendarReturn)
        #expect(opened.occurrence == slot.reference && f.workspace.navigation.selectedTab == .allItems)
        #expect(try f.task.store.readTask(slot.reference) == nil)
        let draft = try #require(f.workspace.tasks.activeSharedDraft)
        draft.title = "Unsaved shared title"
        try #require(f.workspace.invokeCalendar(.back, input: .init(returnID: opened.id)))
        await calendar.work?.value
        #expect(calendar.occurrence == slot.reference && f.workspace.tasks.activeSharedDraft === draft && draft.isDirty)
        #expect(f.workspace.tasks.recurrence.range?.query == separate.query)
        #expect(!f.workspace.invokeCalendar(.back, input: .init(returnID: opened.id)))
        try #require(f.command("/task complete @current"))
        await Task.yield()
        await calendar.work?.value
        #expect(try f.task.store.readTask(slot.reference)?.occurrence.state == .completed)
        #expect(calendar.occurrence == slot.reference && draft.title == "Unsaved shared title")
    }

    @Test func explicitOccurrenceCommandKeepsItsTargetAndUsesTheExistingIntervalWrite() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        for title in ["Selected", "Explicit"] {
            let command = "/task create \(title) --plan-start 2026-08-07T09:00:00Z --plan-end 2026-08-07T10:00:00Z --plan-zone UTC"
            try #require(f.command(command))
        }
        let tasks = f.workspace.tasks, calendar = tasks.calendar
        let a = try tasks.readTarget(.name("Selected")), b = try tasks.readTarget(.name("Explicit"))
        try #require(f.command("/calendar day 2026-08-07 --zone UTC"))
        await calendar.work?.value
        f.workspace.tasks.commandDraft = "/record create Later"
        let old = f.workspace.calendarSource
        f.workspace.tasks.commandDraft = "/record create Later"
        f.workspace.tasks.reportFeedback("core.tasks.ready")
        #expect(!f.workspace.invokeCalendar(.select, input: .init(item: .recorded(b), source: old)))
        #expect(f.workspace.tasks.commandDraft == "/record create Later" && tasks.messageKey == "core.tasks.ready")
        try #require(f.workspace.invokeCalendar(.select, input: .init(item: .recorded(a), source: f.workspace.calendarSource)))
        let target = b.occurrence.reference
        let ref = "occ:\(target.task.library.rawValue)/\(target.task.object.rawValue)/\(target.occurrence.rawValue)"
        let timing = "--plan-start 2026-08-08T12:00:00Z --plan-end 2026-08-08T13:00:00Z --plan-zone UTC"
        try #require(f.command("/task schedule \(ref) " + timing))
        await Task.yield()
        await calendar.work?.value
        #expect(try f.task.store.readTask(a.occurrence.reference) == a)
        let moved = try tasks.readTarget(.occurrence(target))
        #expect(moved.occurrence.reference == target && moved.occurrence.timing.plan != b.occurrence.timing.plan)
        #expect(calendar.dayRows().scheduled.map(\.reference) == [a.occurrence.reference])
    }

    @Test(arguments: [false, true])
    func rapidNavigationKeepsOneActiveReadAndOneLatestIntent(sameMonth: Bool) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let port = BlockingCalendarPort(f.store)
        let tasks = CoreTaskSession(port: port, library: f.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let first = CoreSearchBarrier(); port.hold(first)
        defer { first.release() }
        try #require(submit("/calendar day 2026-03-08 --zone UTC", through: workspace))
        try await first.wait()
        let dates = sameMonth ? ["2026-03-09", "2026-03-10", "2026-03-11"] : ["2026-04-08", "2026-05-08", "2026-06-08"]
        for date in dates { try #require(submit("/calendar day \(date) --zone UTC", through: workspace)) }
        #expect(port.requested.map { $0.dates.start.month } == [3])
        first.release()
        await tasks.calendar.work?.value
        let expectedMonth = sameMonth ? 3 : 6
        #expect(port.requested.map { $0.dates.start.month } == [3, expectedMonth])
        #expect(tasks.calendar.range?.query.dates.start.month == expectedMonth && tasks.commandDraft.isEmpty)
        #expect(tasks.calendar.context?.day.day == (sameMonth ? 11 : 8))
        #expect(tasks.recurrence.range == nil)
    }

    @Test func changedConnectionCursorDoesNotPublishACompleteDayCount() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let other = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? other.close() }
        let fields = ["plan-start": "2026-08-07T09:00:00Z", "plan-end": "2026-08-07T10:00:00Z", "plan-zone": "UTC"]
        for index in 0..<101 {
            let values = fields.merging(["title": "Calendar \(index)"]) { _, added in added }
            let mutation = try CoreTaskRequests.mutation(.create, fields: values, item: nil, library: f.task.library)
            guard case .committed = try f.task.store.commit(.init(reference: f.task.request(), mutation: mutation)) else {
                Issue.record("Expected a stored task"); return
            }
        }
        let calendar = f.workspace.tasks.calendar
        try #require(f.command("/calendar day 2026-08-07 --zone UTC"))
        await calendar.work?.value
        #expect(calendar.canExtend && calendar.openCounts().isEmpty && calendar.dayRows().scheduled.count == 100)
        let mutation = try CoreTaskRequests.mutation(.create, fields: fields.merging(["title": "Later"]) { _, added in added },
            item: nil, library: f.task.library)
        guard case .committed = try other.commit(.init(reference: f.task.request(), mutation: mutation)) else {
            Issue.record("Expected another task"); return
        }
        try #require(f.command("/calendar more"))
        await calendar.work?.value
        #expect(calendar.messageKey == "core.task.list.refreshNeeded" && calendar.openCounts().isEmpty && !calendar.isComplete)
        #expect(f.workspace.tasks.commandDraft == "/calendar more")
        try #require(f.command("/calendar refresh"))
        await calendar.work?.value
        try #require(f.command("/calendar more"))
        await calendar.work?.value
        #expect(calendar.isComplete && calendar.openCounts()["2026-08-07"] == 102)
    }

    @Test func unresolvedNoStartAfterLifecycleChangeIsAnExplicitReadFailure() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rule = "/task create Review --repeat daily --repeat-from 2009-06-19 --repeat-zone Asia/Dhaka --repeat-plan interval"
            + " --repeat-clock 23:30 --repeat-end-clock 00:30 --repeat-end-day-offset 1"
        try #require(f.command(rule))
        let calendar = f.workspace.tasks.calendar
        try #require(f.command("/calendar day 2009-06-19 --zone Asia/Dhaka"))
        await calendar.work?.value
        let row = try #require(calendar.dayRows().unresolved.first)
        guard case .unresolved(let pending) = row.plan else { Issue.record("Expected unresolved plan"); return }
        #expect(pending.problem == .noStartOnOriginalDay)
        let original = try f.task.store.readTaskDefinitionContent(.definition(row.reference.task)).definition
        let retired = TaskLifecycleRequest(reference: f.task.request(), expected: original.reference, revision: .fresh(),
            recycled: true, effectiveAt: try Instant(Date()))
        guard case .committed(let recycled) = try f.task.store.commitTaskLifecycle(retired) else {
            Issue.record("Expected recycling"); return
        }
        let restored = TaskLifecycleRequest(reference: f.task.request(), expected: recycled.output.definition.reference, revision: .fresh(),
            recycled: false, effectiveAt: try Instant(Date()))
        guard case .committed = try f.task.store.commitTaskLifecycle(restored) else { Issue.record("Expected restoration"); return }
        try #require(f.command("/calendar refresh"))
        await calendar.work?.value
        #expect(calendar.messageKey == "core.calendar.unavailableTiming" && !calendar.isComplete && calendar.openCounts().isEmpty)
    }

    @Test func derivedDetailsCheckTheOriginalSlotAgainAfterTheLastDefinitionRead() async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let other = try TemporaryTaskStore(temporaryRoot: f.root, scope: .init(library: f.library))
        defer { try? other.close() }
        let port = BlockingCalendarPort(f.store), tasks = CoreTaskSession(port: port, library: f.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try #require(submit("/task create Review --repeat daily --repeat-from 2026-03-08 --repeat-zone UTC --repeat-plan all-day",
            through: workspace))
        try #require(submit("/calendar day 2026-03-09 --zone UTC", through: workspace))
        await tasks.calendar.work?.value
        let item = try #require(tasks.calendar.dayRows().scheduled.first)
        let original = try other.readRecurringTask(.definition(item.reference.task))
        let change = try CoreTaskRecurrenceInput.change(.pauseRepeat, head: original, fields: ["from-slot": "2026-03-09"])
        port.afterDefinitionRead(2) {
            guard case .committed = try other.changeRecurringTask(change) else { throw CoreSearchFixtureError.unexpectedOutcome }
        }
        let current = workspace.calendarSource
        #expect(!workspace.invokeCalendar(.open, input: .init(item: item, source: current)))
        #expect(try other.readRecurringTask(.definition(item.reference.task)).commit != original.commit)
        #expect(workspace.navigation.selectedTab == .calendar && tasks.activeSharedDraft == nil)
        #expect(try other.readTask(item.reference) == nil)
    }

    private func submit(_ command: String, through workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = command
        return workspace.tasks.submitCommand()
    }
}

@MainActor final class CoreCalendarFixture {
    let task: CoreTaskSessionFixture
    let workspace: CoreWorkspaceSession

    init() throws {
        let task = try CoreTaskSessionFixture()
        self.task = task
        workspace = try CoreWorkspaceAssembly(tasks: CoreTaskSession(port: task.store, library: task.library),
            recordPort: task.store, objects: task.store, search: task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
    }
    func command(_ value: String) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.tasks.submitCommand()
    }
    func close() { task.close() }
}

final class BlockingCalendarPort: TaskAggregatePersistencePort, TaskRecurrencePersistencePort,
    TaskDefinitionContentPort, TaskAttentionPersistencePort, TaskMixedListPersistencePort, TaskListFilteredCommitPort,
    TaskDefinitionFilteredPriorityPort, TaskOrderedPlanReadingPort, @unchecked Sendable {
    struct PriorityWrite: Equatable {
        let request: TaskDefinitionRequest
        let selection: TaskListFilterSelection
        let derived: TaskRecurrenceSelection?
    }
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var barrier: CoreSearchBarrier?
    private var queries: [OccurrencePlanRange] = []
    private var orders: [TaskPlanRangeOrder] = []
    private var attentionQueries: [TaskAttentionQuery] = []
    private var definitionHook: (remaining: Int, run: @Sendable () throws -> Void)?
    private var filterHook: (remaining: Int, run: @Sendable () throws -> Void)?
    private var priorityReplyLoss: Bool?
    private var priorityWrites: [PriorityWrite] = []
    var filteredPriorityWrites: [PriorityWrite] { lock.withLock { priorityWrites } }
    var requested: [OccurrencePlanRange] { lock.withLock { queries } }
    var requestedOrders: [TaskPlanRangeOrder] { lock.withLock { orders } }
    var requestedAttention: [TaskAttentionQuery] { lock.withLock { attentionQueries } }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func hold(_ barrier: CoreSearchBarrier) { lock.withLock { self.barrier = barrier } }
    func afterDefinitionRead(_ count: Int, run: @escaping @Sendable () throws -> Void) {
        lock.withLock { definitionHook = (count, run) }
    }
    func afterFilterVerification(_ count: Int, run: @escaping @Sendable () throws -> Void) {
        lock.withLock { filterHook = (count, run) }
    }
    func loseNextPriorityReply(saves: Bool) { lock.withLock { priorityReplyLoss = saves } }
    func listTaskPlans(in query: OccurrencePlanRange, limit: Int, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage {
        let gate = lock.withLock {
            queries.append(query); defer { barrier = nil }; return barrier
        }
        let saved = try store.listTaskPlans(in: query, limit: limit, after: after)
        gate?.pause()
        return saved
    }
    func listTaskAttention(_ query: TaskAttentionQuery, limit: Int, after: TaskAttentionCursor?,
                           cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        let gate = lock.withLock {
            attentionQueries.append(query); defer { barrier = nil }; return barrier
        }
        let saved = try store.listTaskAttention(query, limit: limit, after: after, cancellation: cancellation)
        gate?.pause()
        return saved
    }
    func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, limit: Int, after: TaskPlanRangeCursor?,
                       cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage {
        let gate = lock.withLock {
            queries.append(query); defer { barrier = nil }; return barrier
        }
        let saved = try store.listTaskPlans(in: query, filter: filter, limit: limit, after: after, cancellation: cancellation)
        gate?.pause()
        return saved
    }
    func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, order: TaskPlanRangeOrder, limit: Int,
                       after: TaskPlanRangeCursor?, cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage {
        let gate = lock.withLock {
            queries.append(query); orders.append(order); defer { barrier = nil }; return barrier
        }
        let saved = try store.listTaskPlans(in: query, filter: filter, order: order, limit: limit, after: after, cancellation: cancellation)
        gate?.pause()
        return saved
    }
    func listTaskAttention(_ query: TaskAttentionQuery, filter: TaskListFilter, limit: Int, after: TaskAttentionCursor?,
                           cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        let gate = lock.withLock {
            attentionQueries.append(query); defer { barrier = nil }; return barrier
        }
        let saved = try store.listTaskAttention(query, filter: filter, limit: limit, after: after, cancellation: cancellation)
        gate?.pause()
        return saved
    }
    func listFilteredTasks(_ query: FilteredTaskListQuery, limit: Int, after: FilteredTaskListCursor?,
                           cancellation: ContentSearchCancellation) throws -> FilteredTaskListPage {
        try store.listFilteredTasks(query, limit: limit, after: after, cancellation: cancellation)
    }
    func listTaskCatalog(_ query: TaskMixedListQuery, limit: Int, after: TaskMixedListCursor?,
                         cancellation: ContentSearchCancellation) throws -> TaskMixedListPage {
        let gate = lock.withLock { defer { barrier = nil }; return barrier }
        let page = try store.listTaskCatalog(query, limit: limit, after: after, cancellation: cancellation)
        gate?.pause()
        return page
    }
    func verifyTaskListFilter(_ evidence: TaskListFilterEvidence) throws {
        try store.verifyTaskListFilter(evidence)
        let hook = lock.withLock { () -> (@Sendable () throws -> Void)? in
            guard let pending = filterHook else { return nil }
            if pending.remaining > 1 { filterHook = (pending.remaining - 1, pending.run); return nil }
            filterHook = nil
            return pending.run
        }
        try hook?()
    }
    func commit(_ request: LocalTaskRequest, requiring selection: TaskListFilterSelection) throws -> CommitOutcome<TaskAggregateSnapshot> {
        try store.commit(request, requiring: selection)
    }
    func commitTaskDefinitionPriority(_ request: TaskDefinitionRequest, requiring selection: TaskListFilterSelection,
                                      derived: TaskRecurrenceSelection?) throws -> CommitOutcome<TaskDefinitionContent> {
        let loss = lock.withLock {
            priorityWrites.append(.init(request: request, selection: selection, derived: derived))
            defer { priorityReplyLoss = nil }
            return priorityReplyLoss
        }
        if loss == false { return .indeterminate(request.reference) }
        let outcome = try store.commitTaskDefinitionPriority(request, requiring: selection, derived: derived)
        if loss == true, case .committed = outcome { return .indeterminate(request.reference) }
        return outcome
    }
    func readTask(_ ref: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(ref) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> { try store.commit(request) }
    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(ref) }
    func createRecurringTask(_ request: TaskRecurrenceCreation) throws -> CommitOutcome<TaskRecurrenceDefinition> { try store.createRecurringTask(request) }
    func resolveRecurringTaskCreation(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceDefinition>? {
        try store.resolveRecurringTaskCreation(ref)
    }
    func readRecurringTask(_ lookup: TaskTargetLookup) throws -> TaskRecurrenceHead { try store.readRecurringTask(lookup) }
    func changeRecurringTask(_ request: TaskRecurrenceChange) throws -> CommitOutcome<TaskRecurrenceHead> { try store.changeRecurringTask(request) }
    func resolveRecurringTaskChange(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceHead>? { try store.resolveRecurringTaskChange(ref) }
    func checkTaskRecurrenceSelection(_ selection: TaskRecurrenceSelection) throws { try store.checkTaskRecurrenceSelection(selection) }
    func readTaskDefinitionContent(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent {
        let actual = try store.readTaskDefinitionContent(lookup)
        let hook = lock.withLock { () -> (@Sendable () throws -> Void)? in
            guard let pending = definitionHook else { return nil }
            if pending.remaining > 1 { definitionHook = (pending.remaining - 1, pending.run); return nil }
            definitionHook = nil
            return pending.run
        }
        try hook?()
        return actual
    }
    func listTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        try store.listTaskDefinitions(limit: limit, after: after)
    }
    func commitTaskDefinition(_ request: TaskDefinitionRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        try store.commitTaskDefinition(request)
    }
    func resolveTaskDefinition(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? { try store.resolveTaskDefinition(ref) }
}
