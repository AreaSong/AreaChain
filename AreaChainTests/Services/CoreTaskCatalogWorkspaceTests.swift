import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskCatalogWorkspaceTests {
    @Test func reminderFiltersKeepOnlyTheMatchingOneTimeExecutionAndInvalidateAnOlderDefinitionRow() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, catalog = tasks.taskCatalog
        try #require(fixture.command("/task create Without"))
        try #require(fixture.command("/task create Noted"))
        try #require(fixture.command("/task reminders Noted --at 2026-03-08T09:00:00Z"))
        try #require(fixture.command("/task create Loop" + catalogRepeatRule))
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        let original = try oneDefinition(catalog), source = workspace.taskCatalogSource
        #expect(Set(catalog.items.map(\.definition.title)) == ["Without", "Noted", "Loop"])
        try #require(fixture.command("/task filter --reminders set"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.map(\.definition.title) == ["Noted"] && catalog.evidence?.filter.reminders == .set)
        #expect(!workspace.invokeTaskCatalog(.open, input: .init(candidate: original, source: source)))
        #expect(tasks.activeSharedDraft == nil && catalog.messageKey == nil)
        try #require(fixture.command("/task filter --reminders unset"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.map(\.definition.title) == ["Without"] && catalog.evidence?.filter.reminders == .unset)
        try #require(fixture.command("/task filter --reminders all"))
        await catalog.work(in: workspace)?.value
        #expect(Set(catalog.items.map(\.definition.title)) == ["Without", "Noted", "Loop"])
    }

    @Test func aHeldReadCannotReplaceNewFilterOrClearTheLaterCommand() async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let port = BlockingCalendarPort(fixture.store), tasks = CoreTaskSession(port: port, library: fixture.library)
        let workspace = try CoreWorkspaceAssembly(tasks: tasks, recordPort: fixture.store, objects: fixture.store, search: fixture.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let catalog = tasks.taskCatalog
        tasks.commandDraft = "/task create Once"
        try #require(tasks.submitCommand())
        tasks.commandDraft = "/task create Loop --priority p1" + catalogRepeatRule
        try #require(tasks.submitCommand())
        tasks.commandDraft = "/task list"
        try #require(tasks.submitCommand())
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.count == 2)
        let held = CoreSearchBarrier(); defer { held.release() }
        port.hold(held)
        tasks.commandDraft = "/task refresh"
        try #require(tasks.submitCommand())
        try await held.wait()
        tasks.commandDraft = "/task filter --priority p1"
        try #require(tasks.submitCommand())
        tasks.commandDraft = "/record create Later"
        let waiting = catalog.work(in: workspace)
        held.release()
        await waiting?.value
        #expect(catalog.items.map(\.definition.title) == ["Loop"] && catalog.evidence?.filter.priority == .p1)
        #expect(tasks.commandDraft == "/record create Later" && catalog.messageKey == nil)
    }

    @Test func mixedRowsOpenOnlyTheirKindAndKeepTheOriginalDraftAcrossReturnAndExplicitRange() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, catalog = tasks.taskCatalog
        try #require(fixture.command("/task create SharedName"))
        try #require(fixture.command("/task create SharedName --priority p1" + catalogRepeatRule))
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.count == 2 && catalog.items.map(\.definition.title) == ["SharedName", "SharedName"])
        let candidate = try oneDefinition(catalog)
        let object = candidate.definition.reference.object
        let source = workspace.taskCatalogSource
        #expect(!fixture.command("/task open-definition SharedName"))
        #expect(tasks.activeSharedDraft == nil && tasks.commandDraft == "/task open-definition SharedName")
        #expect(!workspace.invokeTaskCatalog(.open, input: .init(candidate: candidate, source: source)))
        try #require(fixture.command("/task open-definition " + catalogWord(object)))
        let draft = try #require(tasks.activeSharedDraft), ticket = try #require(workspace.currentTaskCatalogReturn)
        #expect(draft.object == object && tasks.activeEditDraft == nil)
        draft.title = "Keep the draft"
        try #require(fixture.command("/task back-to-list"))
        await catalog.work(in: workspace)?.value
        #expect(tasks.activeSharedDraft == nil && tasks.definitions.drafts[object] === draft && draft.isDirty)
        #expect(catalog.reveal == object && !workspace.invokeTaskCatalog(.back, input: .init(returnID: ticket.id)))

        try #require(fixture.command("/task list --plan-from 2026-03-08 --plan-through 2026-03-09 --zone UTC"))
        let planned = try #require(tasks.recurrence.range?.items.filter { $0.reference.task == object })
        #expect(planned.count == 2 && !tasks.usesTaskCatalog)
        for item in planned { #expect(try fixture.task.store.readTask(item.reference) == nil) }
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.count == 2 && tasks.recurrence.range == nil)
        #expect(tasks.definitions.drafts[object]?.title == "Keep the draft")
    }

    @Test func filteredDefinitionOpenChecksTheOriginalReadAndRuleChangesRefreshAvailability() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, catalog = tasks.taskCatalog
        try #require(fixture.command("/task create Once"))
        try #require(fixture.command("/task create Repeat --priority p1" + catalogRepeatRule))
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        try #require(fixture.command("/task filter --priority p1"))
        await catalog.work(in: workspace)?.value
        let original = try oneDefinition(catalog)
        let source = workspace.taskCatalogSource
        #expect(catalog.items.count == 1 && catalog.query?.filter.priority == .p1)
        let external = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? external.close() }
        let baseline = try external.readTaskDefinitionContent(.definition(original.definition.reference.object))
        let edit = TaskDefinitionEdit(expected: original.definition.reference, newRevision: .fresh(), title: "External name",
            documentContext: .init(owner: baseline.document.owner, expectedRevision: baseline.document.revision, newRevision: .fresh()))
        guard case .committed = try external.commitTaskDefinition(.init(reference: fixture.task.request(), edit: edit)) else {
            Issue.record("Expected a committed rename"); return
        }
        #expect(!workspace.invokeTaskCatalog(.open, input: .init(candidate: original, source: source)))
        try #require(fixture.command("/task refresh"))
        await catalog.work(in: workspace)?.value
        let updated = try oneDefinition(catalog)
        #expect(updated.definition.title == "External name")
        let definition = catalogWord(updated.definition.reference.object)
        try #require(fixture.command("/task open-definition " + definition))
        try #require(fixture.command("/task pause-repeat " + definition + " --from-slot 2026-03-09"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.first?.recurrenceAvailability == .paused)
        try #require(fixture.command("/task back-to-list"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.first?.recurrenceAvailability == .paused)
        try #require(fixture.command("/task refresh --scope references"))
        #expect(tasks.definitions.candidates.count == 2 && catalog.items.count == 1)
    }

    @Test func undoAndRedoLeaveTheVisibleMixedListLoadedEvenWhenTheHistoryObserverRunsLast() async throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, catalog = tasks.taskCatalog
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        try #require(fixture.command("/task create Remains" + catalogRepeatRule))
        try #require(fixture.command("/task create Undoable"))
        try #require(fixture.command("/task start Undoable"))
        await catalog.work(in: workspace)?.value
        #expect(catalog.items.count == 2)
        for (command, state, message) in [
            ("/undo", OccurrenceState.pending, "core.history.undone"),
            ("/redo", OccurrenceState.inProgress, "core.history.redone")
        ] {
            try #require(fixture.command(command))
            await workspace.businessHistory?.work?.value
            await catalog.work(in: workspace)?.value
            #expect(workspace.businessHistory?.messageKey == message)
            #expect(catalog.items.count == 2 && catalog.evidence != nil && catalog.messageKey == nil)
            #expect(tasks.listItems.first?.occurrence.state == state)
            #expect(catalog.items.contains { $0.definition.title == "Remains" })
        }
        try #require(fixture.command("/record create Before --title Note"))
        let original = try fixture.task.store.readRecordTarget(.name("Note"))
        try #require(fixture.command("/content block-add Note --owner record --text Later"))
        try #require(fixture.command("/task list"))
        await catalog.work(in: workspace)?.value
        let prior = try #require(catalog.evidence)
        try #require(fixture.command("/undo"))
        await workspace.businessHistory?.work?.value
        await catalog.work(in: workspace)?.value
        #expect(workspace.businessHistory?.messageKey == "core.history.undone")
        #expect(catalog.items.count == 2 && catalog.evidence != nil && catalog.evidence != prior && catalog.messageKey == nil)
        #expect(try fixture.task.store.readRecordTarget(.name("Note")).document.blocks == original.document.blocks)
    }

    private func oneDefinition(_ catalog: CoreTaskCatalogSession) throws -> TaskDefinitionPage.Candidate {
        let repeats = catalog.items.compactMap(\.repeatingCandidate)
        try #require(repeats.count == 1)
        return try #require(repeats.first)
    }
}

let catalogRepeatRule = " --repeat daily --repeat-from 2026-03-08 --repeat-until 2026-03-10 --repeat-zone UTC --repeat-plan all-day"

func catalogWord(_ object: ObjectRef) -> String {
    "id:\(object.library.rawValue)/\(object.object.rawValue)"
}
