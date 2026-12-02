import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreGanttWorkspaceTests {
    private let dailyRule = "/task create Repeat --repeat daily --repeat-from 2026-03-08 --repeat-until 2026-03-10"
        + " --repeat-zone UTC --repeat-plan all-day"

    @Test func monthClipsHalfOpenPlansWithoutCreatingPointDurationOrIncludingDeadlines() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let utc = try PlanningTimeZone("UTC")
        let allDay = try seed("Civil", .init(plan: .allDay(.init(start: date(4, 30), endExclusive: date(5, 3)))), in: fixture)
        let point = try seed("Point", .init(plan: .point(.init(instant: instant("2026-05-03T23:45:00Z"), timeZone: utc))), in: fixture)
        let deadline = try seed("Only deadline", .init(deadline: .date(date(5, 4), timeZone: utc)), in: fixture)
        let span = "/task create Across --plan-start 2026-04-30T22:30:00Z --plan-end 2026-05-02T00:00:00Z --plan-zone UTC"
        try #require(fixture.command(span))
        try #require(fixture.command("/gantt month 2026-05-13 --zone UTC"))
        let tasks = fixture.workspace.tasks, lane = tasks.gantt
        await lane.work?.value
        let month = try #require(lane.ganttTimeline)
        let across = try tasks.readTarget(.name("Across"))
        #expect(lane.isComplete && month.days.count == 31)
        #expect(month.placements[across.occurrence.reference]?.columns == [0..<1])
        #expect(month.placements[allDay]?.columns == [0..<2])
        #expect(month.placements[point] == .init(kind: .point, columns: [2..<3]))
        #expect(month.placements[deadline] == nil && lane.item(deadline) == nil)
        #expect(tasks.calendar.context == nil && tasks.quadrant.context == nil && tasks.today.context == nil)
        #expect(WorkspaceTab.gantt.helpKeyName(forCore: true) == "core.gantt.help")
        #expect(WorkspaceTab.gantt.helpKeyName() == "gantt.hint")
    }

    @Test func actualOverlapLeavesASkippedDayGapAndUnresolvedExecutionsCanBeOpened() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let span = "/task create Apia --plan-start 2011-12-29T10:00:00Z --plan-end 2011-12-31T10:00:00Z --plan-zone UTC"
        try #require(fixture.command(span))
        let rule = "/task create Spring --repeat daily --repeat-from 2026-03-08 --repeat-until 2026-03-09"
            + " --repeat-zone America/New_York --repeat-plan interval --repeat-clock 02:10 --repeat-end-clock 02:40"
        try #require(fixture.command(rule))
        let workspace = fixture.workspace, lane = workspace.tasks.gantt
        try #require(fixture.command("/gantt month 2011-12-01 --zone Pacific/Apia"))
        await lane.work?.value
        let apia = try workspace.tasks.readTarget(.name("Apia")).occurrence.reference
        #expect(lane.ganttTimeline?.placements[apia]?.columns == [28..<29, 30..<31])
        try #require(fixture.command("/gantt month 2026-03-01 --zone America/New_York"))
        await lane.work?.value
        let unresolved = try #require(lane.monthRows().unresolved.first)
        #expect(lane.ganttTimeline?.placements[unresolved.reference] == nil)
        try #require(workspace.invokeGantt(.open, input: .init(item: unresolved, source: workspace.ganttSource)))
        #expect(workspace.currentGanttReturn?.occurrence == unresolved.reference)
        #expect(try fixture.task.store.readTask(unresolved.reference) == nil)
    }

    @Test(arguments: TaskPlanRangeOrder.allCases)
    func emptyFilteredFirstPageContinuesAndRetainsOncePerOccurrence(order: TaskPlanRangeOrder) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let timing = try OccurrenceTiming(plan: .allDay(.init(start: date(3, 8), endExclusive: date(3, 9))))
        for index in 0..<512 {
            _ = try seed("Excluded planned \(index)", timing, in: fixture)
        }
        try #require(fixture.command(dailyRule + " --priority p1"))
        try #require(fixture.command("/gantt month 2026-03-08 --zone UTC"))
        let workspace = fixture.workspace, lane = workspace.tasks.gantt
        try #require(fixture.command("/task filter --priority p1"))
        if order == .priority { try #require(fixture.command("/gantt sort priority")) }
        await lane.work?.value
        #expect(lane.rows.isEmpty && lane.canExtend && !lane.isComplete)
        let cursor = try #require(lane.range?.next)
        #expect(cursor.filter.priority == .p1 && cursor.order == order)
        try #require(workspace.invokeGantt(.more, input: .init(source: workspace.ganttSource, cursor: cursor)))
        await lane.work?.value
        #expect(!workspace.invokeGantt(.more, input: .init(source: workspace.ganttSource, cursor: cursor)))
        let refs = lane.rows.map(\.reference)
        #expect(lane.isComplete && refs.count == 2 && Set(refs).count == 2)
        #expect(Set(refs.map(\.task)).count == 1)
    }

    @Test func laterTextAndTabChangesCannotGiveAnOlderOrForeignMonthThePage() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let first = CoreSearchBarrier(), second = CoreSearchBarrier()
        defer { first.release(); second.release() }
        try #require(submit("/gantt month 2026-01-08 --zone UTC", through: tasks))
        await tasks.gantt.work?.value
        port.hold(first)
        try #require(submit("/task filter --priority p1", through: tasks))
        try await first.wait()
        let oldFilter = try #require(workspace.taskFilterSource)
        try #require(workspace.invokeGantt(.next))
        #expect(!workspace.invokeTaskFilter(.init(priority: .p2), source: oldFilter))
        try #require(submit("/gantt next", through: tasks))
        tasks.commandDraft = "/record create Later"
        let waiting = tasks.gantt.work
        first.release()
        await waiting?.value
        #expect(port.requested.map { $0.dates.start.month } == [1, 1, 3])
        #expect(tasks.gantt.isComplete && tasks.gantt.range?.query.dates.start.month == 3)
        #expect(tasks.gantt.range?.filter.priority == .p1)
        #expect(tasks.commandDraft == "/record create Later")

        port.hold(second)
        try #require(submit("/gantt refresh", through: tasks))
        try await second.wait()
        let stale = workspace.ganttSource
        try #require(submit("/calendar day 2026-06-01 --zone Asia/Tokyo", through: tasks))
        second.release()
        await tasks.calendar.work?.value
        #expect(workspace.navigation.selectedTab == .calendar && tasks.gantt.range == nil)
        #expect(tasks.calendar.range?.query.dates.start.month == 6 && tasks.commandDraft.isEmpty)
        #expect(!workspace.invokeGantt(.next, input: .init(source: stale)))
    }

    @Test func replacementPortRejectsTheOldScheduleFilterControl() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks
        try #require(fixture.command("/gantt month 2026-03-08 --zone UTC"))
        await tasks.gantt.work?.value
        let old = try #require(workspace.taskFilterSource)
        tasks.installReplacementPort(BlockingCalendarPort(fixture.task.store))
        let current = try #require(workspace.taskFilterSource)
        #expect(old.port != current.port)
        #expect(!workspace.invokeTaskFilter(.init(priority: .p1), source: old))
        #expect(!tasks.taskFilters.value(for: .gantt).isActive)
    }

    @Test func priorityOrderKeepsTheMonthSelectionAndOriginalDraftOnReturn() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let workspace = f.workspace, tasks = workspace.tasks, lane = tasks.gantt
        let plan = " --plan-start 2026-03-08T03:00:00Z --plan-end 2026-03-08T04:00:00Z --plan-zone UTC"
        try #require(f.command("/task create Saved --priority p2" + plan))
        try #require(f.command(dailyRule + " --priority p1"))
        try #require(f.command("/gantt month 2026-03-01 --zone UTC"))
        await lane.work?.value
        try #require(f.command("/task filter --reminders unset"))
        await lane.work?.value
        let previous = try #require(lane.rows.first)
        let previousSource = workspace.ganttSource
        #expect(previous.definition.title == "Saved")
        try #require(f.command("/gantt sort priority"))
        await lane.work?.value
        #expect(lane.range?.order == .priority)
        #expect(lane.rows.map(\.definition.title) == ["Repeat", "Repeat", "Saved"])
        #expect(!workspace.invokeGantt(.open, input: .init(item: previous, source: previousSource)))
        let row = try #require(lane.rows.first)
        try #require(workspace.invokeGantt(.open, input: .init(item: row, source: workspace.ganttSource)))
        let returned = try #require(workspace.currentGanttReturn)
        let draft = try #require(tasks.activeSharedDraft)
        draft.title = "Unsaved after sorting"
        #expect(returned.order == .priority && returned.filter.reminders == .unset)
        try #require(f.command("/gantt back"))
        await lane.work?.value
        #expect(lane.context == returned.context && lane.occurrence == row.reference && lane.range?.order == .priority)
        #expect(tasks.activeSharedDraft === draft && draft.title == "Unsaved after sorting")
        #expect(try f.task.store.readTask(row.reference) == nil)
        #expect(!f.command("/gantt sort day") && lane.order == .priority)
    }

    @Test func olderPriorityReadCannotReplaceNewOrderOrAcknowledgeLaterInput() async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let port = BlockingCalendarPort(f.store), tasks = CoreTaskSession(port: port, library: f.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try #require(submit("/gantt month 2026-03-01 --zone UTC", through: tasks))
        await tasks.gantt.work?.value
        let held = CoreSearchBarrier(); defer { held.release() }
        port.hold(held)
        try #require(submit("/gantt sort priority", through: tasks))
        try await held.wait()
        let old = workspace.ganttSource
        try #require(submit("/gantt sort stable", through: tasks))
        tasks.commandDraft = "/record create Later"
        held.release()
        await tasks.gantt.work?.value
        #expect(port.requestedOrders == [.priority])
        #expect(tasks.gantt.isComplete && tasks.gantt.range?.order == .stable)
        #expect(tasks.commandDraft == "/record create Later")
        #expect(!workspace.invokeGantt(.sort, input: .init(source: old, order: .priority)))
    }

    @Test(arguments: [false, true])
    func verifyingAFilteredRowCannotFinishAnActionAfterTheMonthChanged(opensDetail: Bool) async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let plan = " --plan-start 2026-03-08T03:00:00Z --plan-end 2026-03-08T04:00:00Z --plan-zone UTC"
        try #require(submit("/task create Old --priority p1" + plan, through: tasks))
        try #require(submit("/gantt month 2026-03-08 --zone UTC", through: tasks))
        try #require(submit("/task filter --priority p1", through: tasks))
        await tasks.gantt.work?.value
        let reference = try #require(tasks.gantt.rows.first?.reference)
        let later = "/record create Later"
        port.afterFilterVerification(opensDetail ? 3 : 1) {
            MainActor.assumeIsolated {
                #expect(workspace.invokeGantt(.next))
                if !opensDetail { tasks.commandDraft = later }
            }
        }
        let verb = opensDetail ? "open" : "complete"
        let command = "/gantt " + verb + " " + referenceWord(reference)
        #expect(!submit(command, through: tasks))
        await tasks.gantt.work?.value
        #expect(workspace.navigation.selectedTab == .gantt && tasks.gantt.context?.day.month == 4)
        #expect(tasks.activeSharedDraft == nil && workspace.currentGanttReturn == nil)
        #expect(tasks.commandDraft == (opensDetail ? command : later))
        #expect(try fixture.store.readTask(reference)?.occurrence.state == .pending)
    }

    @Test func fullReferenceReturnsToItsMonthAndCompletionKeepsTheOtherExecutionAndDraft() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        try #require(fixture.command(dailyRule))
        try #require(fixture.command("/gantt month 2026-03-01 --zone UTC"))
        let workspace = fixture.workspace, tasks = workspace.tasks, lane = tasks.gantt
        await lane.work?.value
        let selected = try #require(lane.rows.first)
        let other = try #require(lane.rows.last)
        #expect(selected.reference != other.reference && selected.reference.task == other.reference.task)
        try #require(fixture.command("/gantt select " + referenceWord(other.reference)))
        #expect(lane.occurrence == other.reference)
        try #require(fixture.command("/gantt open " + referenceWord(selected.reference)))
        let origin = try #require(workspace.currentGanttReturn)
        let draft = try #require(tasks.activeSharedDraft)
        draft.title = "Later draft"
        #expect(origin.occurrence == selected.reference && workspace.navigation.selectedTab == .allItems)
        #expect(try fixture.task.store.readTask(selected.reference) == nil)
        try #require(fixture.command("/gantt back"))
        await lane.work?.value
        #expect(lane.occurrence == selected.reference && lane.context == origin.context)
        #expect(!workspace.invokeGantt(.back, input: .init(returnID: origin.id)))
        try #require(fixture.command("/gantt complete " + referenceWord(selected.reference)))
        await Task.yield()
        await lane.work?.value
        #expect(try fixture.task.store.readTask(selected.reference)?.occurrence.state == .completed)
        #expect(try fixture.task.store.readTask(other.reference) == nil)
        #expect(lane.item(selected.reference)?.planBrowseState == .completed && lane.context == origin.context)
        #expect(tasks.activeSharedDraft === draft && draft.title == "Later draft")
    }

    private func seed(_ title: String, _ timing: OccurrenceTiming, in fixture: CoreCalendarFixture) throws -> OccurrenceRef {
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": title], item: nil, library: fixture.task.library)
        guard case .create(let initial) = mutation else { throw CoreTaskFailure.invalidInput }
        let occurrence = try TaskOccurrence(definition: initial.definition, id: initial.occurrence.reference.occurrence,
            revision: initial.occurrence.revision, timing: timing)
        let value = try TaskAggregateSnapshot(definition: initial.definition, occurrence: occurrence, document: initial.document)
        guard case .committed = try fixture.task.store.commit(.init(reference: fixture.task.request(), mutation: .create(value)))
        else { throw CoreTaskFailure.invalidInput }
        return occurrence.reference
    }

    private func date(_ month: Int, _ day: Int) throws -> CivilDate { try .init(year: 2026, month: month, day: day) }
    private func instant(_ value: String) throws -> Instant { try .init(todayFixtureDate(value)) }

    private func submit(_ input: String, through tasks: CoreTaskSession) -> Bool {
        tasks.commandDraft = input
        return tasks.submitCommand()
    }

    private func referenceWord(_ reference: OccurrenceRef) -> String {
        "occ:\(reference.task.library.rawValue)/\(reference.task.object.rawValue)/\(reference.occurrence.rawValue)"
    }
}
