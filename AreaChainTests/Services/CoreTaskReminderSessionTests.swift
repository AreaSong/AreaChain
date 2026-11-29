import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskReminderSessionTests {
    private let first = "2026-11-01T01:30:00-04:00"
    private let second = "2026-11-01T01:30:00-05:00"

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
        let ticket = CoreTaskReminderTicket(original, in: tasks)
        original.reminderDraft.text = first
        let previous = original.reminderDraft.generation
        tasks.beginEditing(other)
        tasks.beginEditing(item)
        #expect(!tasks.changeReminders(.add(generation: previous), from: ticket))
        let live = CoreTaskReminderTicket(original, in: tasks)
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
        let oldPort = CoreTaskReminderTicket(current, in: tasks)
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
        let old = CoreTaskReminderTicket(draft, in: tasks, navigation: navigation)
        navigation.selectedTab = .diary
        navigation.selectedTab = .allItems
        let attempted = f.task.port.requests.count
        #expect(tasks.activeEditDraft === draft && tasks.editorSelectionGeneration == old.selection)
        #expect(!tasks.changeReminders(.add(generation: input), from: old))
        #expect(f.task.port.requests.count == attempted && draft.reminderDraft.text == first)
        let current = CoreTaskReminderTicket(draft, in: tasks, navigation: navigation)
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
