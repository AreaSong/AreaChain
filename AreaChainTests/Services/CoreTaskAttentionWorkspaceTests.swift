import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskAttentionWorkspaceTests {
    @Test func twoReasonsShareOneOccurrenceAndLiveBoundaryRejectsOldButtons() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, attention = tasks.attention
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        try seedAttention(fixture)
        try #require(fixture.command("/pending filters upcoming"))
        await attention.work?.value
        let row = try #require(attention.rows.first)
        #expect(attention.complete && attention.rows.count == 1 && row.match.plan && row.match.deadline)
        try #require(workspace.invokeAttention(.select, input: .init(item: row.item, source: workspace.attentionSource)))
        let source = workspace.attentionSource
        clock.now = try todayFixtureDate("2026-03-08T01:00:00Z")
        #expect(!attention.currentEnvironment)
        #expect(!workspace.invokeAttention(.complete, input: .init(item: row.item, source: source)))
        #expect(!fixture.command("/task complete @current"))
        workspace.observeAttention()
        await attention.work?.value
        let current = try #require(attention.rows.first)
        #expect(current.item.reference == row.item.reference && current.match.deadline && !current.match.plan)
        let stored = try fixture.task.store.readTask(row.item.reference)
        #expect(stored?.occurrence.state == .pending)
        #expect(tasks.today.context == nil && tasks.calendar.context == nil && tasks.quadrant.context == nil)
    }

    @Test func latestScopeOnlyPublishesAfterTheOriginalReadAndPreservesLaterInput() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        let gate = CoreSearchBarrier(); defer { gate.release() }
        port.hold(gate)
        tasks.commandDraft = "/pending show"
        try #require(tasks.submitCommand())
        try await gate.wait()
        try tasks.attention.read(.init(lane: .deadlineOverdue))
        clock.now = try todayFixtureDate("2026-03-07T23:55:00Z")
        try tasks.attention.read(.init(lane: .upcoming, upcomingDays: 14))
        #expect(port.requestedAttention.map(\.lane) == [.planPassed])
        tasks.commandDraft = "/record create Later"
        let pending = tasks.attention.work
        gate.release()
        await pending?.value
        #expect(port.requestedAttention.map(\.lane) == [.planPassed, .upcoming])
        #expect(tasks.attention.complete && tasks.attention.query?.today.day == 7 && tasks.attention.query?.upcomingEnd.day == 21)
        #expect(tasks.commandDraft == "/record create Later")
    }

    @Test func aHeldCommandRetypedInTheSameWindowSettlesItsScopeWithoutClearingInput() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        let gate = CoreSearchBarrier(); defer { gate.release() }
        port.hold(gate)
        let original = "/pending filters upcoming --days 14"
        tasks.commandDraft = original
        let launched = tasks.submitCommand()
        try #require(launched)
        try await gate.wait()
        tasks.commandDraft = original
        let waiting = tasks.attention.work
        gate.release()
        await waiting?.value
        #expect(workspace.navigation.selectedTab == .pending && tasks.attention.complete)
        #expect(port.requestedAttention.map(\.lane) == [.upcoming, .upcoming] && tasks.commandDraft == original)
    }

    @Test func clearingSelectionDuringARefreshDoesNotDiscardItsPage() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        tasks.commandDraft = "/task create Old --plan-start 2026-03-07T13:00:00Z --plan-end 2026-03-07T14:00:00Z --plan-zone UTC"
        try #require(tasks.submitCommand())
        tasks.commandDraft = "/pending show"
        try #require(tasks.submitCommand())
        await tasks.attention.work?.value
        let row = try #require(tasks.attention.rows.first)
        try #require(workspace.invokeAttention(.select, input: .init(item: row.item, source: workspace.attentionSource)))
        let gate = CoreSearchBarrier(); defer { gate.release() }
        port.hold(gate)
        try #require(workspace.invokeAttention(.refresh, input: .init(source: workspace.attentionSource)))
        try await gate.wait()
        try #require(workspace.invokeAttention(.clearSelection, input: .init(source: workspace.attentionSource)))
        tasks.commandDraft = "/record create Later"
        let waiting = tasks.attention.work
        gate.release()
        await waiting?.value
        #expect(tasks.attention.complete && tasks.attention.rows == [row])
        #expect(tasks.attention.occurrence == nil && tasks.commandDraft == "/record create Later")
    }
}

@MainActor func seedAttention(_ fixture: CoreCalendarFixture) throws {
    let upcoming = "/task create Soon --plan-start 2026-03-08T01:00:00Z --plan-end 2026-03-08T02:00:00Z --plan-zone UTC"
        + " --deadline-at 2026-03-08T03:00:00Z"
    let old = "/task create Old --plan-start 2026-03-07T13:00:00Z --plan-end 2026-03-07T14:00:00Z --plan-zone UTC"
    try #require(fixture.command(upcoming))
    try #require(fixture.command(old))
    let series = "/task create Visit --repeat daily --repeat-from 2026-03-06 --repeat-until 2026-03-08"
        + " --repeat-zone UTC --repeat-plan all-day"
    try #require(fixture.command(series))
}
