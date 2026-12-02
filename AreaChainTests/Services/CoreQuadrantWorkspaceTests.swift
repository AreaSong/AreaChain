import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreQuadrantWorkspaceTests {
    @Test func claimedDropSurvivesSourceEndAndChangesOneDefinitionWithoutWritingOccurrences() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace, lane = workspace.tasks.quadrant
        let first = try #require(rows.first)
        let before = try f.task.store.readTaskDefinitionContent(.definition(first.reference.task))
        let source = workspace.quadrantSource, mount = UUID()
        let offering = workspace.beginQuadrantDrag(first, source: source, mount: mount)
        let drag = try #require(offering)
        let loaded = CoreSearchBarrier(); defer { loaded.release() }
        let provider = providerFor(drag.bytes, blockedBy: loaded)
        try #require(workspace.receiveQuadrantDrop([provider], priority: .importantAndUrgent, source: source, mount: mount))
        try await loaded.wait()
        workspace.endQuadrantDrag(drag.token)
        #expect(workspace.tasks.quadrantDrag?.claim != nil)
        #expect(workspace.beginQuadrantDrag(first, source: source, mount: mount) == nil)
        #expect(!workspace.receiveQuadrantDrop([provider], priority: .importantAndUrgent, source: source, mount: mount))
        loaded.release()
        try await settleDrop(workspace)
        let moved = try f.task.store.readTaskDefinitionContent(.definition(first.reference.task))
        #expect(moved.definition.priority == .importantAndUrgent && moved.document == before.document)
        #expect(lane.dayRows().scheduled.filter { $0.reference.task == first.reference.task }.allSatisfy { $0.quadrantSlot == .importantUrgent })
        for row in rows {
            let execution = try f.task.store.readTask(row.reference)
            #expect(execution == nil)
        }
        let history = try f.task.store.readBusinessHistory()
        #expect(history.events.filter { $0.priority == .importantAndUrgent }.count == 1)

        try #require(f.command("/undo")); await workspace.businessHistory?.work?.value
        await Task.yield(); await lane.work?.value
        let restored = try f.task.store.readTaskDefinitionContent(.definition(first.reference.task))
        #expect(restored.definition.priority == .unmarked)
        try #require(f.command("/redo")); await workspace.businessHistory?.work?.value
        await Task.yield(); await lane.work?.value
        let afterRedo = try #require(lane.item(first.reference))
        try #require(workspace.invokeQuadrant(.select, input: .init(item: afterRedo, source: workspace.quadrantSource)))
        try #require(f.command("/task complete @current"))
        await Task.yield(); await lane.work?.value
        let completed = try workspace.tasks.readTarget(.occurrence(first.reference))
        #expect(completed.occurrence.state == .completed && completed.occurrence.timing.plan == first.plan)
        #expect(lane.item(first.reference) == nil)
        let other = try #require(rows.last)
        let otherExecution = try f.task.store.readTask(other.reference)
        #expect(lane.item(other.reference) != nil && otherExecution == nil)
    }

    @Test func canceledAndWrongScopeTokensOrSameTextRetypingCannotWritePriority() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace
        let row = try #require(rows.first)
        let source = workspace.quadrantSource, mount = UUID()
        let canceled = try #require(workspace.beginQuadrantDrag(row, source: source, mount: mount))
        workspace.endQuadrantDrag(canceled.token)
        #expect(!workspace.receiveQuadrantDrop([providerFor(canceled.bytes)], priority: .urgent, source: source, mount: mount))
        let foreign = try CoreCalendarFixture(); defer { foreign.close() }
        _ = try await seedQuadrants(foreign)
        let local = try #require(workspace.beginQuadrantDrag(row, source: source, mount: mount))
        let provider = providerFor(local.bytes)
        #expect(!foreign.workspace.receiveQuadrantDrop([provider], priority: .urgent, source: foreign.workspace.quadrantSource, mount: mount))
        #expect(!workspace.receiveQuadrantDrop([provider, provider], priority: .urgent, source: source, mount: mount))
        workspace.endQuadrantDrag(local.token)

        workspace.tasks.commandDraft = "/record create Usable"
        let draggedSource = workspace.quadrantSource
        let delayed = try #require(workspace.beginQuadrantDrag(row, source: draggedSource, mount: mount))
        let gate = CoreSearchBarrier(); defer { gate.release() }
        try #require(workspace.receiveQuadrantDrop([providerFor(delayed.bytes, blockedBy: gate)], priority: .urgent,
            source: draggedSource, mount: mount))
        try await gate.wait()
        workspace.tasks.commandDraft = "/record create Usable"
        #expect(workspace.beginQuadrantDrag(row, source: workspace.quadrantSource, mount: mount) == nil)
        workspace.endQuadrantDrag(delayed.token)
        gate.release()
        try await settleDrop(workspace)
        #expect(workspace.tasks.commandDraft == "/record create Usable")
        let current = try f.task.store.readTaskDefinitionContent(.definition(row.reference.task))
        #expect(current.definition.priority == .unmarked)
        let execution = try f.task.store.readTask(row.reference)
        #expect(execution == nil)
    }

    @Test func twoMountsOnOneWorkspaceCannotExchangeDragOrReviveARetiredMount() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace
        let row = try #require(rows.first)
        let first = UUID(), second = UUID(), source = workspace.quadrantSource
        let drag = try #require(workspace.beginQuadrantDrag(row, source: source, mount: first))
        let blocked = CoreSearchBarrier(); defer { blocked.release() }
        let delayed = providerFor(drag.bytes, blockedBy: blocked)
        #expect(!workspace.receiveQuadrantDrop([delayed], priority: .urgent, source: source, mount: second))
        try #require(workspace.receiveQuadrantDrop([delayed], priority: .urgent, source: source, mount: first))
        try await blocked.wait()
        workspace.retireQuadrantDrag(mount: second)
        #expect(workspace.tasks.quadrantDrag?.token == drag.token)
        workspace.retireQuadrantDrag(mount: first)
        let replacement = try #require(workspace.beginQuadrantDrag(row, source: source, mount: second))
        blocked.release()
        #expect(!workspace.receiveQuadrantDrop([providerFor(drag.bytes)], priority: .urgent, source: source, mount: first))
        let payload = providerFor(replacement.bytes)
        try #require(workspace.receiveQuadrantDrop([payload], priority: .important, source: source, mount: second))
        try await settleDrop(workspace)
        let actual = try f.task.store.readTaskDefinitionContent(.definition(row.reference.task))
        #expect(actual.definition.priority == .important)
        let history = try f.task.store.readBusinessHistory()
        #expect(history.events.allSatisfy { $0.priority != .urgent })
    }

    enum Change: CaseIterable { case definition, rule, lifecycle, draft }
    @Test(arguments: Change.allCases)
    func staleOrDirtyVisibleOccurrenceCannotMoveItsDefinition(change: Change) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace
        let other = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? other.close() }
        let item = try #require(rows.first)
        let original = try other.readTaskDefinitionContent(.definition(item.reference.task))
        try await changed(change, item: item, original: original, through: f, other: other)
        let current = workspace.quadrantSource
        #expect(!workspace.invokeQuadrant(.move, input: .init(item: item, priority: .urgent, source: current)))
        if change != .lifecycle {
            let status = try other.readTaskDefinitionContent(.definition(item.reference.task))
            #expect(status.definition.priority == original.definition.priority)
        }
        let execution = try other.readTask(item.reference)
        #expect(execution == nil)
        if change == .draft { #expect(workspace.tasks.activeSharedDraft?.title == "Unsaved") }
    }

    @Test(arguments: [false, true])
    func repeatingPriorityRechecksTheExecutionAfterReadingItsDefinition(recorded: Bool) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let originalRows = try await seedQuadrants(f)
        let target = try #require(originalRows.first)
        if recorded {
            try #require(f.workspace.invokeQuadrant(.select, input: .init(item: target, source: f.workspace.quadrantSource)))
            try #require(f.command("/task start @current"))
            await Task.yield(); await f.workspace.tasks.quadrant.work?.value
        }
        let observed = BlockingCalendarPort(f.task.store)
        let tasks = CoreTaskSession(port: observed, library: f.task.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.task.store, objects: f.task.store, search: f.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let other = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? other.close() }
        tasks.commandDraft = "/quadrant day 2026-03-08 --zone UTC"
        try #require(tasks.submitCommand()); await tasks.quadrant.work?.value
        let item = try #require(tasks.quadrant.item(target.reference))
        try armFinalReadChange(recorded: recorded, target: target.reference, through: f, other: other, observed: observed)
        #expect(!workspace.invokeQuadrant(.move, input: .init(item: item, priority: .urgent, source: workspace.quadrantSource)))
        let definition = try other.readTaskDefinitionContent(.definition(target.reference.task))
        #expect(definition.definition.priority == .unmarked)
        if recorded {
            let actual = try other.readTarget(.occurrence(target.reference))
            #expect(actual.occurrence.state == .completed)
        } else {
            let head = try other.readRecurringTask(.definition(target.reference.task))
            let execution = try other.readTask(target.reference)
            #expect(head.availability == .paused && execution == nil)
        }
    }

    private func armFinalReadChange(recorded: Bool, target: OccurrenceRef, through fixture: CoreCalendarFixture,
                                    other: TemporaryTaskStore, observed: BlockingCalendarPort) throws {
        if recorded {
            let physical = try other.readTarget(.occurrence(target))
            let at = try Instant(Date())
            let state = TaskAggregateStateEdit(reference: target, command: .complete,
                context: .init(expectedRevision: physical.occurrence.revision, newRevision: .fresh()),
                fact: .init(occurredAt: .known(at), recordedAt: at, source: .user))
            let request = LocalTaskRequest(reference: fixture.task.request(), mutation: .state(state))
            observed.afterDefinitionRead(1) {
                guard case .committed = try other.commit(request) else { throw CoreSearchFixtureError.unexpectedOutcome }
            }
        } else {
            let original = try other.readRecurringTask(.definition(target.task))
            let request = try CoreTaskRecurrenceInput.change(.pauseRepeat, head: original, fields: ["from-slot": "elapsed:0"])
            observed.afterDefinitionRead(1) {
                guard case .committed = try other.changeRecurringTask(request) else { throw CoreSearchFixtureError.unexpectedOutcome }
            }
        }
    }

    @Test(arguments: [false, true])
    func partialRangeDoesNotPretendOneSeenRowIsTheOnlyNameOrDefinition(nameTarget: Bool) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        try #require(f.command("/task create Collision --repeat elapsed --repeat-from 2026-03-08T01:00:00Z"
            + " --repeat-zone UTC --repeat-plan point --repeat-seconds 43200"))
        let count = nameTarget ? 100 : 99
        for index in 0..<count {
            let title = nameTarget && index == 0 ? "Collision" : "Filled \(index)"
            let fields = ["title": title, "plan-start": "2026-03-08T10:00:00Z",
                "plan-end": "2026-03-08T11:00:00Z", "plan-zone": "UTC"]
            let mutation = try CoreTaskRequests.mutation(.create, fields: fields, item: nil, library: f.task.library)
            guard case .committed = try f.task.store.commit(.init(reference: f.task.request(), mutation: mutation)) else {
                throw CoreSearchFixtureError.unexpectedOutcome
            }
        }
        try #require(f.command("/quadrant day 2026-03-08 --zone UTC"))
        let lane = f.workspace.tasks.quadrant
        await lane.work?.value
        let observed = lane.rows.filter { $0.definition.title == "Collision" }
        try #require(observed.count == 1 && lane.canExtend)
        let row = try #require(observed.first), task = row.reference.task
        let target = nameTarget ? "Collision" : "id:\(task.library.rawValue)/\(task.object.rawValue)"
        #expect(!f.command("/quadrant open " + target))
        let explicit = "occ:\(task.library.rawValue)/\(task.object.rawValue)/\(row.reference.occurrence.rawValue)"
        try #require(f.command("/quadrant select " + explicit))
        #expect(lane.occurrence == row.reference)
        try #require(f.command("/quadrant more")); await lane.work?.value
        #expect(lane.isComplete && lane.rows.filter { $0.definition.title == "Collision" }.count > 1)
        #expect(!f.command("/quadrant open " + target))
    }

    @Test func calendarAndQuadrantKeepIndependentDatesWithOneSharedPhysicalReader() async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let port = BlockingCalendarPort(f.store), tasks = CoreTaskSession(port: port, library: f.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let first = CoreSearchBarrier(); port.hold(first)
        defer { first.release() }
        tasks.commandDraft = "/calendar day 2026-03-08 --zone UTC"
        try #require(tasks.submitCommand()); try await first.wait()
        for date in ["2026-04-08", "2026-05-08"] {
            tasks.commandDraft = "/quadrant day \(date) --zone UTC"
            try #require(tasks.submitCommand())
        }
        #expect(port.requested.map { $0.dates.start.month } == [3])
        first.release()
        await tasks.quadrant.work?.value
        #expect(port.requested.map { $0.dates.start.month } == [3, 5])
        #expect(tasks.calendar.context?.day.month == 3 && tasks.calendar.range == nil)
        #expect(tasks.quadrant.context?.day.month == 5 && tasks.quadrant.range?.query.dates.start.day == 8)
        #expect(workspace.navigation.selectedTab == .quadrant && tasks.recurrence.range == nil && tasks.commandDraft.isEmpty)
    }

    @Test func confirmedRefreshKeepsTheDateUsableWhileTheUserStartsAnotherCommand() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        _ = try await seedQuadrants(f)
        let port = BlockingCalendarPort(f.task.store), tasks = CoreTaskSession(port: port, library: f.task.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.task.store, objects: f.task.store, search: f.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        tasks.commandDraft = "/quadrant day 2026-03-08 --zone UTC"
        try #require(tasks.submitCommand()); await tasks.quadrant.work?.value
        let row = try #require(tasks.quadrant.rows.first { $0.definition.kind == .repeating })
        let old = workspace.quadrantSource
        let held = CoreSearchBarrier(); port.hold(held)
        defer { held.release() }
        try #require(workspace.invokeQuadrant(.move, input: .init(item: row, priority: .important, source: old)))
        try await held.wait()
        tasks.commandDraft = "/record create Later"
        tasks.reportFeedback("core.tasks.ready")
        held.release()
        await tasks.quadrant.work?.value
        #expect(tasks.quadrant.isComplete && tasks.quadrant.item(row.reference)?.quadrantSlot == .important)
        #expect(tasks.commandDraft == "/record create Later" && tasks.messageKey == "core.tasks.ready")
        #expect(!workspace.invokeQuadrant(.move, input: .init(item: row, priority: .urgent, source: old)))
    }

    @Test func filteredDefinitionMoveRetiresOldDropAndClearsOnlyTheEvictedSelection() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let original = try await seedQuadrants(f), workspace = f.workspace, lane = workspace.tasks.quadrant
        try #require(f.command("/task filter --priority p4"))
        await lane.work?.value
        let first = try #require(lane.rows.first)
        try #require(workspace.invokeQuadrant(.open, input: .init(item: first, source: workspace.quadrantSource)))
        let draft = try #require(workspace.tasks.activeSharedDraft)
        let returned = try #require(workspace.currentQuadrantReturn)
        #expect(returned.filter.priority == .p4)
        try #require(f.command("/quadrant back"))
        await lane.work?.value
        #expect(lane.context == returned.context && lane.occurrence == first.reference)
        let row = try #require(lane.item(first.reference))
        let source = workspace.quadrantSource, mount = UUID()
        let drag = try #require(workspace.beginQuadrantDrag(row, source: source, mount: mount))
        let held = CoreSearchBarrier(); defer { held.release() }
        try #require(workspace.receiveQuadrantDrop([providerFor(drag.bytes, blockedBy: held)], priority: .urgent,
            source: source, mount: mount))
        try await held.wait()
        try #require(f.command("/task filter --priority p4 --reminders unset"))
        await lane.work?.value
        held.release()
        #expect(workspace.tasks.quadrantDrag == nil)
        #expect(!workspace.receiveQuadrantDrop([providerFor(drag.bytes)], priority: .urgent, source: source, mount: mount))

        let visible = try #require(lane.item(first.reference))
        try #require(workspace.invokeQuadrant(.move, input: .init(item: visible, priority: .important, source: workspace.quadrantSource)))
        await Task.yield(); await lane.work?.value
        #expect(lane.isComplete && lane.rows.isEmpty && lane.occurrence == nil)
        #expect(lane.range?.filter == .init(priority: .p4, reminders: .unset))
        let history = try f.task.store.readBusinessHistory()
        let effects = history.events.filter { $0.kind == .taskDefinitionEdit && $0.object == first.reference.task }
        #expect(effects.map(\.priority) == [.important] && effects.allSatisfy { $0.occurrence == nil })
        let after = try f.task.store.readTaskDefinitionContent(.definition(row.reference.task))
        #expect(after.document == draft.baseline.document)
        try #require(f.command("/task filter --priority p2"))
        await lane.work?.value
        let regrouped = lane.rows.filter { $0.reference.task == row.reference.task }
        #expect(Set(regrouped.map(\.reference)) == Set(original.map(\.reference)))
        #expect(regrouped.allSatisfy { $0.quadrantSlot == .important })
        for item in regrouped { #expect(try f.task.store.readTask(item.reference) == nil) }
    }

    @Test(arguments: [false, true])
    func unknownFilteredPriorityUsesTheOriginalRequestAndEvidence(savedBeforeReply: Bool) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        _ = try await seedQuadrants(f)
        let port = BlockingCalendarPort(f.task.store), tasks = CoreTaskSession(port: port, library: f.task.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: f.task.store, objects: f.task.store, search: f.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        tasks.commandDraft = "/quadrant day 2026-03-08 --zone UTC"
        try #require(tasks.submitCommand())
        tasks.commandDraft = "/task filter --priority p4"
        try #require(tasks.submitCommand())
        await tasks.quadrant.work?.value
        let row = try #require(tasks.quadrant.rows.first)
        let baseline = try tasks.definitions.read(.definition(row.reference.task), library: tasks.library)
        port.loseNextPriorityReply(saves: savedBeforeReply)
        #expect(!workspace.invokeQuadrant(.move, input: .init(item: row, priority: .important, source: workspace.quadrantSource)))
        let pending = try #require(port.filteredPriorityWrites.first)
        #expect(tasks.definitions.hasPending && pending.selection.reference == row.reference && pending.derived != nil)

        let draft = tasks.definitions.draft(baseline)
        draft.title = "Unsubmitted after an unknown result"
        tasks.commandDraft = "/record create Later"
        if !savedBeforeReply {
            #expect(!tasks.invoke(.retry))
            #expect(tasks.definitions.hasPending && port.filteredPriorityWrites == [pending])
            tasks.definitions.removeDraft(row.reference.task)
        }
        try #require(tasks.invoke(savedBeforeReply ? .resolve : .retry))
        await Task.yield(); await tasks.quadrant.work?.value
        #expect(port.filteredPriorityWrites == (savedBeforeReply ? [pending] : [pending, pending]))
        #expect(!tasks.definitions.hasPending && tasks.commandDraft == "/record create Later")
        let actual = try f.task.store.readTaskDefinitionContent(.definition(row.reference.task))
        #expect(actual.definition.priority == .important && actual.document == baseline.document)
        #expect(try f.task.store.readTask(row.reference) == nil)
        if savedBeforeReply { #expect(draft.title == "Unsubmitted after an unknown result") }
    }

    private func changed(_ change: Change, item: TaskRecurrencePlanItem, original: TaskDefinitionContent,
                         through f: CoreCalendarFixture, other: TemporaryTaskStore) async throws {
        let workspace = f.workspace
        switch change {
        case .definition:
            let context = DocumentEditContext(owner: original.document.owner, expectedRevision: original.document.revision, newRevision: .fresh())
            let request = TaskDefinitionRequest(reference: f.task.request(), edit: .init(expected: original.definition.reference,
                newRevision: .fresh(), title: "Later title", documentContext: context))
            guard case .committed = try other.commitTaskDefinition(request) else { throw CoreSearchFixtureError.unexpectedOutcome }
        case .rule:
            let head = try other.readRecurringTask(.definition(item.reference.task))
            let request = try CoreTaskRecurrenceInput.change(.pauseRepeat, head: head, fields: ["from-slot": "elapsed:0"])
            guard case .committed = try other.changeRecurringTask(request) else { throw CoreSearchFixtureError.unexpectedOutcome }
        case .lifecycle:
            let request = TaskLifecycleRequest(reference: f.task.request(), expected: original.definition.reference, revision: .fresh(),
                recycled: true, effectiveAt: try Instant(Date()))
            guard case .committed = try other.commitTaskLifecycle(request) else { throw CoreSearchFixtureError.unexpectedOutcome }
        case .draft:
            try #require(workspace.invokeQuadrant(.open, input: .init(item: item, source: workspace.quadrantSource)))
            let ticket = try #require(workspace.currentQuadrantReturn)
            workspace.tasks.activeSharedDraft?.title = "Unsaved"
            try #require(workspace.invokeQuadrant(.back, input: .init(returnID: ticket.id)))
            await workspace.tasks.quadrant.work?.value
        }
    }

    private func providerFor(_ data: Data, blockedBy gate: CoreSearchBarrier? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: CoreQuadrantDrag.type.identifier, visibility: .ownProcess) { reply in
            DispatchQueue.global().async { gate?.pause(); reply(data, nil) }
            return nil
        }
        return provider
    }

    private func settleDrop(_ workspace: CoreWorkspaceSession) async throws {
        for _ in 0..<500 {
            if workspace.tasks.quadrantDrag == nil {
                await Task.yield()
                await workspace.tasks.quadrant.work?.value
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CoreSearchFixtureError.timeout
    }
}

@MainActor func seedQuadrants(_ f: CoreCalendarFixture) async throws -> [TaskRecurrencePlanItem] {
    let interval = "--plan-start 2026-03-08T10:00:00Z --plan-end 2026-03-08T11:00:00Z --plan-zone UTC"
    try #require(f.command("/task create Single --priority p2 " + interval))
    let repeated = "/task create Repeat --body Shared --repeat elapsed --repeat-from 2026-03-08T01:00:00Z"
        + " --repeat-zone UTC --repeat-plan point --repeat-seconds 43200"
    try #require(f.command(repeated))
    try #require(f.command("/quadrant day 2026-03-08 --zone UTC"))
    let lane = f.workspace.tasks.quadrant
    await lane.work?.value
    let tagged = lane.dayRows().scheduled.filter { $0.definition.kind == .repeating }
    try #require(tagged.count == 2 && lane.dayRows().scheduled.count == 3)
    return tagged
}
