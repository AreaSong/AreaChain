import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.tags(.backgroundWindow)) @MainActor
struct CoreDashboardWorkspaceTests {
    @Test func drillHoldsOriginalDateAcrossMidnightAndBackPreservesDraft() async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard
        let clock = try CoreTodayFixtureClock()
        clock.attach(workspace.tasks.today)
        clock.now = try todayFixtureDate("2026-03-08T23:55:00Z")
        let reference = try seedDashboardCompletion(fixture)
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        let day = try CivilDate(year: 2026, month: 3, day: 8)
        #expect(dashboard.snapshot?.count(.completion(day)) == 1)
        try #require(fixture.command("/dashboard drill completion --day 2026-03-08"))
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .completion(day))
        #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        try #require(fixture.command("/dashboard open \"Dashboard sample\""))
        let draft = try #require(workspace.tasks.activeSharedDraft)
        draft.title = "Unsubmitted local text"
        let job = try #require(workspace.currentDashboardReturn)
        clock.now = try todayFixtureDate("2026-03-09T00:05:00Z")
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: job.id)))
        await awaitDashboard(dashboard)
        let newDay = try CivilDate(year: 2026, month: 3, day: 9)
        #expect(dashboard.snapshot?.anchor.query.today == newDay)
        #expect(dashboard.drill?.metric == .completion(day))
        #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        try #require(fixture.command("/dashboard open \"Dashboard sample\""))
        #expect(workspace.tasks.activeSharedDraft === draft)
        #expect(draft.title == "Unsubmitted local text")
        let stored = try fixture.task.store.readTask(reference)
        #expect(stored?.definition.title == "Dashboard sample")
    }

    @Test func laterInputKeepsTheDrillAndAChangedZoneRejectsAnOldResponse() async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard, clock = try CoreTodayFixtureClock()
        clock.attach(workspace.tasks.today)
        clock.now = try todayFixtureDate("2026-03-09T00:05:00Z")
        let reader = PausingDashboardPort(fixture.task.store)
        workspace.installDashboard(reader)
        let reference = try seedDashboardCompletion(fixture)
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)

        reader.blockNextDrill()
        try #require(fixture.command("/dashboard drill completion --day 2026-03-08"))
        try #require(await reader.waitUntilEntered())
        workspace.tasks.commandBuffer.prefillCommand("/dashboard refresh")
        reader.release()
        await awaitDashboard(dashboard)
        let day = try CivilDate(year: 2026, month: 3, day: 8)
        #expect(dashboard.drill?.metric == .completion(day))
        #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        #expect(workspace.tasks.commandDraft == "/dashboard refresh")

        reader.blockNextDrill()
        try #require(fixture.command("/dashboard drill completion --day 2026-03-08"))
        try #require(await reader.waitUntilEntered())
        let old = dashboard.work
        try #require(fixture.command("/总览 打开 --zone America/Los_Angeles"))
        reader.release()
        await old?.value
        await awaitDashboard(dashboard)
        #expect(dashboard.drill == nil)
        #expect(dashboard.snapshot?.anchor.query.zone.identifier == "America/Los_Angeles")
        #expect(dashboard.snapshot?.anchor.query.today.day == 8)
    }

    @Test func aDelayedMorePageAppendsWithoutConsumingLaterInput() async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard, clock = try CoreTodayFixtureClock()
        clock.attach(workspace.tasks.today)
        let reader = PausingDashboardPort(fixture.task.store)
        workspace.installDashboard(reader)
        try seedSeries(in: fixture)
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        try #require(fixture.command("/dashboard drill today"))
        await awaitDashboard(dashboard)
        let first = dashboard.rows.map(\.identity)
        #expect(first.count == 30 && dashboard.next != nil)
        reader.blockNextDrill()
        try #require(fixture.command("/dashboard more"))
        try #require(await reader.waitUntilEntered())
        workspace.tasks.commandBuffer.prefillCommand("/dashboard refresh")
        reader.release()
        await awaitDashboard(dashboard)
        let all = dashboard.rows.map(\.identity)
        #expect(all.starts(with: first) && Set(all).count == 35 && dashboard.next == nil)
        #expect(workspace.tasks.commandDraft == "/dashboard refresh")
    }

    @Test func definitionAndTagDetailsReturnToTheirOriginalMetricsAndRejectRecycledRestoredRows() async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard, clock = try CoreTodayFixtureClock()
        clock.attach(workspace.tasks.today)
        let item = try seedDashboardCompletion(fixture)
        let original = try seedDistributionTag(item, in: fixture)
        try #require(fixture.command("/task create Series --repeat daily --repeat-from 2026-03-11 --repeat-zone UTC --repeat-plan all-day"))
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        try #require(fixture.command("/dashboard drill enabled-rules"))
        await awaitDashboard(dashboard)
        try #require(fixture.command("/dashboard open Series"))
        let draft = try #require(workspace.tasks.activeSharedDraft)
        draft.title = "Unsaved series"
        let ruleBack = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: ruleBack.id)))
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .distribution(.enabledRules))
        try #require(fixture.command("/dashboard open Series"))
        #expect(workspace.tasks.activeSharedDraft === draft && draft.isDirty)
        let secondBack = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: secondBack.id)))
        await awaitDashboard(dashboard)
        try await verifyDashboardTag(original, fixture: fixture, item: item)
    }

    private func verifyDashboardTag(_ tag: LibraryTag, fixture: CoreCalendarFixture, item: OccurrenceRef) async throws {
        let workspace = fixture.workspace, dashboard = workspace.dashboard, tags = try #require(workspace.tags)
        try #require(fixture.command("/dashboard drill matching-tags"))
        await awaitDashboard(dashboard)
        #expect(dashboard.rows == [.tag(tag)])
        try #require(fixture.command("/dashboard open Focus"))
        #expect(workspace.navigation.selectedTab == .tags && tags.current == tag)
        tags.renameNames[tag.reference.object] = "Unsaved tag"
        let back = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: back.id)))
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .distribution(.matchingTags))
        #expect(tags.renameNames[tag.reference.object] == "Unsaved tag")
        let row = try #require(dashboard.rows.first)
        let retired = try changeDistributionTag(tag, recycled: true, in: fixture)
        _ = try changeDistributionTag(retired, recycled: false, in: fixture)
        #expect(!workspace.invokeDashboard(.open, input: .init(source: workspace.dashboardSource, row: row)))
        #expect(workspace.navigation.selectedTab == .dashboard)

        let delayed = PausingDashboardPort(fixture.task.store)
        workspace.installDashboard(delayed)
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        delayed.blockNextDrill()
        try #require(fixture.command("/总览 查看明细 tag --tag Focus --status completed"))
        try #require(await delayed.waitUntilEntered())
        workspace.tasks.commandBuffer.prefillCommand("/dashboard refresh")
        delayed.release()
        await awaitDashboard(dashboard)
        #expect(dashboard.rows.map(\.identity) == [.execution(item)])
        #expect(dashboard.drill?.metric == .distribution(.tag(tag.reference.object, .completed)))
        #expect(workspace.tasks.commandDraft == "/dashboard refresh")
    }

    private func seedDistributionTag(_ occurrence: OccurrenceRef, in fixture: CoreCalendarFixture) throws -> LibraryTag {
        let object = ObjectRef(library: fixture.task.library, object: .fresh())
        let tag = try LibraryTag(reference: .init(object: object, revision: .fresh()), name: "Focus")
        let edge = TagMembership(tag: object, member: .init(object: occurrence.task, kind: .task),
            id: .fresh(), revision: .fresh(), isLinked: true)
        let edit = TagMembershipEdit(tag: tag.reference, expectedRevision: nil, proposed: edge)
        guard case .committed = try fixture.task.store.commitTag(.init(reference: fixture.task.request(), mutation: .create(tag))),
              case .committed = try fixture.task.store.commitTag(.init(reference: fixture.task.request(), mutation: .membership(edit))) else {
            throw TaskPersistenceError.unavailable
        }
        return tag
    }

    private func changeDistributionTag(_ tag: LibraryTag, recycled: Bool, in fixture: CoreCalendarFixture) throws -> LibraryTag {
        let edit = try TagLifecycleEdit(expected: tag.reference, newRevision: .fresh(), isRecycled: recycled,
            effectiveAt: Instant(todayFixtureDate("2026-03-08T00:05:00Z")))
        guard case .committed(let receipt) = try fixture.task.store.commitTag(
            .init(reference: fixture.task.request(), mutation: .lifecycle(edit))) else { throw TaskPersistenceError.unavailable }
        return receipt.output.tag
    }

    private func seedSeries(in fixture: CoreCalendarFixture) throws {
        let anchor = try Instant(todayFixtureDate("2026-03-08T00:00:00Z"))
        let end = try Instant(todayFixtureDate("2026-03-08T00:35:00Z"))
        let object = ObjectRef(library: fixture.task.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Many slots", kind: .repeating)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(), blocks: [])
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .elapsed(anchor: anchor, everySeconds: 60, timing: .point), endExclusive: .instant(end))
        let request = try TaskRecurrenceCreation(reference: fixture.task.request(), input: .init(definition: definition, document: document, rule: rule))
        guard case .committed = try fixture.task.store.createRecurringTask(request) else { throw TaskPersistenceError.unavailable }
    }

    @Test func recentResourceAndBookmarkReturnToExactTypeAndLateResourceDoesNotTakeOver() async throws {
        let fixture = try CoreTaskSessionFixture(directStore: true)
        defer { fixture.close() }
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        let assembly = try CoreWorkspaceAssembly(port: fixture.store, library: fixture.library, navigation: navigation)
        let resources = CoreResourceSession(port: fixture.store, library: fixture.library, commandBuffer: assembly.tasks.commandBuffer)
        let workspace = assembly.makeWorkspace(companions: .init(resources: resources))
        let dashboard = workspace.dashboard, clock = try CoreTodayFixtureClock()
        clock.attach(workspace.tasks.today)
        let values = try seedRecent(in: fixture, now: clock.now)
        try #require(dashboardCommand("/dashboard show --zone UTC", in: workspace))
        await awaitDashboard(dashboard)
        try #require(dashboardCommand("/dashboard drill resource", in: workspace))
        await awaitDashboard(dashboard)
        #expect(dashboard.rows.map(\.identity) == [.object(values.resource)])
        let row = try #require(dashboard.rows.first)
        try #require(workspace.invokeDashboard(.open, input: .init(source: workspace.dashboardSource, row: row)))
        let delayed = workspace.resourcePreviewWork
        workspace.tasks.commandBuffer.prefillCommand("/dashboard refresh")
        await delayed?.value
        #expect(workspace.resourcePreview == nil && navigation.selectedTab == .dashboard)
        #expect(workspace.tasks.commandDraft == "/dashboard refresh")

        try #require(dashboardCommand("/dashboard open \"Recent resource\"", in: workspace))
        await workspace.resourcePreviewWork?.value
        #expect(workspace.resourcePreview?.reference.object == values.resource)
        let resourceTicket = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: resourceTicket.id)))
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .recent(.resource))
        #expect(dashboard.rows.map(\.identity) == [.object(values.resource)])

        try #require(dashboardCommand("/dashboard drill bookmark", in: workspace))
        await awaitDashboard(dashboard)
        try #require(dashboardCommand("/dashboard open \"Recent bookmark\"", in: workspace))
        #expect(navigation.selectedTab == .bookmarks && workspace.bookmarks?.editing == values.bookmark)
        let bookmarkTicket = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: bookmarkTicket.id)))
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .recent(.bookmark))
        #expect(dashboard.rows.map(\.identity) == [.object(values.bookmark)])
        try await verifyRecord(values.record, in: workspace)
    }

    private func verifyRecord(_ record: ObjectRef, in workspace: CoreWorkspaceSession) async throws {
        try #require(dashboardCommand("/dashboard drill record", in: workspace))
        await awaitDashboard(workspace.dashboard)
        #expect(workspace.dashboard.rows.map(\.identity) == [.object(record)])
        try #require(dashboardCommand("/dashboard open \"Recent record\"", in: workspace))
        #expect(workspace.navigation.selectedTab == .diary && workspace.records.editing == record)
        let ticket = try #require(workspace.currentDashboardReturn)
        try #require(workspace.invokeDashboard(.back, input: .init(returnID: ticket.id)))
        await awaitDashboard(workspace.dashboard)
        #expect(workspace.dashboard.drill?.metric == .recent(.record))
        #expect(workspace.dashboard.rows.map(\.identity) == [.object(record)])
    }

    private func seedRecent(in fixture: CoreTaskSessionFixture, now: Date) throws
        -> (resource: ObjectRef, bookmark: ObjectRef, record: ObjectRef) {
        let time = try Instant(now), resource = ObjectRef(library: fixture.library, object: .fresh())
        let request = fixture.request()
        let content = try fixture.store.stageResource(.init(request: request, version: .init(object: resource, contentRevision: .fresh()),
            filename: "recent.txt", mediaType: "text/plain", data: Data("A synthetic resource".utf8)))
        let metadata = try ResourceMetadata(reference: .init(object: resource, revision: .fresh()), name: "Recent resource",
            notes: "", createdAt: time, modifiedAt: time)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        let bookmark = ObjectRef(library: fixture.library, object: .fresh())
        let link = try BookmarkSnapshot(reference: .init(object: bookmark, revision: .fresh()), url: "https://example.test/recent",
            title: "Recent bookmark", notes: "", createdAt: time, modifiedAt: time)
        guard case .committed = try fixture.store.commitResource(.init(reference: request, mutation: .create(snapshot))),
              case .committed = try fixture.store.commitBookmark(.init(reference: fixture.request(), mutation: .create(link))) else {
            throw TaskPersistenceError.unavailable
        }
        let record = ObjectRef(library: fixture.library, object: .fresh())
        let recordMetadata = try RecordMetadata(reference: .init(object: record, revision: .fresh()), title: "Recent record",
            day: .init(year: 2025, month: 1, day: 1), createdAt: time, modifiedAt: time)
        let document = try ContentDocument(owner: .init(object: record, kind: .record), revision: .fresh(), blocks: [])
        let recordSnapshot = try RecordAggregateSnapshot(metadata: recordMetadata, document: document)
        guard case .committed = try fixture.store.commitRecord(.init(reference: fixture.request(), mutation: .create(recordSnapshot))) else {
            throw TaskPersistenceError.unavailable
        }
        return (resource, bookmark, record)
    }

    private func dashboardCommand(_ value: String, in workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.tasks.submitCommand()
    }

    @Test func dashboardRestartsFromNewObservationAfterReturningToTheTab() async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard
        let clock = try CoreTodayFixtureClock(); clock.attach(workspace.tasks.today)
        clock.now = try todayFixtureDate("2026-03-08T23:00:00Z")
        let reference = try seedDashboardCompletion(fixture)
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        let old = try #require(dashboard.snapshot?.anchor)
        workspace.navigation.selectedTab = .allItems
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let observedTask = try external.readTask(reference)
        let completed = try #require(observedTask)
        let observed = try Instant(clock.now)
        let reopen = TaskAggregateStateEdit(reference: reference, command: .reopen,
            context: .init(expectedRevision: completed.occurrence.revision, newRevision: .fresh()),
            fact: .init(occurredAt: .known(observed), recordedAt: observed, source: .user))
        guard case .committed = try external.commit(.init(reference: fixture.task.request(), mutation: .state(reopen))) else {
            Issue.record("Expected reopening"); return
        }
        workspace.navigation.selectedTab = .dashboard
        dashboard.observe(workspace, force: false)
        await awaitDashboard(dashboard)
        #expect(dashboard.snapshot?.anchor != old)
        #expect(dashboard.snapshot?.count(.completion(nil)) == 0)
    }
}

@MainActor
func seedDashboardCompletion(_ fixture: CoreCalendarFixture) throws -> OccurrenceRef {
    try #require(fixture.command("/task create \"Dashboard sample\" --plan-start 2026-03-07T09:00:00Z --plan-end 2026-03-07T10:00:00Z --plan-zone UTC"))
    let value = try fixture.workspace.tasks.readTarget(.name("Dashboard sample"))
    let timestamp = try Instant(todayFixtureDate("2026-03-08T00:00:00Z"))
    let change = TaskAggregateStateEdit(reference: value.occurrence.reference, command: .complete,
        context: .init(expectedRevision: value.occurrence.revision, newRevision: .fresh()),
        fact: .init(occurredAt: .known(timestamp), recordedAt: timestamp, source: .user))
    guard case .committed(let receipt) = try fixture.task.store.commit(.init(reference: fixture.task.request(), mutation: .state(change))) else {
        throw TaskPersistenceError.unavailable
    }
    return receipt.output.occurrence.reference
}

@MainActor
func awaitDashboard(_ session: CoreDashboardSession) async {
    while let work = session.work { await work.value }
}

private final class PausingDashboardPort: DashboardReadingPort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var pauses = false
    private let entered = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)

    init(_ store: TemporaryTaskStore) { self.store = store }

    func blockNextDrill() { lock.withLock { pauses = true } }
    func waitUntilEntered() async -> Bool {
        await withCheckedContinuation { result in
            DispatchQueue.global().async { result.resume(returning: self.entered.wait(timeout: .now() + 5) == .success) }
        }
    }
    func release() { gate.signal() }

    func scanDashboard(_ query: DashboardQuery, after: DashboardScanCursor?,
                       cancellation: ContentSearchCancellation) throws -> DashboardScan {
        try store.scanDashboard(query, after: after, cancellation: cancellation)
    }

    func drillDashboard(_ drill: DashboardDrill, limit: Int, after: DashboardDrillCursor?,
                        cancellation: ContentSearchCancellation) throws -> DashboardDrillPage {
        let page = try store.drillDashboard(drill, limit: limit, after: after, cancellation: cancellation)
        let shouldPause = lock.withLock {
            let requested = pauses
            pauses = false
            return requested
        }
        if shouldPause {
            entered.signal()
            _ = gate.wait(timeout: .now() + 5)
        }
        return page
    }

    func checkDashboard(_ anchor: DashboardReadAnchor, cancellation: ContentSearchCancellation) throws {
        try store.checkDashboard(anchor, cancellation: cancellation)
    }
}
