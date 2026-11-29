import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskPrioritySessionTests {
    @Test func samePriorityRequestRecoversWithoutClearingLaterInput() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let item = try f.seed("Synthetic priority")
        f.session.beginEditing(item)
        let original = "/task priority @current --priority p3"
        f.session.commandDraft = original
        f.port.behavior = .loseReply
        #expect(!f.session.submitCommand())
        let pending = try #require(f.session.pendingRequest)
        let saved = try f.store.readTask(item.occurrence.reference)
        #expect(saved?.definition.priority == .urgent && f.session.commandDraft == original)
        #expect(!f.session.prepareToClose())
        f.session.commandDraft = original
        f.port.behavior = .normal
        #expect(f.session.invoke(.resolve))
        #expect(f.session.commandDraft == original && f.session.pendingRequest == nil)
        #expect(f.port.requests.map(\.reference) == [pending.reference])
        #expect(f.session.activeEditDraft?.baseline == saved)
        let history = try f.store.readBusinessHistory()
        #expect(history.events.filter { $0.kind == .taskPriority }.count == 1)
    }

    @Test func priorityOnADirtyItemKeepsTheTitleDraftAndDoesNotWrite() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let item = try f.seed("Synthetic priority")
        f.session.beginEditing(item)
        let draft = try #require(f.session.activeEditDraft)
        draft.title = "Unsubmitted title"
        let source = "/task priority @current --priority p2"
        f.session.commandDraft = source
        #expect(!f.session.submitCommand())
        #expect(f.session.commandDraft == source && draft.title == "Unsubmitted title")
        #expect(f.session.messageKey == "content.draft.commandBlocked" && f.port.requests.isEmpty)
        let stored = try f.store.readTask(item.occurrence.reference)
        #expect(stored == item)
    }

    @Test func oldButtonsCannotWriteAfterReturningToSameTabOrReconnect() throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let item = try f.seedTask("Priority details")
        let tasks = f.task.session, navigation = f.workspace.navigation
        tasks.beginEditing(item)
        let draft = try #require(tasks.activeEditDraft)
        let fromOldTab = CoreTaskDetailTicket(draft, in: tasks, navigation: navigation)
        navigation.selectedTab = .diary
        navigation.selectedTab = .allItems
        #expect(tasks.activeEditDraft === draft && tasks.editorSelectionGeneration == fromOldTab.selection)
        #expect(!tasks.changePriority(.important, from: fromOldTab))
        let fromOldPort = CoreTaskDetailTicket(draft, in: tasks, navigation: navigation)
        tasks.installReconnect { f.task.port }
        try #require(tasks.invoke(.reconnect))
        #expect(tasks.activeEditDraft === draft && draft.baseline == item)
        #expect(!tasks.changePriority(.urgent, from: fromOldPort))
        #expect(f.task.port.requests.isEmpty)
        let current = CoreTaskDetailTicket(draft, in: tasks, navigation: navigation)
        try #require(tasks.changePriority(.importantAndUrgent, from: current))
        let written = try f.task.store.readTask(item.occurrence.reference)
        #expect(written?.definition.priority == .importantAndUrgent && f.task.port.requests.count == 1)
        #expect(written?.occurrence == item.occurrence && written?.document == item.document)
    }

    @Test func undoAndRedoFromTheUnifiedCommandRefreshTheOriginalPriorityDetail() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Priority history", body: "Original body")
        f.task.session.beginEditing(item)
        let history = try #require(f.workspace.businessHistory)
        try #require(f.command("/task priority @current --priority p2"))
        #expect(f.task.session.activeEditDraft?.baseline.definition.priority == .important)
        try #require(f.command("/undo"))
        await history.work?.value
        let rolledBack = try f.task.store.readTask(item.occurrence.reference)
        #expect(rolledBack?.definition.priority == .unmarked && f.task.session.activeEditDraft?.baseline == rolledBack)
        #expect(rolledBack?.occurrence == item.occurrence && rolledBack?.document == item.document)
        #expect(history.snapshot?.events.first?.previousPriority == .important && history.snapshot?.events.first?.priority == .unmarked)
        try #require(f.command("/redo"))
        await history.work?.value
        let redone = try f.task.store.readTask(item.occurrence.reference)
        #expect(redone?.definition.priority == .important && f.task.session.activeEditDraft?.baseline == redone)
        #expect(redone?.occurrence == item.occurrence && redone?.document == item.document)
        #expect(history.snapshot?.events.first?.previousPriority == .unmarked && history.snapshot?.events.first?.priority == .important)
    }
}
