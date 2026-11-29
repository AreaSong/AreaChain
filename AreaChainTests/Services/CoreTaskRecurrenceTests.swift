import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskRecurrenceTests {
    @Test func formalStatusCommandsAndHistoryUseOneSelectedSlotAndPreserveItsContent() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let workspace = try #require(library.workspace)
        let create = "/task create Review --body Shared --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day --allow-skip"
        try #require(submit(create, workspace))
        let range = "/task list --plan-from 2026-03-02 --plan-through 2026-03-03 --zone UTC"
        try #require(submit(range, workspace))
        let rows = try #require(workspace.tasks.recurrence.range).items
        try #require(rows.count == 2)
        let slot = rows[0].reference, second = rows[1].reference, target = commandReference(slot)
        let source = try #require(workspace.tasks.recurrence.selection(slot))
        #expect(!workspace.tasks.invoke(.reopen, input: .init(target: second, recurrenceTarget: source)))
        try #require(submit("/task reopen " + target, workspace))
        #expect(workspace.tasks.messageKey == "core.task.reopen.alreadyPending")
        #expect(try workspace.tasks.port.readTask(slot) == nil)
        #expect(!submit("/task start Review", workspace))
        try await statusWithHistory("start", before: .pending, after: .inProgress, slot: slot, in: workspace)
        #expect(!submit("/task cancel Review", workspace))
        try #require(submit("/task reminders " + target + " --at 2026-03-02T13:00:00Z", workspace))
        let timed = try workspace.tasks.readTarget(.occurrence(slot))
        try await statusWithHistory("cancel", before: .inProgress, after: .cancelled, slot: slot, in: workspace)
        #expect(!submit("/task complete " + target, workspace))
        try await statusWithHistory("reopen", before: .cancelled, after: .pending, slot: slot, in: workspace)
        try await statusWithHistory("skip", before: .pending, after: .skipped, slot: second, in: workspace)
        try await statusWithHistory("reopen", before: .skipped, after: .pending, slot: second, in: workspace)
        #expect(!submit("/task cancel Review", workspace))
        let reopened = try workspace.tasks.readTarget(.occurrence(slot))
        #expect(reopened.occurrence.timing == timed.occurrence.timing && reopened.definition == timed.definition && reopened.document == timed.document)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: library))
        await library.work?.value
        let restored = try #require(library.workspace)
        try #require(submit(range, restored))
        #expect(restored.tasks.recurrence.item(slot) == .recorded(reopened))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    private func statusWithHistory(_ action: String, before: OccurrenceState, after: OccurrenceState, slot: OccurrenceRef,
                                   in workspace: CoreWorkspaceSession) async throws {
        let history = try #require(workspace.businessHistory)
        let tasks = workspace.tasks
        try #require(submit("/task " + action + " " + commandReference(slot), workspace))
        let original = try tasks.readTarget(.occurrence(slot))
        #expect(original.occurrence.state == after)
        try #require(submit("/undo", workspace))
        await history.work?.value
        let undone = try tasks.readTarget(.occurrence(slot))
        #expect(undone.occurrence.state == before && tasks.recurrence.item(slot) == .recorded(undone))
        try #require(submit("/redo", workspace))
        await history.work?.value
        let redone = try tasks.readTarget(.occurrence(slot))
        #expect(redone.occurrence.state == after && tasks.recurrence.item(slot) == .recorded(redone))
        #expect(Array(redone.occurrence.facts.dropLast(2)) == original.occurrence.facts)
        #expect(redone.occurrence.facts.last?.restoration?.original == history.snapshot?.events.first { $0.kind == .taskState }?.request)
    }

    @Test func explicitRemindersCanSaveAndReopenAPendingSlotWithoutAnEmptyWrite() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let first = try #require(library.workspace)
        let create = "/task create Review --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(submit(create, first))
        let range = "/task list --plan-from 2026-03-02 --plan-through 2026-03-03 --zone UTC"
        try #require(submit(range, first))
        let target = try #require(first.tasks.recurrence.range?.items.first?.reference)
        let reference = commandReference(target)
        try #require(submit("/task reminders " + reference + " --clear", first))
        #expect(first.tasks.commandDraft.isEmpty && first.tasks.messageKey == "core.task.reminders.unchanged")
        #expect(try first.tasks.port.readTask(target) == nil)
        let instant = "2026-03-02T12:00:00Z"
        #expect(!submit("/task reminders Review --at " + instant, first))
        try #require(submit("/task reminders " + reference + " --at " + instant, first))
        let saved = try first.tasks.readTarget(.occurrence(target))
        #expect(saved.occurrence.state == .pending && saved.occurrence.facts.isEmpty)
        #expect(saved.occurrence.timing.reminders == [try CoreTaskTimingInput.instant(instant)])
        #expect(!submit("/task reminders Review --at " + instant, first))
        let other = try #require(first.tasks.recurrence.range?.items.first { $0.reference != target }?.reference)
        try #require(submit("/task reminders " + commandReference(other) + " --at 2026-03-03T12:00:00Z", first))
        #expect(!submit("/task reminders Review --at " + instant, first))
        #expect(try first.tasks.readTarget(.occurrence(target)) == saved)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: library))
        await library.work?.value
        let reopened = try #require(library.workspace)
        try #require(submit(range, reopened))
        #expect(reopened.tasks.recurrence.item(target) == .recorded(saved))
        #expect(try reopened.tasks.readTarget(.occurrence(target)) == saved)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    @Test func originalCommandsCreateListCompleteAndReadTheSameSlotAfterClosing() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let first = try #require(library.workspace)
        let create = "/task create Review --repeat weekly --repeat-weekdays mon,wed,fri --repeat-from 2026-03-02"
            + " --repeat-zone UTC --repeat-plan all-day"
        try #require(submit(create, first))
        #expect(first.tasks.commandDraft.isEmpty && first.tasks.items.isEmpty)
        let range = "/task list --plan-from 2026-03-02 --plan-through 2026-03-06 --zone UTC"
        try #require(submit(range, first))
        let items = try #require(first.tasks.recurrence.range).items
        try #require(items.count == 3)
        let target = items[1].reference
        #expect(first.tasks.recurrence.selection(target)?.basis == .absent)
        #expect(!submit("/task complete Review", first))
        try #require(submit("/task complete " + commandReference(target), first))
        let current = try first.tasks.readTarget(.occurrence(target))
        #expect(current.occurrence.state == .completed && current.occurrence.facts.count == 1)
        #expect(first.tasks.recurrence.range?.items.count == 3 && first.tasks.commandDraft.isEmpty)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: library))
        await library.work?.value
        let reopened = try #require(library.workspace)
        try #require(submit(range, reopened))
        let restored = try #require(reopened.tasks.recurrence.range)
        #expect(Set(restored.items.map(\.reference)) == Set(items.map(\.reference)))
        #expect(restored.items.filter {
            if case .recorded(let value) = $0 { return value.occurrence.state == .completed }
            return false
        }.count == 1)
        let reread = try reopened.tasks.readTarget(.occurrence(target))
        #expect(reread == current)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    @Test func partialRepeatOptionsNeverMakeAnOrdinaryTask() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let workspace = try #require(library.workspace)
        for invalid in ["/task create Bad --repeat-from 2026-03-02", "/task create Bad --repeat daily --repeat-from 2026-03-02",
                        "/task create Bad --repeat elapsed --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan point --repeat-seconds 3600"] {
            #expect(!submit(invalid, workspace) && workspace.tasks.commandDraft == invalid)
            #expect(workspace.tasks.items.isEmpty && workspace.tasks.recurrence.pending == nil)
        }
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    @Test func undoAndRedoRefreshTheSameUnresolvedOccurrenceInTheCurrentRange() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let workspace = try #require(library.workspace)
        let history = try #require(workspace.businessHistory)
        let create = "/task create Review --repeat daily --repeat-from 2026-03-08 --repeat-zone America/New_York"
            + " --repeat-plan interval --repeat-clock 02:10 --repeat-end-clock 02:40"
        try #require(submit(create, workspace))
        try #require(submit("/task list --plan-from 2026-03-08 --plan-through 2026-03-08 --zone UTC", workspace))
        let row = try #require(workspace.tasks.recurrence.range?.unresolved.first)
        let selection = try #require(workspace.tasks.recurrence.selection(row.reference))
        try #require(submit("/task complete " + commandReference(row.reference), workspace))
        let completed = try workspace.tasks.readTarget(.occurrence(row.reference))
        #expect(completed.occurrence.state == .completed && selection.matchesOrigin(of: completed.occurrence))
        try #require(submit("/undo", workspace))
        await history.work?.value
        let undone = try workspace.tasks.readTarget(.occurrence(row.reference))
        #expect(undone.occurrence.state == .pending && undone.occurrence.effectiveState.completion == nil)
        #expect(workspace.tasks.recurrence.range?.unresolved == [.recorded(undone)])
        try #require(submit("/redo", workspace))
        await history.work?.value
        let redone = try workspace.tasks.readTarget(.occurrence(row.reference))
        #expect(redone.occurrence.effectiveState == completed.occurrence.effectiveState)
        #expect(workspace.tasks.recurrence.range?.unresolved == [.recorded(redone)])
        #expect(workspace.tasks.recurrence.range?.items.isEmpty == true && workspace.tasks.commandDraft.isEmpty)
        #expect([undone, redone].allSatisfy { selection.matchesOrigin(of: $0.occurrence) && $0.occurrence.timing.plan == row.plan })
        let events = try #require(history.snapshot).events
        #expect(events.prefix(3).map(\.kind) == [.redo, .undo, .taskState])
        let original = try #require(events.first { $0.kind == .taskState }?.request)
        #expect(redone.occurrence.facts.prefix(1).first == completed.occurrence.facts.first)
        #expect(redone.occurrence.facts.suffix(2).compactMap { $0.restoration?.original } == [original, original])
        #expect(Set([completed, undone, redone].map(\.occurrence.revision)).count == 3)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    @Test func originalCommandControlsPauseResumeAndSwitchToAnExplicitElapsedTrack() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), library = fixture.makeSession(withSource: false)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: library))
        await library.work?.value
        let workspace = try #require(library.workspace)
        let create = "/task create Review --repeat weekly --repeat-weekdays mon,wed,fri --repeat-from 2026-03-02"
            + " --repeat-zone UTC --repeat-plan all-day"
        try #require(submit(create, workspace))
        let range = "/task list --plan-from 2026-03-06 --plan-through 2026-03-13 --zone UTC"
        try #require(submit(range, workspace))
        let saved = try #require(workspace.tasks.recurrence.range)
        let fixed = try #require(saved.items.first?.reference)
        try #require(submit("/task fix-repeat " + commandReference(fixed), workspace))
        try #require(submit("/事项 暂停重复 Review --from-slot 2026-03-06", workspace))
        #expect(workspace.tasks.recurrence.range?.items.map(\.reference) == [fixed])
        try #require(submit("/task resume-repeat Review --from-slot 2026-03-11", workspace))
        #expect(workspace.tasks.recurrence.range?.items.count == 3)
        let replace = "/task repeat-rule Review --from-slot 2026-03-13 --repeat elapsed --repeat-zone UTC --repeat-plan point"
            + " --repeat-seconds 86400 --repeat-from 2026-03-01T08:00:00Z --new-from 2026-03-13T09:00:00Z"
        try #require(submit(replace, workspace))
        #expect(workspace.tasks.recurrence.range?.items.count == 2)
        try #require(submit("/task list --plan-from 2026-03-14 --plan-through 2026-03-14 --zone UTC", workspace))
        let later = try #require(workspace.tasks.recurrence.range?.items.first)
        guard case .derived(_, let selected) = later else { Issue.record("Expect a new-track occurrence"); return }
        #expect(selected.slot.key.coordinate == .elapsed(13))
        try #require(submit("/事项 结束重复 Review --from-slot elapsed:13", workspace))
        #expect(workspace.tasks.recurrence.range?.items.isEmpty == true)
        let pinned = try workspace.tasks.readTarget(.occurrence(fixed))
        #expect(pinned.occurrence.recurrence?.explicitlyFixed == true && pinned.occurrence.facts.isEmpty)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: library))
    }

    private func submit(_ value: String, _ workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.submit(value)
    }

    private func commandReference(_ ref: OccurrenceRef) -> String {
        "occ:\(ref.task.library.rawValue)/\(ref.task.object.rawValue)/\(ref.occurrence.rawValue)"
    }
}
