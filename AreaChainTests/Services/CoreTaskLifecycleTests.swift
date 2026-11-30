import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskLifecycleTests {
    @Test(arguments: [false, true])
    func lateAcknowledgementRetainsOnlyLaterUserDraftAfterRecovery(lateInput: Bool) throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let first = try fixture.seed("Task to recycle")
        let second = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: .init(library: fixture.library))
        defer { try? second.close() }
        let port = TaskLifecycleReplyPort(fixture.store)
        let session = CoreTaskSession(port: port, library: fixture.library)
        let object = first.definition.reference.object
        session.beginEditing(first)
        let entry = try #require(session.activeEditDraft)
        entry.title = "Confirmed title"
        entry.body = "Saved body"
        port.beforeReply = {
            let active = try second.readTaskDefinitionContent(.definition(object))
            let archived = try Self.commit(second, expected: active.definition.reference, recycled: true, library: fixture.library)
            if lateInput {
                entry.title = "Later title"
                entry.body = "Later body"
            }
            _ = try Self.commit(second, expected: archived.definition.reference, recycled: false, library: fixture.library)
        }
        try #require(!session.save(entry))
        let pending = try #require(session.pendingRequest)
        #expect(!session.prepareToClose())
        try #require(session.invoke(.refresh))
        #expect(session.pendingRequest == pending && session.activeEditDraft === entry)
        try #require(session.invoke(.resolve))
        #expect(session.pendingRequest == nil)
        #expect(try fixture.store.resolve(pending.reference) != nil)
        #expect(session.activeSharedDraft == nil)
        #expect(session.recycling.holds(object) == lateInput)
        #expect(session.hasUnsubmittedDraft == lateInput)
        let current = try fixture.store.readTaskDefinitionContent(.definition(object))
        #expect(current.definition.title == "Confirmed title")
        #expect(current.definition.lifecycle != nil)
        if lateInput {
            let held = try #require(session.definitions.drafts[object])
            #expect(held === entry.shared && held.baseline == first.sharedDefinitionContent)
            #expect(held.title == "Later title" && held.body == "Later body")
            #expect(!session.invoke(.draftDiscard, input: .init(definitionDraft: object)))
            let ticket = CoreTaskRetainedDraftTicket(id: held.id, generation: held.generation, port: session.documentPortGeneration)
            held.title = "Even later title"
            #expect(!session.invoke(.draftDiscard, input: .init(definitionDraft: object, retainedDraft: ticket)))
            session.commandDraft = "/task draft-discard id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
            #expect(session.submitCommand())
            #expect(!session.hasUnsubmittedDraft)
        }
    }

    enum RefreshScenario: String, CaseIterable { case cleanArchived, dirtyRestored, unavailable }

    @Test(arguments: RefreshScenario.allCases)
    func refreshRechecksTheOpenEditorWithoutRebasingDrafts(scenario: RefreshScenario) throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let before = try fixture.seed("Displayed task")
        let port = TaskLifecycleReplyPort(fixture.store), session = CoreTaskSession(port: port, library: fixture.library)
        let peer = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: .init(library: fixture.library))
        defer { try? peer.close() }
        let object = before.definition.reference.object, reference = before.occurrence.reference
        session.beginEditing(before)
        let draft = try #require(session.activeEditDraft)
        if scenario != .cleanArchived {
            draft.title = "Later title"
            draft.body = "Later full body"
            draft.reminderDraft.text = "2030-01-02T03:04:05Z"
        }
        switch scenario {
        case .cleanArchived:
            _ = try Self.commit(peer, expected: before.definition.reference, recycled: true, library: fixture.library)
        case .dirtyRestored:
            let archived = try Self.commit(peer, expected: before.definition.reference, recycled: true, library: fixture.library)
            _ = try Self.commit(peer, expected: archived.definition.reference, recycled: false, library: fixture.library)
        case .unavailable:
            port.failDefinitionRead = true
        }

        try #require(session.invoke(.refresh))
        #expect(session.activeSharedDraft == nil)
        if scenario == .cleanArchived {
            #expect(session.messageKey == "core.task.recycled.unavailable" && session.items.isEmpty)
            #expect(!session.hasUnsubmittedDraft)
            #expect(session.definitions.drafts[object] == nil)
            return
        }
        #expect(session.messageKey == (scenario == .dirtyRestored ? "core.task.lifecycle.changed" : "core.task.lifecycle.unknown"))
        #expect(session.items.map(\.occurrence.reference) == [reference])
        #expect(session.definitions.drafts[object] === draft.shared)
        #expect(draft.shared.baseline == before.sharedDefinitionContent)
        #expect(draft.title == "Later title" && draft.body == "Later full body")
        #expect(session.recycling.holds(object) && session.detachedReminderDrafts == [reference])
        #expect(draft.reminderDraft.lifecycleHeld && draft.reminderDraft.text == "2030-01-02T03:04:05Z")
        let ticket = CoreTaskReminderDiscardTicket(reference: reference, draft: draft.reminderDraft, session: session, mustBeDetached: true)
        try #require(session.invoke(.draftDiscard, input: .init(reminderDiscard: ticket)))
        #expect(session.recycling.holds(object) && draft.body == "Later full body")
    }

    @Test func refreshingAnInlineReminderDoesNotRebaseOldInputOnTheNewSlotWitness() throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let session = CoreTaskSession(port: fixture.store, library: fixture.library)
        let peer = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: .init(library: fixture.library))
        defer { try? peer.close() }
        session.commandDraft = "/task create Inline --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(session.submitCommand())
        session.commandDraft = "/task list --plan-from 2026-03-02 --plan-through 2026-03-02 --zone UTC"
        try #require(session.submitCommand())
        let old = try #require(session.recurrence.range?.items.first)
        let occurrence = old.reference, object = occurrence.task
        let oldInput = CoreTaskReminderTicket.range(.init(old, in: session, navigation: nil))
        let draft = session.reminderDraft(for: occurrence, showing: oldInput.presentation)
        draft.text = "2030-01-02T03:04:05Z"
        #expect(session.activeSharedDraft == nil)
        let initial = try peer.readTaskDefinitionContent(.definition(object))
        let archived = try Self.commit(peer, expected: initial.definition.reference, recycled: true, library: fixture.library)
        let restored = try Self.commit(peer, expected: archived.definition.reference, recycled: false, library: fixture.library)
        try #require(session.invoke(.refresh))
        let current = try #require(session.recurrence.range?.items.first)
        #expect(current.reference == occurrence)
        let newInput = CoreTaskReminderTicket.range(.init(current, in: session, navigation: nil))
        #expect(newInput.presentation.lifecycleRevision == restored.definition.lifecycle?.revision)
        #expect(draft.presentation?.lifecycleRevision == nil)
        #expect(draft.presentation?.title == "Inline" && draft.presentation?.plan == old.plan)
        #expect(session.reminderDraft(for: occurrence, showing: newInput.presentation) === draft)
        #expect(draft.lifecycleHeld && session.detachedReminderDrafts == [occurrence])
        #expect(newInput.input(in: session) == nil)
        #expect(!session.changeReminders(.add(generation: draft.generation), from: newInput))
        #expect(try fixture.store.readTask(occurrence) == nil)
        #expect(draft.text == "2030-01-02T03:04:05Z")
        let discard = CoreTaskReminderDiscardTicket(reference: occurrence, draft: draft, session: session, mustBeDetached: true)
        try #require(session.invoke(.draftDiscard, input: .init(reminderDiscard: discard)))
        #expect(session.detachedReminderDrafts.isEmpty)
        let newDraft = session.reminderDraft(for: occurrence, showing: newInput.presentation)
        newDraft.text = "2030-02-03T04:05:06Z"
        try #require(session.changeReminders(.add(generation: newDraft.generation), from: newInput))
        #expect(try fixture.store.readTask(occurrence)?.occurrence.timing.reminders.count == 1)
    }

    private static func commit(_ store: TemporaryTaskStore, expected: ObjectRevisionRef, recycled: Bool, library: LibraryID) throws
        -> TaskDefinitionContent {
        let request = TaskLifecycleRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            expected: expected, revision: .fresh(), recycled: recycled, effectiveAt: try .init(Date()))
        guard case .committed(let receipt) = try store.commitTaskLifecycle(request) else { throw CoreTaskFailure.invalidInput }
        return receipt.output
    }
}

private final class TaskLifecycleReplyPort: TaskAggregatePersistencePort, TaskDefinitionContentPort, TaskRecyclingPort, @unchecked Sendable {
    let store: TemporaryTaskStore
    @MainActor var failDefinitionRead = false
    @MainActor var beforeReply: (() throws -> Void)?

    init(_ store: TemporaryTaskStore) { self.store = store }

    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(reference) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func listTasks(plannedOn query: OccurrencePlanDay, limit: Int, after: TaskPlanDayListCursor?) throws -> TaskPlanDayPage {
        try store.listTasks(plannedOn: query, limit: limit, after: after)
    }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        let result = try store.commit(request)
        return try MainActor.assumeIsolated {
            guard let beforeReply else { return result }
            self.beforeReply = nil
            try beforeReply()
            return .indeterminate(request.reference)
        }
    }
    func resolve(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(reference) }
    func readTaskDefinitionContent(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent {
        if MainActor.assumeIsolated({ failDefinitionRead }) { throw TaskPersistenceError.unavailable }
        return try store.readTaskDefinitionContent(lookup)
    }
    func listTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        try store.listTaskDefinitions(limit: limit, after: after)
    }
    func commitTaskDefinition(_ request: TaskDefinitionRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        try store.commitTaskDefinition(request)
    }
    func resolveTaskDefinition(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try store.resolveTaskDefinition(reference)
    }
    func readRecycledTaskDefinition(_ lookup: TaskTargetLookup) throws -> TaskDefinitionContent { try store.readRecycledTaskDefinition(lookup) }
    func listRecycledTaskDefinitions(limit: Int, after: TaskDefinitionCursor?) throws -> TaskDefinitionPage {
        try store.listRecycledTaskDefinitions(limit: limit, after: after)
    }
    func inspectRecycledTaskDefinition(_ expected: ObjectRevisionRef) throws -> TaskDefinitionContent {
        try store.inspectRecycledTaskDefinition(expected)
    }
    func commitTaskLifecycle(_ request: TaskLifecycleRequest) throws -> CommitOutcome<TaskDefinitionContent> {
        try store.commitTaskLifecycle(request)
    }
    func resolveTaskLifecycle(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskDefinitionContent>? {
        try store.resolveTaskLifecycle(reference)
    }
}
