import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskReminderSessionTests {
    private let first = "2026-11-01T01:30:00-04:00"
    private let second = "2026-11-01T01:30:00-05:00"

    @Test func sameReminderDraftSurvivesLostReplyAndTheDerivedRowBecomingRecorded() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let tasks = CoreTaskSession(port: DerivedReminderReplyLossPort(f.store), library: f.library)
        func command(_ source: String) -> Bool { tasks.commandDraft = source; return tasks.submitCommand() }
        let create = "/task create Review --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(command(create))
        let scope = "/task list --plan-from 2026-03-02 --plan-through 2026-03-02 --zone UTC"
        try #require(command(scope))
        let row = try #require(tasks.recurrence.range?.items.first)
        let reference = row.reference
        let draft = tasks.reminderDraft(for: reference)
        let selected = CoreTaskReminderTicket.range(.init(row, in: tasks, navigation: nil))
        draft.text = first
        #expect(!tasks.changeReminders(.add(generation: draft.generation), from: selected))
        #expect(tasks.hasPendingReminder && tasks.hasUnsubmittedDraft)
        draft.text = first
        try #require(command("/task resolve"))
        guard case .recorded(let actual)? = tasks.recurrence.item(reference) else { Issue.record("Expected the saved occurrence"); return }
        #expect(actual.occurrence.state == .pending && actual.occurrence.facts.isEmpty)
        #expect(tasks.reminderDraft(for: reference) === draft && draft.text == first && !tasks.hasPendingReminder)
        #expect(!tasks.changeReminders(.add(generation: draft.generation), from: selected))
        let ref = "occ:\(reference.task.library.rawValue)/\(reference.task.object.rawValue)/\(reference.occurrence.rawValue)"
        try #require(command("/task open " + ref))
        #expect(tasks.activeEditDraft?.reminderDraft === draft)

        let anotherScope = "/task list --plan-from 2026-03-04 --plan-through 2026-03-04 --zone UTC"
        try #require(command(anotherScope))
        #expect(tasks.recurrence.item(reference) == nil && !tasks.prepareToClose())
        let shown = try #require(tasks.recurrence.range?.items.first)
        let hidden = shown.reference
        let hiddenDraft = tasks.reminderDraft(for: hidden, showing: .init(title: "Review", plan: shown.plan))
        hiddenDraft.text = second
        try #require(command(scope))
        #expect(tasks.recurrence.item(hidden) == nil && tasks.editDrafts[hidden] == nil)
        #expect(tasks.detachedReminderDrafts == [hidden] && hiddenDraft.presentation?.plan == shown.plan)
        let staleDiscard = CoreTaskReminderDiscardTicket(reference: hidden, draft: hiddenDraft, session: tasks, mustBeDetached: true)
        hiddenDraft.text = second
        #expect(!tasks.invoke(.draftDiscard, input: .init(reminderDiscard: staleDiscard)))
        let hiddenRef = "occ:\(hidden.task.library.rawValue)/\(hidden.task.object.rawValue)/\(hidden.occurrence.rawValue)"
        try #require(command("/task draft-discard " + hiddenRef + " --scope reminders"))
        #expect(tasks.reminderDrafts[hidden] == nil && draft.text == first)
        let shared = try #require(tasks.activeSharedDraft)
        shared.title = "Keep shared draft"
        try #require(command("/task draft-discard " + ref + " --scope reminders"))
        #expect(shared.title == "Keep shared draft" && draft.text.isEmpty)
        try #require(command("/task draft-discard " + ref))
        #expect(!tasks.hasUnsubmittedDraft && tasks.prepareToClose())
    }

    @Test func repeatedExplicitValuesAndInvalidParameterCombinations() throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let values = try [first, second, first].map(CoreTaskTimingInput.instant)
        try #require(f.command("/task create \"Reminder values\" --remind-at \"\(first)\" --remind-at \(second) --remind-at \(first)"))
        let original = try f.task.store.readTarget(.name("Reminder values"))
        #expect(original.occurrence.timing.reminders == values && values[0] != values[1])
        #expect(f.task.session.messageKey == "core.task.reminders.saved")
        let invalid = [
            "/task reminders \"Reminder values\" --at \(first) --clear",
            "/task reminders \"Reminder values\" --at \"2026-11-01T01:30:00\"",
            "/task reminders \"Reminder values\" --at \"\"",
            "/task reminders \"Reminder values\" --clear --clear",
            "/task reminders \"Reminder values\" --clear --CLEAR",
            "/task create \"No task\" --priority p1 --priority p2 --remind-at \(first)",
            "/task reminders \"Reminder values\""
        ]
        let attempts = f.task.port.requests.count
        for source in invalid {
            #expect(!f.command(source))
            #expect(f.task.session.commandDraft == source)
        }
        #expect(f.task.port.requests.count == attempts)
        let saved = try f.task.store.readTask(original.occurrence.reference)
        #expect(saved == original)
        try #require(f.command("/task reminders \"Reminder values\" --at \(first) --at \(second) --at \(first)"))
        #expect(f.task.session.messageKey == "core.task.reminders.unchanged")
        try #require(f.command("/事项 提醒安排 \"Reminder values\" --clear"))
        let cleared = try f.task.store.readTask(original.occurrence.reference)
        #expect(cleared?.occurrence.timing.reminders == [])
        #expect(cleared?.occurrence.timing.plan == original.occurrence.timing.plan)
    }

    @Test func staleDetailsAndLostReplyPreserveNewSameText() throws {
        let f = try CoreTaskSessionFixture()
        defer { f.close() }
        let item = try f.seed("Reminder recovery")
        let other = try f.seed("Other execution")
        let tasks = f.session
        tasks.beginEditing(item)
        let original = try #require(tasks.activeEditDraft)
        let ticket = CoreTaskDetailTicket(original, in: tasks)
        original.reminderDraft.text = first
        let previous = original.reminderDraft.generation
        tasks.beginEditing(other)
        tasks.beginEditing(item)
        #expect(!tasks.changeReminders(.add(generation: previous), from: ticket))
        let live = CoreTaskDetailTicket(original, in: tasks)
        f.port.behavior = .loseReply
        #expect(!tasks.changeReminders(.add(generation: previous), from: live))
        let pending = try #require(tasks.pendingRequest)
        #expect(original.reminderDraft.text == first)
        #expect(!tasks.prepareToClose())
        #expect(!tasks.invoke(.draftDiscard, input: .init(target: item.occurrence.reference)))
        original.reminderDraft.text = first
        f.port.behavior = .normal
        #expect(tasks.invoke(.resolve))
        #expect(tasks.pendingRequest == nil)
        #expect(tasks.activeEditDraft?.reminderDraft.text == first && f.port.requests.map(\.reference) == [pending.reference])
        #expect(!tasks.prepareToClose())
        #expect(!tasks.changeReminders(.clear, from: live))
        let current = try #require(tasks.activeEditDraft)
        let oldPort = CoreTaskDetailTicket(current, in: tasks)
        tasks.installReconnect { f.port }
        #expect(tasks.invoke(.reconnect))
        #expect(!tasks.changeReminders(.clear, from: oldPort))
        let saved = try f.store.readTask(item.occurrence.reference)
        let timestamp = try CoreTaskTimingInput.instant(first)
        #expect(saved?.occurrence.timing.reminders == [timestamp])
    }

    @Test func returningToSameSidebarPageRejectsItsOldReminderButton() throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let task = try f.seedTask("Reminder navigation")
        let tasks = f.task.session, navigation = f.workspace.navigation
        tasks.beginEditing(task)
        let draft = try #require(tasks.activeEditDraft)
        draft.reminderDraft.text = first
        let input = draft.reminderDraft.generation
        let old = CoreTaskDetailTicket(draft, in: tasks, navigation: navigation)
        navigation.selectedTab = .diary
        navigation.selectedTab = .allItems
        let attempted = f.task.port.requests.count
        #expect(tasks.activeEditDraft === draft && tasks.editorSelectionGeneration == old.selection)
        #expect(!tasks.changeReminders(.add(generation: input), from: old))
        #expect(f.task.port.requests.count == attempted && draft.reminderDraft.text == first)
        let current = CoreTaskDetailTicket(draft, in: tasks, navigation: navigation)
        #expect(tasks.changeReminders(.add(generation: input), from: current))
        let saved = try f.task.store.readTask(task.occurrence.reference)
        let timestamp = try CoreTaskTimingInput.instant(first)
        #expect(saved?.occurrence.timing.reminders == [timestamp])
    }

    @Test func unifiedUndoAndRedoRefreshTheSameDetailAndPreserveStateFacts() async throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let item = try f.seedTask("Reminder history")
        try #require(f.command("/task complete \"Reminder history\""))
        let storedCompleted = try f.task.store.readTask(item.occurrence.reference)
        let completed = try #require(storedCompleted)
        f.task.session.beginEditing(completed)
        let history = try #require(f.workspace.businessHistory)
        try #require(f.command("/task reminders @current --at \(first) --at \(first)"))
        let storedPlanned = try f.task.store.readTask(item.occurrence.reference)
        let planned = try #require(storedPlanned)
        #expect(f.task.session.activeEditDraft?.baseline == planned)
        try #require(f.command("/undo"))
        await history.work?.value
        let storedUndone = try f.task.store.readTask(item.occurrence.reference)
        let undone = try #require(storedUndone)
        #expect(f.task.session.activeEditDraft?.baseline == undone)
        #expect(undone.occurrence.timing.reminders.isEmpty && undone.occurrence.facts == completed.occurrence.facts)
        #expect(history.snapshot?.events.first?.previousReminders == planned.occurrence.timing.reminders)
        try #require(f.command("/redo"))
        await history.work?.value
        let storedRedone = try f.task.store.readTask(item.occurrence.reference)
        let redone = try #require(storedRedone)
        #expect(f.task.session.activeEditDraft?.baseline == redone && f.task.session.commandDraft.isEmpty)
        #expect(redone.occurrence.timing == planned.occurrence.timing && redone.occurrence.facts == completed.occurrence.facts)
        #expect(redone.document == item.document && redone.definition == item.definition)
    }
}

private final class DerivedReminderReplyLossPort: TaskAggregatePersistencePort, TaskRecurrencePersistencePort, Sendable {
    let store: TemporaryTaskStore
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readTask(_ reference: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(reference) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> {
        let outcome = try store.commit(request)
        if case .reminders(let edit) = request.mutation, edit.recurrenceTarget != nil, case .committed = outcome {
            return .indeterminate(request.reference)
        }
        return outcome
    }
    func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(request) }
    func createRecurringTask(_ request: TaskRecurrenceCreation) throws -> CommitOutcome<TaskRecurrenceDefinition> {
        try store.createRecurringTask(request)
    }
    func resolveRecurringTaskCreation(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceDefinition>? {
        try store.resolveRecurringTaskCreation(reference)
    }
    func listTaskPlans(in query: OccurrencePlanRange, limit: Int, after: TaskPlanRangeCursor?) throws -> TaskPlanRangePage {
        try store.listTaskPlans(in: query, limit: limit, after: after)
    }
    func checkTaskRecurrenceSelection(_ selection: TaskRecurrenceSelection) throws { try store.checkTaskRecurrenceSelection(selection) }
    func readRecurringTask(_ lookup: TaskTargetLookup) throws -> TaskRecurrenceHead { try store.readRecurringTask(lookup) }
    func changeRecurringTask(_ request: TaskRecurrenceChange) throws -> CommitOutcome<TaskRecurrenceHead> {
        try store.changeRecurringTask(request)
    }
    func resolveRecurringTaskChange(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskRecurrenceHead>? {
        try store.resolveRecurringTaskChange(reference)
    }
}
