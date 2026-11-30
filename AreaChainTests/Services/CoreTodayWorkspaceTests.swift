import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTodayWorkspaceTests {
    @Test(arguments: [false, true])
    func midnightAndZoneRejectOldActionsBeforeAnObserverRuns(changeZone: Bool) async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, lane = tasks.today
        let clock = try CoreTodayFixtureClock()
        clock.attach(lane)
        let repeats = try await seedToday(fixture)
        let selected = try #require(repeats.first)
        let source = workspace.todaySource
        try #require(workspace.invokeToday(.select, input: .init(item: selected, source: source)))
        let selectedSource = workspace.todaySource
        if changeZone { clock.zone = try #require(TimeZone(identifier: "America/Los_Angeles")) }
        else { clock.now = try todayFixtureDate("2026-03-09T00:00:00Z") }
        #expect(!workspace.invokeToday(.more, input: .init(source: selectedSource)))
        #expect(!workspace.invokeToday(.complete, input: .init(item: selected, source: selectedSource)))
        #expect(!fixture.command("/task complete @current"))
        #expect(!workspace.invokeToday(.open, input: .init(item: selected, source: selectedSource)))
        let before = try fixture.task.store.readTask(selected.reference)
        #expect(before == nil && !lane.isComplete)
        tasks.commandDraft = "/record create Later"
        if changeZone {
            try #require(workspace.invokeToday(.refresh, input: .init(source: workspace.todaySource)))
        } else {
            workspace.observeToday()
        }
        await lane.work?.value
        #expect(!workspace.invokeToday(.refresh, input: .init(source: selectedSource)))
        #expect(lane.occurrence == nil && lane.context?.day.day == (changeZone ? 7 : 9))
        #expect(lane.context?.zone.identifier == clock.zone.identifier && tasks.commandDraft == "/record create Later")
        #expect(tasks.calendar.context == nil && tasks.quadrant.context == nil && tasks.recurrence.range == nil)
    }

    @Test func sameDayReturnRereadsButAnExpiredReturnDoesNotDiscardTheDraft() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, lane = workspace.tasks.today
        let clock = try CoreTodayFixtureClock()
        clock.attach(lane)
        let rows = try await seedToday(fixture)
        let selected = try #require(rows.first)
        try #require(workspace.invokeToday(.open, input: .init(item: selected, source: workspace.todaySource)))
        let first = try #require(workspace.currentTodayReturn)
        try #require(workspace.invokeToday(.back, input: .init(returnID: first.id)))
        await lane.work?.value
        #expect(lane.occurrence == selected.reference)
        let fresh = try #require(lane.item(selected.reference))
        try #require(workspace.invokeToday(.open, input: .init(item: fresh, source: workspace.todaySource)))
        let second = try #require(workspace.currentTodayReturn)
        let draft = try #require(workspace.tasks.activeSharedDraft)
        draft.title = "Unsubmitted title"
        clock.now = try todayFixtureDate("2026-03-09T00:00:00Z")
        #expect(workspace.currentTodayReturn == nil)
        #expect(!workspace.invokeToday(.back, input: .init(returnID: second.id)))
        #expect(workspace.navigation.selectedTab == .allItems && draft.isDirty)
        #expect(workspace.tasks.messageKey == "core.today.invalid")
        try #require(fixture.command("/today show"))
        await lane.work?.value
        #expect(lane.context?.day.day == 9 && lane.occurrence == nil)
        #expect(workspace.tasks.activeSharedDraft === draft && draft.title == "Unsubmitted title")
        let physical = try fixture.task.store.readTask(selected.reference)
        #expect(physical == nil)
    }

    @Test func midnightAndRepeatedZoneChangesDoNotPublishTheHeldReadOrClearLaterInput() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let lane = tasks.today, clock = try CoreTodayFixtureClock()
        clock.attach(lane)
        workspace.navigation.selectedTab = .today
        let first = CoreSearchBarrier(), second = CoreSearchBarrier()
        defer { first.release(); second.release() }
        port.hold(first)
        workspace.observeToday()
        try await first.wait()
        clock.now = try todayFixtureDate("2026-03-09T00:00:00Z")
        workspace.observeToday()
        clock.zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        workspace.observeToday()
        clock.zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        workspace.observeToday()
        #expect(port.requested.count == 1)
        port.hold(second)
        first.release()
        try await second.wait()
        #expect(lane.range == nil && lane.hasCurrentRead)
        tasks.commandDraft = "/record create Later"
        let waiting = lane.work
        second.release()
        await waiting?.value
        #expect(port.requested.map { $0.zone.identifier } == ["GMT", "Asia/Tokyo"])
        #expect(lane.context?.day.day == 9 && lane.range?.query.zone.identifier == "Asia/Tokyo")
        #expect(lane.isComplete && tasks.commandDraft == "/record create Later")
    }

    @Test(arguments: [("2026-03-08T05:00:00Z", 23), ("2026-11-01T04:00:00Z", 25)])
    func nextBoundaryUsesTheActualCivilDay(_ observation: (String, Int)) throws {
        let clock = try CoreTodayFixtureClock()
        clock.now = try todayFixtureDate(observation.0)
        clock.zone = try #require(TimeZone(identifier: "America/New_York"))
        let lane = CorePlanBrowseSession(tab: .today); clock.attach(lane)
        let seconds = try lane.timeUntilNextDay()
        #expect(seconds == Double(observation.1 * 3600))
        let current = try lane.currentDay()
        clock.now = clock.now.addingTimeInterval(seconds)
        #expect(!lane.hasCurrentDate(current))
        let tomorrow = try current.day.nextDay()
        let changed = try lane.currentDay()
        #expect(changed.day == tomorrow)
    }

    @Test func aRealEmptyFirstPageStillRequiresReadingMore() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let clock = try CoreTodayFixtureClock()
        let lane = fixture.workspace.tasks.today
        clock.attach(lane)
        for index in 0..<512 {
            let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": "Unscheduled \(index)"],
                item: nil, library: fixture.task.library)
            guard case .committed = try fixture.task.store.commit(.init(reference: fixture.task.request(), mutation: mutation)) else {
                Issue.record("Expected a persisted task"); return
            }
        }
        try #require(fixture.command("/task create Review --repeat daily --repeat-from 2026-03-08 --repeat-zone UTC --repeat-plan all-day"))
        try #require(fixture.command("/today show"))
        await lane.work?.value
        #expect(lane.dayRows().scheduled.isEmpty && lane.canExtend && lane.todayScheduleCounts == nil)
        let cursor = try #require(lane.range?.next)
        let source = fixture.workspace.todaySource
        try #require(fixture.command("/today more"))
        await lane.work?.value
        #expect(lane.isComplete && lane.dayRows().scheduled.count == 1)
        #expect(!fixture.workspace.invokeToday(.more, input: .init(source: source, cursor: cursor)))
        let only = try #require(lane.dayRows().scheduled.first)
        let stored = try fixture.task.store.readTask(only.reference)
        #expect(stored == nil)
    }

    @Test func scheduledCountsDistinguishClosedStatesAndDoNotIncludePlansNeedingAttention() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, lane = workspace.tasks.today
        let clock = try CoreTodayFixtureClock(); clock.attach(lane)
        let repeats = try await seedToday(fixture)
        let first = try #require(repeats.first), second = try #require(repeats.last)
        let once = try fixture.workspace.tasks.readTarget(.name("Once"))
        try #require(workspace.invokeToday(.select, input: .init(item: first, source: workspace.todaySource)))
        try #require(fixture.command("/task skip @current"))
        await Task.yield(); await lane.work?.value
        let freshSecond = try #require(lane.item(second.reference))
        try #require(workspace.invokeToday(.select, input: .init(item: freshSecond, source: workspace.todaySource)))
        try #require(fixture.command("/task cancel @current"))
        await Task.yield(); await lane.work?.value
        let target = once.occurrence.reference
        let ref = "occ:\(target.task.library.rawValue)/\(target.task.object.rawValue)/\(target.occurrence.rawValue)"
        try #require(fixture.command("/task complete \(ref)"))
        await Task.yield(); await lane.work?.value
        let unresolved = "/task create Gap --repeat daily --repeat-from 2026-03-08 --repeat-zone America/New_York"
            + " --repeat-plan interval --repeat-clock 02:10 --repeat-end-clock 02:40"
        try #require(fixture.command(unresolved))
        await Task.yield(); await lane.work?.value
        #expect(lane.todayScheduleCounts == [.completed: 1, .skipped: 1, .cancelled: 1])
        let attention = try #require(lane.dayRows().unresolved.first)
        let stored = try fixture.task.store.readTask(attention.reference)
        #expect(stored == nil && lane.dayRows().unresolved.count == 1)
        let contents = try fixture.task.store.readTask(target)
        #expect(contents?.occurrence.state == .completed)
    }

    @Test func aRestoredRuleWithNoStartStillReportsTheExistingFailure() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let lane = fixture.workspace.tasks.today
        let clock = try CoreTodayFixtureClock()
        clock.zone = try #require(TimeZone(identifier: "Asia/Dhaka"))
        clock.now = try todayFixtureDate("2009-06-19T07:00:00Z")
        clock.attach(lane)
        let rule = "/task create Review --repeat daily --repeat-from 2009-06-19 --repeat-zone Asia/Dhaka --repeat-plan interval"
            + " --repeat-clock 23:30 --repeat-end-clock 00:30 --repeat-end-day-offset 1"
        try #require(fixture.command(rule))
        try #require(fixture.command("/today show"))
        await lane.work?.value
        let row = try #require(lane.dayRows().unresolved.first)
        let original = try fixture.task.store.readTaskDefinitionContent(.definition(row.reference.task))
        let at = try Instant(clock.now)
        let retired = TaskLifecycleRequest(reference: fixture.task.request(), expected: original.definition.reference, revision: .fresh(),
            recycled: true, effectiveAt: at)
        guard case .committed(let commit) = try fixture.task.store.commitTaskLifecycle(retired) else {
            Issue.record("Expected recycling"); return
        }
        let restored = TaskLifecycleRequest(reference: fixture.task.request(), expected: commit.output.definition.reference, revision: .fresh(),
            recycled: false, effectiveAt: at)
        guard case .committed = try fixture.task.store.commitTaskLifecycle(restored) else {
            Issue.record("Expected restoration"); return
        }
        try #require(fixture.command("/today refresh"))
        await lane.work?.value
        #expect(lane.messageKey == "core.calendar.unavailableTiming" && lane.todayScheduleCounts == nil)
    }
}

@MainActor final class CoreTodayFixtureClock {
    var now: Date
    var zone: TimeZone = .gmt

    init() throws { now = try todayFixtureDate("2026-03-08T00:10:00Z") }

    func attach(_ lane: CorePlanBrowseSession) {
        lane.clock = { self.now }
        lane.displayZone = { self.zone }
    }
}

func todayFixtureDate(_ source: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: source))
}

@MainActor func seedToday(_ fixture: CoreCalendarFixture) async throws -> [TaskRecurrencePlanItem] {
    try #require(fixture.command("/task create Once --plan-start 2026-03-08T09:00:00Z --plan-end 2026-03-08T10:00:00Z --plan-zone UTC"))
    try #require(fixture.command("/task create Deadline-only --deadline-at 2026-03-08T02:00:00Z"))
    let recurring = "/task create Overnight --repeat daily --repeat-from 2026-03-07 --repeat-zone UTC --repeat-plan interval"
        + " --repeat-clock 23:30 --repeat-end-clock 00:15 --repeat-end-day-offset 1 --allow-skip"
    try #require(fixture.command(recurring))
    try #require(fixture.command("/today show"))
    let lane = fixture.workspace.tasks.today
    await lane.work?.value
    let rows = lane.dayRows().scheduled
    let repeats = rows.filter { $0.definition.title == "Overnight" }
    try #require(lane.isComplete && rows.count == 3 && repeats.count == 2)
    return repeats
}
