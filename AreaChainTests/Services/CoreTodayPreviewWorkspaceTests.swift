import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTodayPreviewWorkspaceTests {
    @Test func heldMainRefreshAndTwoSiblingReadsAllPublishWithoutAcknowledgingLaterInput() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let (workspace, port) = try blockedWorkspace(fixture)
        let tasks = workspace.tasks, preview = tasks.todayPreviews
        try #require(submit("/today show", through: tasks))
        await tasks.today.work?.value
        #expect(tasks.today.isComplete && preview.expanded.isEmpty)
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        port.hold(barrier)
        try #require(submit("/today refresh", through: tasks))
        try await barrier.wait()
        try #require(submit("/today yesterday show", through: tasks))
        try #require(submit("/today upcoming show", through: tasks))
        #expect(port.requested.map { $0.dates.start.day } == [8, 8] && port.requestedAttention.isEmpty)
        tasks.commandDraft = "/record create Later"
        let waiting = preview.upcoming.work
        barrier.release()
        await waiting?.value
        #expect(port.requested.map { $0.dates.start.day } == [8, 8, 7])
        #expect(port.requestedAttention.map(\.lane) == [.upcoming])
        #expect(tasks.today.isComplete && preview.yesterday.isComplete && preview.upcoming.complete)
        #expect(tasks.commandDraft == "/record create Later")
        #expect(tasks.attention.query == nil && tasks.attention.scope.lane == .planPassed)
    }

    @Test func collapseRetiresOnlyItsOwnReadAndTheOtherPreviewStillArrives() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let (workspace, port) = try blockedWorkspace(fixture)
        let tasks = workspace.tasks, preview = tasks.todayPreviews
        try #require(submit("/today show", through: tasks))
        await tasks.today.work?.value
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        port.hold(barrier)
        try #require(submit("/today yesterday show", through: tasks))
        try await barrier.wait()
        let stale = workspace.todayPreviewSource(.yesterday)
        try #require(submit("/today upcoming show", through: tasks))
        try #require(submit("/today yesterday collapse", through: tasks))
        let waiting = preview.upcoming.work
        barrier.release()
        await waiting?.value
        #expect(preview.expanded == [.upcoming] && preview.yesterday.range == nil)
        #expect(preview.upcoming.complete && tasks.today.isComplete)
        #expect(!workspace.invokeTodayPreview(.yesterday, .more, input: .init(source: stale)))
        #expect(port.requested.map { $0.dates.start.day } == [8, 7] && port.requestedAttention.count == 1)
    }

    @Test func departureAndSameDayReturnEnqueueNewJobInsteadOfAcceptingTheOldTabTicket() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let (workspace, port) = try blockedWorkspace(fixture)
        let tasks = workspace.tasks
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        port.hold(barrier)
        try #require(submit("/today show", through: tasks))
        try await barrier.wait()
        let old = workspace.todaySource
        workspace.navigation.selectedTab = .calendar
        workspace.navigation.selectedTab = .today
        workspace.observeToday()
        #expect(workspace.todaySource.tab != old.tab && tasks.today.hasCurrentRead && tasks.today.range == nil)
        tasks.commandDraft = "/record create After return"
        let waiting = tasks.today.work
        barrier.release()
        await waiting?.value
        #expect(port.requested.map { $0.dates.start.day } == [8, 8] && tasks.today.isComplete)
        #expect(!workspace.invokeToday(.refresh, input: .init(source: old)))
        #expect(tasks.commandDraft == "/record create After return")
    }

    @Test func sameOccurrenceAcrossSectionsKeepsOriginalDraftAndCompletesOnlyOnce() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, preview = tasks.todayPreviews
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        try seedTodayPreviews(fixture)
        try #require(fixture.command("/today yesterday show"))
        await preview.yesterday.work?.value
        try #require(fixture.command("/today upcoming show"))
        await preview.upcoming.work?.value
        let overnight = try #require(preview.rows(in: .yesterday).first { $0.definition.title == "Overnight" })
        #expect(tasks.today.item(overnight.reference) == overnight)
        let reasons = try #require(preview.upcoming.rows.first { $0.item.definition.title == "Future" })
        #expect(reasons.match.plan && reasons.match.deadline && preview.upcoming.scope.upcomingDays == 7)
        #expect(preview.upcoming.rows.filter { $0.item.reference == overnight.reference }.count == 1)
        #expect(preview.upcoming.rows.filter { $0.item.definition.kind == .repeating }.count == 2)
        let ref = overnight.reference
        let token = "occ:\(ref.task.library.rawValue)/\(ref.task.object.rawValue)/\(ref.occurrence.rawValue)"
        try #require(fixture.command("/today upcoming select " + token))
        try #require(fixture.command("/task open @current"))
        let ticket = try #require(workspace.todayPreviewReturnID(.upcoming))
        let draft = try #require(tasks.activeSharedDraft)
        draft.title = "Unsubmitted title"
        try #require(fixture.command("/today upcoming back"))
        await preview.upcoming.work?.value
        #expect(preview.focused == .upcoming && preview.upcoming.occurrence == ref)
        #expect(!workspace.invokeTodayPreview(.upcoming, .back, input: .init(returnID: ticket)))
        try #require(fixture.command("/task complete @current"))
        await Task.yield()
        await tasks.today.work?.value
        #expect(try fixture.task.store.readTask(ref)?.occurrence.state == .completed)
        #expect(tasks.today.item(ref)?.planBrowseState == .completed)
        #expect(preview.yesterday.item(ref) == nil && preview.upcoming.item(ref) == nil)
        #expect(tasks.activeSharedDraft === draft && draft.title == "Unsubmitted title")
        #expect(tasks.attention.query == nil)
    }

    @Test func emptyFirstPagesContinueInEachPreviewAndExpiredActionsCannotUseOldRows() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, preview = tasks.todayPreviews
        let clock = try CoreTodayFixtureClock(); clock.attach(tasks.today)
        for index in 0..<512 {
            let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": "Unscheduled \(index)"],
                item: nil, library: fixture.task.library)
            guard case .committed = try fixture.task.store.commit(.init(reference: fixture.task.request(), mutation: mutation)) else {
                Issue.record("Expected a stored task"); return
            }
        }
        let rule = "/task create Visit --repeat daily --repeat-from 2026-03-07 --repeat-until 2026-03-10"
            + " --repeat-zone UTC --repeat-plan all-day"
        try #require(fixture.command(rule))
        for kind in CoreTodayPreviewKind.allCases {
            try #require(fixture.command("/today \(kind.rawValue) show"))
            await preview.yesterday.work?.value
            await preview.upcoming.work?.value
            #expect(preview.rows(in: kind).isEmpty && preview.cursor(in: kind) != nil)
            let next = try #require(preview.cursor(in: kind))
            try #require(workspace.invokeTodayPreview(kind, .more, input: .init(source: workspace.todayPreviewSource(kind), cursor: next)))
            await preview.yesterday.work?.value
            await preview.upcoming.work?.value
            #expect(preview.rows(in: kind).count == 1 && preview.cursor(in: kind) == nil)
        }
        let previous = try #require(preview.rows(in: .yesterday).first)
        let future = try #require(preview.rows(in: .upcoming).first)
        clock.now = try todayFixtureDate("2026-03-09T00:00:00Z")
        #expect(!workspace.invokeTodayPreview(.yesterday, .complete, input: .init(item: previous)))
        #expect(!workspace.invokeTodayPreview(.upcoming, .complete, input: .init(item: future)))
        #expect(try fixture.task.store.readTask(previous.reference) == nil)
        #expect(try fixture.task.store.readTask(future.reference) == nil)
    }

    private func blockedWorkspace(_ fixture: CoreTaskSessionFixture) throws -> (CoreWorkspaceSession, BlockingCalendarPort) {
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try CoreTodayFixtureClock().attach(tasks.today)
        return (workspace, port)
    }

    private func submit(_ value: String, through tasks: CoreTaskSession) -> Bool {
        tasks.commandDraft = value
        return tasks.submitCommand()
    }
}

@MainActor func seedTodayPreviews(_ fixture: CoreCalendarFixture) throws {
    let overnight = "/task create Overnight --plan-start 2026-03-07T22:00:00Z --plan-end 2026-03-08T01:00:00Z --plan-zone UTC"
        + " --deadline-at 2026-03-08T02:00:00Z"
    let future = "/task create Future --plan-start 2026-03-09T09:00:00Z --plan-end 2026-03-09T10:00:00Z --plan-zone UTC"
        + " --deadline-at 2026-03-09T12:00:00Z"
    let repeatRule = "/task create Review --repeat daily --repeat-from 2026-03-07 --repeat-until 2026-03-11"
        + " --repeat-zone UTC --repeat-plan all-day"
    for command in [overnight, future, repeatRule] { try #require(fixture.command(command)) }
}
