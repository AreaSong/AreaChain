import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskFilterWorkspaceTests {
    @Test func buttonsFrozenBeforeClearingCannotWriteOrOpenTheSameUnfilteredRow() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        try #require(fixture.command("/task create Same"))
        try #require(fixture.command("/task list"))
        try #require(fixture.command("/task filter --priority p4"))
        await tasks.taskCatalog.work(in: workspace)?.value
        let row = try #require(tasks.visibleItems.first)
        let old = CoreTaskRangeTicket(.recorded(row), in: tasks, navigation: workspace.navigation, inRange: false)
        try #require(fixture.command("/task filter"))
        await tasks.taskCatalog.work(in: workspace)?.value
        #expect(tasks.visibleItems.contains(row))
        tasks.commandDraft = "/record create Later"
        var input = CoreTaskActionInput(target: row.occurrence.reference, snapshot: row)
        #expect(!old.qualify(&input, in: tasks))
        #expect(tasks.activeSharedDraft == nil && tasks.commandDraft == "/record create Later")
        #expect(try fixture.task.store.readTask(row.occurrence.reference) == row)
    }

    @Test(arguments: [false, true])
    func scheduleTagValidationCannotApplyAfterTheMonthOrInputChanged(switchesMonth: Bool) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        _ = try createFilterTag(fixture.task)
        try #require(fixture.command("/gantt month 2026-03-01 --zone UTC"))
        await tasks.gantt.work?.value
        let request = "/task filter --tag Lab"
        let port = CoreTagTestPort(store: fixture.task.store, afterTagRead: { lookup, tag in
            MainActor.assumeIsolated {
                guard case .reference = lookup else { return tag }
                if switchesMonth { #expect(workspace.invokeGantt(.next)) }
                // 同字节重新输入也不沿用原提交代次。
                tasks.commandDraft = switchesMonth ? "/record create Later" : request
                return tag
            }
        })
        workspace.tags = .init(port: port, library: tasks.library, buffer: tasks.commandBuffer)
        #expect(!fixture.command(request))
        await tasks.gantt.work?.value
        #expect(tasks.gantt.context?.day.month == (switchesMonth ? 4 : 3))
        #expect(!tasks.taskFilters.value(for: .gantt).isActive)
        #expect(tasks.commandDraft == (switchesMonth ? "/record create Later" : request))
    }

    @Test(arguments: [false, true])
    func unavailableTagFromAnOldMonthDoesNotReplaceCurrentFeedback(readThrows: Bool) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        let tag = try createFilterTag(fixture.task)
        try #require(fixture.command("/gantt month 2026-03-01 --zone UTC"))
        await tasks.gantt.work?.value
        let port = CoreTagTestPort(store: fixture.task.store, afterTagRead: { _, _ in
            MainActor.assumeIsolated {
                #expect(workspace.invokeGantt(.next))
                tasks.reportFeedback("Keep new month feedback")
            }
            if readThrows { throw ContentSearchError.unavailableTag }
            return nil
        })
        workspace.tags = .init(port: port, library: tasks.library, buffer: tasks.commandBuffer)
        let source = try #require(workspace.taskFilterSource)
        #expect(!workspace.invokeTaskFilter(.init(tags: .direct(tag.reference.object)), source: source))
        await tasks.gantt.work?.value
        #expect(tasks.gantt.context?.day.month == 4 && !tasks.taskFilters.value(for: .gantt).isActive)
        #expect(tasks.messageKey == "Keep new month feedback")
    }

    @Test func scheduleFiltersMatchEachOccurrenceAndRejectOldTagEvidenceBeforeOpeningOrCompleting() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, lane = tasks.gantt
        let tag = try createFilterTag(fixture.task)
        try #require(fixture.command("/task create Repeat --priority p1" + catalogRepeatRule))
        let timing = " --plan-start 2026-03-08T03:00:00Z --plan-end 2026-03-08T04:00:00Z --plan-zone UTC"
            + " --remind-at 2026-03-08T02:00:00Z"
        try #require(fixture.command("/task create Tagged --priority p2" + timing))
        try #require(fixture.command("/task create Untagged --priority p1" + timing))
        let tagged = try tasks.readTarget(.name("Tagged"))
        _ = try setFilterTag(tag, on: tagged.occurrence.reference.task, in: fixture.task.store)
        try #require(fixture.command("/gantt month 2026-03-01 --zone UTC"))
        await lane.work?.value
        let repeatRows = lane.rows.filter { $0.definition.title == "Repeat" }
        try #require(repeatRows.count == 2)
        let reminded = repeatRows[0].reference, other = repeatRows[1].reference
        let edge = try setFilterTag(tag, on: reminded.task, in: fixture.task.store)
        let word = "occ:\(reminded.task.library.rawValue)/\(reminded.task.object.rawValue)/\(reminded.occurrence.rawValue)"
        try #require(fixture.command("/task reminders " + word + " --at 2026-03-08T02:00:00Z"))

        try #require(fixture.command("/task filter --tag Lab --priority p1 --reminders unset"))
        await lane.work?.value
        #expect(lane.rows.map(\.reference) == [other] && lane.range?.filter.reminders == .unset)
        try #require(fixture.command("/task filter --reminders set"))
        await lane.work?.value
        try #require(lane.rows.map(\.reference) == [reminded])
        let row = try #require(lane.item(reminded))
        let ticket = CoreGanttInput(item: row, source: workspace.ganttSource)
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let unlinked = try setFilterTag(tag, on: reminded.task, prior: edge, linked: false, in: external)
        _ = try setFilterTag(tag, on: reminded.task, prior: unlinked, in: external)
        #expect(!workspace.invokeGantt(.open, input: ticket) && !workspace.invokeGantt(.complete, input: ticket))
        #expect(try external.readTask(reminded)?.occurrence.state == .pending)
        try #require(fixture.command("/gantt refresh"))
        await lane.work?.value
        try #require(fixture.command("/gantt complete " + word))
        await Task.yield()
        await lane.work?.value
        #expect(try external.readTask(reminded)?.occurrence.state == .completed)
        #expect(try external.readTask(other) == nil)
        #expect(tasks.taskFilters.value(for: .allItems) == .init())
    }

    @Test(arguments: [false, true])
    func listAliasesCannotFallBackToAnotherRetainedEditor(dirty: Bool) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        try CoreTodayFixtureClock().attach(tasks.today)
        try #require(fixture.command("/task create Editor"))
        try #require(fixture.command("/task open Editor"))
        let editor = try #require(tasks.activeSharedDraft)
        let original = editor.baseline
        if dirty { editor.title = "Keep this text" }
        let next = "/task create Selected --plan-start 2026-03-08T01:00:00Z --plan-end 2026-03-08T02:00:00Z --plan-zone UTC"
        try #require(fixture.command(next))
        try #require(fixture.command("/today show"))
        try #require(fixture.command("/task filter --priority p4"))
        await tasks.today.work?.value
        let row = try #require(tasks.today.rows.first)
        try #require(workspace.invokeToday(.select, input: .init(item: row, source: workspace.todaySource)))
        for command in ["/task priority @current --priority p1", "/task edit @current --title Other"] {
            #expect(!fixture.command(command))
            #expect(tasks.commandDraft == command && tasks.activeSharedDraft === editor)
        }
        #expect(tasks.activeSharedDraft?.title == (dirty ? "Keep this text" : "Editor"))
        try #require(fixture.command("/task complete @current"))
        await Task.yield()
        await tasks.today.work?.value
        #expect(try fixture.task.store.readTask(row.reference)?.occurrence.state == .completed)
        #expect(try tasks.definitions.read(.definition(original.definition.reference.object), library: tasks.library) == original)
    }

    @Test func aHeldFilterDoesNotReplaceTheLatestThreeRegionsOrLaterInput() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store)
        let tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try CoreTodayFixtureClock().attach(tasks.today)
        let plan = " --plan-start 2026-03-07T22:00:00Z --plan-end 2026-03-08T02:00:00Z --plan-zone UTC"
        try #require(submit("/task create P4" + plan + " --deadline-at 2026-03-09T08:00:00Z", in: tasks))
        try #require(submit("/today yesterday show", in: tasks))
        try #require(submit("/today upcoming show", in: tasks))
        await tasks.todayPreviews.upcoming.work?.value
        let held = CoreSearchBarrier(); defer { held.release() }
        port.hold(held)
        try #require(submit("/task filter --priority p1", in: tasks))
        try await held.wait()
        try #require(submit("/task filter --priority p4", in: tasks))
        tasks.commandDraft = "/record create Later"
        let queued = tasks.todayPreviews.upcoming.work
        held.release()
        await queued?.value
        #expect(workspace.navigation.selectedTab == .today && tasks.commandDraft == "/record create Later")
        #expect(tasks.today.rows.map(\.definition.title) == ["P4"])
        #expect(tasks.todayPreviews.yesterday.rows.map(\.definition.title) == ["P4"])
        #expect(tasks.todayPreviews.upcoming.rows.map(\.item.definition.title) == ["P4"])
        #expect(tasks.today.range?.filter.priority == .p4 && tasks.todayPreviews.yesterday.range?.filter.priority == .p4)
        #expect(tasks.todayPreviews.upcoming.filterEvidence?.filter.priority == .p4)
    }

    @Test func todayRegionsReadOneFilterButPendingAndAllItemsKeepTheirOwnRanges() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, previews = tasks.todayPreviews
        try CoreTodayFixtureClock().attach(tasks.today)
        try seedTodayPreviews(fixture)
        let overnight = try tasks.readTarget(.name("Overnight"))
        let tag = try createFilterTag(fixture.task)
        let edge = try setFilterTag(tag, on: overnight.occurrence.reference.task, in: fixture.task.store)
        let edit = TaskRemindersEdit(reference: overnight.occurrence.reference,
            context: .init(expectedRevision: overnight.occurrence.revision, newRevision: .fresh()),
            reminders: [try .init(todayFixtureDate("2026-03-08T00:15:00Z"))])
        guard case .committed = try fixture.task.store.commit(.init(reference: fixture.task.request(), mutation: .reminders(edit)))
        else { Issue.record("Expected a stored reminder"); return }
        try #require(fixture.command("/today yesterday show"))
        try #require(fixture.command("/today upcoming show"))
        try #require(fixture.command("/task filter --tag Lab --reminders set"))
        await tasks.today.work?.value
        await previews.yesterday.work?.value
        await previews.upcoming.work?.value
        let ref = overnight.occurrence.reference
        #expect(tasks.today.rows.map(\.reference) == [ref])
        #expect(previews.yesterday.rows.map(\.reference) == [ref])
        #expect(previews.upcoming.rows.map(\.item.reference) == [ref])
        #expect(tasks.today.range?.filterEvidence == previews.yesterday.range?.filterEvidence)
        #expect(tasks.today.range?.filterEvidence == previews.upcoming.filterEvidence)
        let row = try #require(tasks.today.item(ref))
        let source = workspace.todaySource
        _ = try setFilterTag(tag, on: ref.task, prior: edge, linked: false, in: fixture.task.store)
        #expect(!workspace.invokeToday(.complete, input: .init(item: row, source: source)))
        #expect(try fixture.task.store.readTask(ref)?.occurrence.state == .pending)
        try #require(fixture.command("/today refresh"))
        await tasks.today.work?.value
        #expect(tasks.today.isComplete && previews.yesterday.isComplete && previews.upcoming.complete)
        #expect(tasks.today.rows.isEmpty && previews.yesterday.rows.isEmpty && previews.upcoming.rows.isEmpty)

        try #require(fixture.command("/pending filters upcoming --days 14"))
        await tasks.attention.work?.value
        #expect(tasks.attention.scope.upcomingDays == 14 && tasks.attention.rows.count > 1)
        #expect(!tasks.taskFilters.value(for: .pending).isActive)
        try #require(fixture.command("/task filter --reminders set"))
        await tasks.attention.work?.value
        #expect(tasks.attention.scope.upcomingDays == 14 && tasks.attention.rows.map(\.item.reference) == [ref])
        try #require(fixture.command("/task list --plan-day 2026-03-08 --zone UTC"))
        try #require(fixture.command("/task filter --tags untagged --reminders set"))
        #expect(tasks.listItems.map(\.occurrence.reference) == [ref])
        #expect(tasks.planDayQuery?.day.day == 8 && tasks.taskFilters.value(for: .today).tags == .direct(tag.reference.object))
    }

    @Test(arguments: [false, true])
    func unknownFilteredRequestKeepsItsWitnessAndNeverRunsUnfilteredAfterReconnect(commits: Bool) async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let fault = CoreFilteredFaultPort(store: fixture.store, commits: commits)
        let session = CoreTaskSession(port: fault, library: fixture.library)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        navigation.selectedTab = .allItems
        let workspace = try CoreWorkspaceAssembly(tasks: session, recordPort: fixture.store, objects: fixture.store,
            search: fixture.store, navigation: navigation).makeWorkspace()
        let item = try fixture.seed("Task")
        try #require(submit("/task filter --priority p4", in: session))
        var action = CoreTaskActionInput(target: item.occurrence.reference, snapshot: item)
        try #require(session.qualifyFilterInput(&action, reference: item.occurrence.reference, location: .tab(.allItems)))
        #expect(!session.invoke(.complete, input: action))
        let original = try #require(session.pendingRequest)
        let witness = try #require(session.taskFilters.pendingSelection)
        #expect(witness == action.filterSelection && fault.filteredCalls == 1 && fault.ordinaryCalls == 0)

        let replacement = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: .init(library: fixture.library))
        defer { try? replacement.close() }
        session.installReconnect { replacement }
        try #require(session.invoke(.reconnect))
        #expect(session.pendingRequest == original && session.taskFilters.pendingSelection == witness)
        session.commandDraft = "/record create Later"
        #expect(session.invoke(.retry) == commits)
        #expect(session.commandDraft == "/record create Later")
        #expect(session.pendingRequest == nil && session.taskFilters.pendingSelection == nil)
        #expect(try replacement.readTask(item.occurrence.reference)?.occurrence.state == (commits ? .completed : .pending))
        #expect((try replacement.resolve(original.reference) != nil) == commits)
        #expect(navigation.selectedTab == .allItems && workspace.taskFilterSource != nil)
    }

    private func submit(_ value: String, in session: CoreTaskSession) -> Bool {
        session.commandDraft = value
        return session.submitCommand()
    }
}

@MainActor private func createFilterTag(_ fixture: CoreTaskSessionFixture) throws -> LibraryTag {
    let object = ObjectRef(library: fixture.library, object: .fresh())
    let value = try LibraryTag(reference: .init(object: object, revision: .fresh()), name: "Lab")
    guard case .committed(let receipt) = try fixture.store.commitTag(.init(reference: fixture.request(), mutation: .create(value))) else {
        throw TaskPersistenceError.unavailable
    }
    return receipt.output.tag
}

@MainActor private func setFilterTag(_ tag: LibraryTag, on object: ObjectRef, prior: TagMembership? = nil,
                                    linked: Bool = true, in store: TemporaryTaskStore) throws -> TagMembership {
    let member = TagMemberRef(object: object, kind: .task)
    let edge = TagMembership(tag: tag.reference.object, member: member, id: prior?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
    let change = TagMembershipEdit(tag: tag.reference, expectedRevision: prior?.revision, proposed: edge)
    let request = CommitRequestRef(library: object.library, invocation: .fresh(), request: .fresh())
    guard case .committed(let receipt) = try store.commitTag(.init(reference: request, mutation: .membership(change))) else {
        throw TaskPersistenceError.unavailable
    }
    return try #require(receipt.output.membership)
}

private final class CoreFilteredFaultPort: TaskAggregatePersistencePort, TaskListFilterPersistencePort,
    TaskListFilteredCommitPort, @unchecked Sendable {
    let store: TemporaryTaskStore
    let commits: Bool
    private(set) var ordinaryCalls = 0
    private(set) var filteredCalls = 0

    init(store: TemporaryTaskStore, commits: Bool) { self.store = store; self.commits = commits }

    func commit(_ request: LocalTaskRequest, requiring selection: TaskListFilterSelection) throws -> CommitOutcome<TaskAggregateSnapshot> {
        filteredCalls += 1
        if commits { _ = try store.commit(request, requiring: selection) }
        return .indeterminate(request.reference)
    }

    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        ordinaryCalls += 1
        return try store.commit(request)
    }

    func listFilteredTasks(_ query: FilteredTaskListQuery, limit: Int, after: FilteredTaskListCursor?,
                           cancellation: ContentSearchCancellation) throws -> FilteredTaskListPage {
        try store.listFilteredTasks(query, limit: limit, after: after, cancellation: cancellation)
    }

    func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, limit: Int, after: TaskPlanRangeCursor?,
                       cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage {
        try store.listTaskPlans(in: query, filter: filter, limit: limit, after: after, cancellation: cancellation)
    }

    func listTaskAttention(_ query: TaskAttentionQuery, filter: TaskListFilter, limit: Int, after: TaskAttentionCursor?,
                           cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        try store.listTaskAttention(query, filter: filter, limit: limit, after: after, cancellation: cancellation)
    }

    func verifyTaskListFilter(_ evidence: TaskListFilterEvidence) throws { try store.verifyTaskListFilter(evidence) }
    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(reference) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(ref) }
}
