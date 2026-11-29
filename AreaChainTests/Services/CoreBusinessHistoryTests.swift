import ApplicationCore
import CoreContracts
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreBusinessHistoryTests {
    @Test func onceStartUsesTheOriginalHistoryActionsAndRetainsItsFact() async throws {
        let fixture = try CoreSearchFixture(); defer { fixture.close() }
        let initial = try fixture.seedTask("Ordinary start")
        let reference = initial.occurrence.reference
        try #require(fixture.command("/task start \"Ordinary start\""))
        let committed = try fixture.task.store.readTask(reference)
        let started = try #require(committed)
        let request = try #require(fixture.task.port.requests.last)
        #expect(started.occurrence.state == .inProgress)
        try await run("/undo", in: fixture.workspace)
        #expect(try fixture.task.store.readTask(reference)?.occurrence.state == .pending)
        try await run("/redo", in: fixture.workspace)
        let restored = try fixture.task.store.readTask(reference)
        let redone = try #require(restored)
        #expect(redone.occurrence.state == .inProgress && redone.occurrence.facts.count == 3)
        #expect(redone.occurrence.facts.first == started.occurrence.facts.first)
        #expect(redone.occurrence.facts.last?.restoration?.original == request.reference)
        #expect(redone.definition == initial.definition && redone.document == initial.document)
    }

    @Test func pageSaveAndRenameShareHistoryWhichUndoAndRedoAfterARealReopen() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("A")
        try await f.command("/collection open A")
        let draft = try #require(f.collections.activeDraft)
        draft.title = "B"
        try f.collections.save(draft)
        await f.collections.work?.value
        try await f.command("/collection rename B --title C")
        let store = f.base.task.store
        try store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library))
        defer { try? reopened.close() }
        let fresh = try CoreWorkspaceAssembly(port: reopened, library: f.base.task.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        try await run("/history B --limit 1", in: fresh)
        let history = try #require(fresh.businessHistory)
        #expect(history.visibleEvents(locale: .init(identifier: "en")).map(\.kind) == [.collectionRename])
        #expect(history.snapshot?.total == 3 && history.isPresented)
        for (source, title) in [("/undo", "B"), ("/撤销", "A"), ("/redo", "B"), ("/重做", "C")] {
            try await run(source, in: fresh)
            let value = try reopened.readCollection(object)
            #expect(value?.title == title && fresh.tasks.commandDraft.isEmpty)
        }
        try await run("/history", in: fresh)
        #expect(history.snapshot?.events.map(\.kind) == [.redo, .redo, .undo, .undo, .collectionRename, .collectionRename, .collection])
        #expect(fresh.registry.historyStore.appliedEntries.isEmpty)
    }

    @Test(arguments: [false, true])
    func lostReplyUsesOneOriginalRequestAndNeverClearsALaterSameText(replaceInput: Bool) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("A")
        try await f.command("/collection rename A --title B")
        let port = BusinessHistoryFaultPort(store: f.base.task.store, loseFirstReply: true)
        f.workspace.installBusinessHistory(port)
        try await run("/undo", in: f.workspace)
        let history = try #require(f.workspace.businessHistory)
        let pending = try #require(history.pending)
        #expect(history.messageKey == "core.history.uncertain" && f.workspace.tasks.commandDraft == "/undo")
        #expect(!f.workspace.checkCanClose() && f.workspace.tasks.blocksReconnect?() == true)
        if replaceInput { f.workspace.tasks.commandDraft = "/undo" }
        f.workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        let value = try f.base.task.store.readCollection(object)
        #expect(value?.title == "A" && history.pending == nil && port.requests == [pending])
        #expect(f.workspace.tasks.commandDraft == (replaceInput ? "/undo" : ""))
        try await run("/redo", in: f.workspace)
        let redone = try f.base.task.store.readCollection(object)
        #expect(redone?.title == "B" && port.requests.count == 2)
    }

    @Test func unsupportedTopStopsWithoutSkippingAndDirtyDraftBlocksHistoryWrites() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        _ = try await f.create("A")
        try await f.command("/collection rename A --title B")
        try await f.command("/collection open B")
        let draft = try #require(f.collections.activeDraft)
        draft.title = "Uncommitted"
        try await run("/undo", in: f.workspace)
        #expect(f.workspace.businessHistory?.messageKey == "core.history.draftConflict" && draft.title == "Uncommitted")
        draft.title = "B"
        _ = try await f.create("Second object")
        try await run("/undo", in: f.workspace)
        #expect(f.workspace.businessHistory?.messageKey == "core.history.blocked")
        let state = try f.base.task.store.readBusinessHistory()
        guard case .blocked(let top) = state.undo else { Issue.record("Expected the latest unsupported change"); return }
        #expect(top.kind == .collection && state.events.map(\.kind) == [.collection, .collectionRename, .collection])
    }

    @Test func pipelineCompletionUndoLostReplyThenRedoUsesOriginalEffectAndKeepsDirtyEditor() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("Prepare release"), note = try f.seedRecord("Prepare note", body: "unchanged")
        f.task.session.beginEditing(item)
        try #require(f.command(#"/search query "Prepare" | search tasks | task complete"#))
        await f.workspace.pipeline.work?.value
        let initial = try f.task.store.readTask(item.occurrence.reference)
        let completed = try #require(initial)
        let originalRequest = try #require(f.task.port.requests.first)
        #expect(completed.occurrence.state == .completed)

        let port = BusinessHistoryFaultPort(store: f.task.store, loseFirstReply: true)
        f.workspace.installBusinessHistory(port)
        try await run("/undo", in: f.workspace)
        let history = try #require(f.workspace.businessHistory), pending = try #require(history.pending)
        let draft = try #require(f.task.session.activeEditDraft)
        draft.title = "Untouched local draft"
        f.task.session.commandDraft = "/undo"
        f.workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        let stored = try f.task.store.readTask(item.occurrence.reference)
        let undone = try #require(stored)
        #expect(history.pending == nil && port.requests == [pending] && f.task.session.commandDraft == "/undo")
        #expect(f.task.session.activeEditDraft === draft && draft.title == "Untouched local draft")
        #expect(undone.occurrence.state == .pending && undone.occurrence.facts.last?.restoration?.original == originalRequest.reference)
        try await run("/redo", in: f.workspace)
        #expect(history.messageKey == "core.history.draftConflict" && port.requests.count == 1)
        draft.title = draft.baseline.definition.title
        try await run("/redo", in: f.workspace)
        let after = try f.task.store.readTask(item.occurrence.reference)
        let preserved = try f.task.store.readRecord(note.metadata.reference.object)
        #expect(after?.occurrence.effectiveState == completed.occurrence.effectiveState && preserved == note)
        #expect(f.port.recordedRequests.count == 1 && f.task.port.requests == [originalRequest] && port.requests.count == 2)
    }

    @Test func directCompleteAndReopenExposeSameEffectAndDoNotRepeatNoChange() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Finish direct")
        try #require(f.command(#"/task complete "Finish direct""#))
        let complete = try f.task.store.readTask(item.occurrence.reference)
        try #require(f.command(#"/task complete "Finish direct""#))
        try #require(f.command(#"/task reopen "Finish direct""#))
        try await run("/undo", in: f.workspace)
        let current = try f.task.store.readTask(item.occurrence.reference)
        let events = try f.task.store.readBusinessHistory().events
        #expect(current?.occurrence.effectiveState == complete?.occurrence.effectiveState)
        #expect(events.map(\.kind) == [.undo, .taskState, .taskState, .task])
        #expect(events.first?.occurrence == item.occurrence.reference)
    }

    @Test func savedContentCommandsShareHistoryAndRecoverOriginalRecordRequest() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let task = try f.seedTask("Task document"), record = try f.seedRecord("Record document", body: "Body", table: "Earlier cell")
        try #require(f.command(#"/content block-add "Task document" --owner task --text "Later paragraph""#))
        try #require(f.command(#"/content cell-set "Record document" --owner record --table-index 1 --row-index 1 --column-index 1 --text "Later cell""#))
        let changed = try f.task.store.readRecord(record.metadata.reference.object)
        let later = try #require(changed)
        let port = BusinessHistoryFaultPort(store: f.task.store, loseFirstReply: true)
        f.workspace.installBusinessHistory(port)
        try await run("/undo", in: f.workspace)
        let history = try #require(f.workspace.businessHistory), pending = try #require(history.pending)
        f.task.session.commandDraft = "/undo"
        f.workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        let stored = try f.task.store.readRecord(record.metadata.reference.object)
        let restored = try #require(stored)
        #expect(restored.document.blocks == record.document.blocks && restored.document.version != record.document.version)
        #expect(restored.metadata.day == record.metadata.day && f.task.session.commandDraft == "/undo" && port.requests == [pending])
        try await run("/undo", in: f.workspace)
        let prior = try f.task.store.readTask(task.occurrence.reference)
        #expect(prior?.document.blocks == task.document.blocks && prior?.occurrence == task.occurrence)
        try await run("/redo", in: f.workspace)
        try await run("/redo", in: f.workspace)
        let redone = try f.task.store.readRecord(record.metadata.reference.object)
        #expect(redone?.document.blocks == later.document.blocks)
        #expect(history.snapshot?.events.prefix(6).map(\.kind) == [.redo, .redo, .undo, .undo, .recordEdit, .taskEdit])
    }

    @Test func scheduleUndoLostReplyRefreshesCurrentAndKeepsLaterInputAndFacts() async throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        try #require(f.command(#"/task create "Schedule recovery" --deadline-date 2026-11-02 --deadline-zone Asia/Shanghai --remind-at 2026-11-01T15:00:00Z"#))
        try #require(f.command(#"/task complete "Schedule recovery""#))
        let original = try f.task.store.readTarget(.name("Schedule recovery"))
        f.task.session.beginEditing(original)
        try #require(f.command("/task schedule @current --deadline-at 2026-11-03T09:10:00Z"))
        let changed = try f.task.store.readTarget(.name("Schedule recovery"))
        #expect(changed.occurrence.timing.schedule != original.occurrence.timing.schedule)
        let draft = try #require(f.task.session.activeEditDraft)
        draft.title = "Still editing"
        try await run("/undo", in: f.workspace)
        let history = try #require(f.workspace.businessHistory)
        #expect(history.messageKey == "core.history.draftConflict" && draft.title == "Still editing")
        draft.title = changed.definition.title

        let fault = BusinessHistoryFaultPort(store: f.task.store, loseFirstReply: true)
        f.workspace.installBusinessHistory(fault)
        try await run("/undo", in: f.workspace)
        let pending = try #require(history.pending)
        #expect(!f.workspace.checkCanClose())
        let restored = try f.task.store.readTarget(.name("Schedule recovery"))
        #expect(restored.occurrence.timing == original.occurrence.timing)
        #expect(restored.occurrence.facts == original.occurrence.facts && restored.document == original.document)
        f.task.session.commandDraft = "/undo"
        f.workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        #expect(history.pending == nil && f.task.session.commandDraft == "/undo" && fault.requests == [pending])
        #expect(f.task.session.activeEditDraft?.baseline == restored)
        try await run("/redo", in: f.workspace)
        let redone = try f.task.store.readTarget(.name("Schedule recovery"))
        #expect(f.task.session.activeEditDraft?.baseline == redone && f.task.session.commandDraft.isEmpty)
        #expect(redone.occurrence.timing == changed.occurrence.timing && redone.occurrence.facts == original.occurrence.facts)
        #expect(history.snapshot?.events.first?.schedule == changed.occurrence.timing.schedule)
    }

    private func run(_ source: String, in workspace: CoreWorkspaceSession) async throws {
        workspace.tasks.commandDraft = source
        try #require(workspace.tasks.submitCommand())
        await workspace.businessHistory?.work?.value
    }
}

private final class BusinessHistoryFaultPort: BusinessHistoryPersistencePort, @unchecked Sendable {
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var loseFirstReply: Bool
    private var recorded: [BusinessHistoryCommand] = []
    var requests: [BusinessHistoryCommand] { lock.withLock { recorded } }

    init(store: TemporaryTaskStore, loseFirstReply: Bool) { self.store = store; self.loseFirstReply = loseFirstReply }
    func readBusinessHistory() throws -> BusinessHistorySnapshot { try store.readBusinessHistory() }
    func commitBusinessHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied> {
        let lose = lock.withLock {
            recorded.append(command)
            let lose = loseFirstReply; loseFirstReply = false; return lose
        }
        let outcome = try store.commitBusinessHistory(command)
        return lose ? .indeterminate(command.reference) : outcome
    }
    func resolveBusinessHistory(_ request: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>? {
        try store.resolveBusinessHistory(request)
    }
}
