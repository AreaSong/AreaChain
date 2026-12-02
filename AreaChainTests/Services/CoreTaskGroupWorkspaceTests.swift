import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskGroupWorkspaceTests {
    @Test func dirtyMemberRejectsBeforeReadingTheClockOrPreparingARequest() async throws {
        let fixture = try CoreTaskSessionFixture(directStore: true)
        defer { fixture.close() }
        _ = try fixture.seed("Group root")
        let child = try fixture.seed("Group child"), tasks = fixture.session
        tasks.commandDraft = #"/task parent "Group child" --parent "Group root""#
        try #require(tasks.submitCommand())
        tasks.beginEditing(child)
        let draft = try #require(tasks.activeEditDraft)
        draft.body = "Unsubmitted child draft"
        var calls = 0
        tasks.taskGroup.clock = { calls += 1; throw TaskGroupFailure.invalidRequest }
        let before = try fixture.store.readBusinessHistory().total
        let command = #"/task complete-group "Group root""#
        tasks.commandDraft = command
        try #require(tasks.submitCommand())
        await tasks.taskGroup.work?.value
        #expect(calls == 0 && tasks.taskGroup.pending == nil)
        #expect(tasks.messageKey == "core.history.draftConflict" && tasks.commandDraft == command)
        #expect(tasks.activeEditDraft === draft && draft.body == "Unsubmitted child draft")
        #expect(try fixture.store.readBusinessHistory().total == before)
    }

    @Test func ordinaryUndoAndRedoUseOneGroupEffectAndKeepTheOriginalCompletionTime() async throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let assembly = try CoreWorkspaceAssembly(port: fixture.store, library: fixture.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let workspace = assembly.makeWorkspace()
        let root = try fixture.seed("Group root"), child = try fixture.seed("Group child")
        try #require(submit(#"/task parent "Group child" --parent "Group root""#, including: workspace))
        try #require(submit(#"/task complete-group "Group root""#, including: workspace))
        await workspace.tasks.taskGroup.work?.value
        let complete = try #require(try fixture.store.readOccurrence(child.occurrence.reference))
        #expect(complete.state == .completed)
        let history = try #require(workspace.businessHistory)
        let count = try fixture.store.readBusinessHistory().total

        try #require(submit("/undo", including: workspace))
        await history.work?.value
        #expect(try fixture.store.readOccurrence(root.occurrence.reference)?.state == .pending)
        #expect(try fixture.store.readOccurrence(child.occurrence.reference)?.state == .pending)
        #expect(try fixture.store.readBusinessHistory().total == count + 1)

        try #require(submit("/redo", including: workspace))
        await history.work?.value
        #expect(try fixture.store.readOccurrence(child.occurrence.reference)?.effectiveState == complete.effectiveState)
        #expect(try fixture.store.readBusinessHistory().total == count + 2)
        #expect(workspace.tasks.commandDraft.isEmpty && history.pendingReference == nil)
    }

    @Test(arguments: [true, false])
    func unknownGroupResolvesOrRetriesOnlyItsOriginalRequestAndLeavesLaterInput(savedBeforeReply: Bool) async throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let barrier = CoreSearchBarrier(), committing = CoreSearchBarrier(), retrying = CoreSearchBarrier()
        defer { barrier.release(); committing.release(); retrying.release() }
        let port = GroupFaultPort(fixture.store, savedBeforeReply: savedBeforeReply, barrier: barrier, firstWrite: committing)
        let tasks = CoreTaskSession(port: port, library: fixture.library)
        var time = try Instant(Date(timeIntervalSinceReferenceDate: 86_399))
        var readsOfClock = 0
        tasks.taskGroup.clock = { readsOfClock += 1; return time }
        let root = try fixture.seed("Group root"), child = try fixture.seed("Group child")
        let assignment = try fixture.store.readTaskRelations(child.definition.reference.object, limit: 1)
        let link = TaskParentRequest(reference: fixture.request(), child: child.definition.reference.object,
            parent: root.definition.reference.object, context: .init(expectedRevision: assignment.assignment.revision, newRevision: .fresh()))
        try #require(try isCommitted(fixture.store.commitTaskParent(link)))

        tasks.commandDraft = #"/task complete-group "Group root""#
        try #require(tasks.submitCommand())
        try await barrier.wait()
        #expect(readsOfClock == 0)
        time = try Instant(Date(timeIntervalSinceReferenceDate: 86_401))
        let preparedAt = time
        barrier.release()
        try await committing.wait()
        let inFlight = try #require(tasks.taskGroup.pending?.request.reference)
        #expect(tasks.taskGroup.recoveryIsBlocked)
        for command in ["/task resolve", "/task retry"] {
            tasks.commandDraft = command
            #expect(!tasks.submitCommand() && tasks.commandDraft == command)
            #expect(tasks.messageKey == "core.task.complete-group.committing")
            #expect(tasks.taskGroup.pending?.request.reference == inFlight && port.requests.count == 1)
        }
        tasks.commandDraft = "later page input"
        committing.release()
        await tasks.taskGroup.work?.value
        let original = try #require(tasks.taskGroup.pending?.request)
        #expect(tasks.commandDraft == "later page input" && tasks.hasPendingWrite && !tasks.taskGroup.recoveryIsBlocked)
        #expect(try fixture.store.readOccurrence(child.occurrence.reference)?.state == (savedBeforeReply ? .completed : .pending))
        #expect(port.requests == [original])
        #expect(original.proposal.fact.occurredAt == .known(preparedAt))
        #expect(readsOfClock == 1)

        time = try Instant(Date(timeIntervalSinceReferenceDate: 172_900))
        let current = try fixture.store.readTarget(.occurrence(child.occurrence.reference))
        tasks.beginEditing(current)
        let draft = try #require(tasks.activeEditDraft)
        draft.body = "Later unsaved group member"
        if !savedBeforeReply {
            tasks.commandDraft = "/task retry"
            try #require(tasks.submitCommand())
            await tasks.taskGroup.work?.value
            #expect(tasks.messageKey == "core.history.draftConflict" && tasks.commandDraft == "/task retry")
            #expect(tasks.taskGroup.pending?.request == original && port.requests == [original])
            #expect(draft.body == "Later unsaved group member")
            try tasks.discardOccurrenceDraft(child.occurrence.reference)
        }
        tasks.commandDraft = savedBeforeReply ? "/task resolve" : "/task retry"
        if !savedBeforeReply { port.holdRetry(on: retrying) }
        try #require(tasks.submitCommand())
        if !savedBeforeReply { try await retrying.wait() }
        tasks.commandDraft = "newer text during recovery"
        retrying.release()
        await tasks.taskGroup.work?.value
        #expect(tasks.commandDraft == "newer text during recovery" && !tasks.hasPendingWrite)
        #expect(try fixture.store.readOccurrence(child.occurrence.reference)?.state == .completed)
        let reused = port.requests.allSatisfy { $0 == original }
        #expect(reused && port.requests.count == (savedBeforeReply ? 1 : 2))
        #expect(readsOfClock == 1)
        if savedBeforeReply { #expect(tasks.activeEditDraft === draft && draft.body == "Later unsaved group member") }
    }

    @Test func closingLibrarySignalsPreparationBeforeClosingTheStore() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        var port: GroupFaultPort?
        var cancelledBeforeClose = false
        let ordinary = OrdinaryLibraryWorkspaceSession(slot: fixture.slot, closeStore: { store in
            cancelledBeforeClose = port?.waitingToken?.isCancelled == true
            try store.close()
        })
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: ordinary)
        await ordinary.work?.value
        let workspace = try #require(ordinary.workspace)
        try #require(submit(#"/task create "Group root""#, including: workspace))
        let store = try #require(workspace.tasks.port as? TemporaryTaskStore)
        let held = GroupFaultPort(store, savedBeforeReply: false, holdAfterRead: true)
        port = held
        workspace.tasks.installReplacementPort(held)

        try #require(submit(#"/task complete-group "Group root""#, including: workspace))
        for _ in 0..<1000 {
            if held.waitingToken != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(held.waitingToken != nil && workspace.tasks.taskGroup.pending == nil)
        let work = workspace.tasks.taskGroup.work
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: ordinary))
        await work?.value
        #expect(cancelledBeforeClose && held.requests.isEmpty && ordinary.workspace == nil)
    }

    private func isCommitted<Value>(_ outcome: CommitOutcome<Value>) -> Bool {
        if case .committed = outcome { return true }; return false
    }

    private func submit(_ value: String, including workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.commandDraft = value
        return workspace.tasks.submitCommand()
    }
}

private final class GroupFaultPort: TaskAggregatePersistencePort, TaskGroupPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let savedBeforeReply: Bool
    private let barrier: CoreSearchBarrier?
    private let holdAfterRead: Bool
    private let firstWrite: CoreSearchBarrier?
    private let lock = NSLock()
    private var attempts: [TaskGroupRequest] = []
    private var heldToken: ContentSearchCancellation?
    private var retryBarrier: CoreSearchBarrier?

    init(_ store: TemporaryTaskStore, savedBeforeReply: Bool, barrier: CoreSearchBarrier? = nil, holdAfterRead: Bool = false,
         firstWrite: CoreSearchBarrier? = nil) {
        self.store = store; self.savedBeforeReply = savedBeforeReply; self.barrier = barrier; self.holdAfterRead = holdAfterRead
        self.firstWrite = firstWrite
    }

    var requests: [TaskGroupRequest] { lock.withLock { attempts } }
    var waitingToken: ContentSearchCancellation? { lock.withLock { heldToken } }
    func holdRetry(on barrier: CoreSearchBarrier) { lock.withLock { retryBarrier = barrier } }
    func readTask(_ ref: OccurrenceRef) throws -> TaskAggregateSnapshot? { try store.readTask(ref) }
    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot { try store.readTarget(lookup) }
    func listTasks(limit: Int, after: OccurrenceRef?) throws -> TaskAggregatePage { try store.listTasks(limit: limit, after: after) }
    func commit(_ request: LocalTaskRequest) throws -> CommitOutcome<TaskAggregateSnapshot> { try store.commit(request) }
    func resolve(_ request: CommitRequestRef) throws -> CommitOutcome<TaskAggregateSnapshot>? { try store.resolve(request) }
    func readTaskGroup(_ root: OccurrenceRef, cancellation: ContentSearchCancellation?) throws -> TaskGroupSnapshot {
        let snapshot = try store.readTaskGroup(root, cancellation: cancellation)
        if holdAfterRead {
            lock.withLock { heldToken = cancellation }
            let limit = ContinuousClock.now + .seconds(2)
            while cancellation?.isCancelled != true && ContinuousClock.now < limit {
                Thread.sleep(forTimeInterval: 0.002)
            }
            if cancellation?.isCancelled == true { throw ContentSearchError.cancelled }
            throw TaskGroupFailure.incompleteTree
        } else { barrier?.pause() }
        return snapshot
    }
    func commitTaskGroup(_ request: TaskGroupRequest, requiring selection: TaskListFilterSelection?,
                         cancellation: ContentSearchCancellation?) throws -> CommitOutcome<TaskGroupResult> {
        let first = lock.withLock { attempts.append(request); return attempts.count == 1 }
        if first {
            firstWrite?.pause()
            if savedBeforeReply { _ = try store.commitTaskGroup(request, requiring: selection, cancellation: cancellation) }
            return .indeterminate(request.reference)
        }
        let gate = lock.withLock { retryBarrier }
        gate?.pause()
        return try store.commitTaskGroup(request, requiring: selection, cancellation: cancellation)
    }
    func resolveTaskGroup(_ request: CommitRequestRef) throws -> CommitOutcome<TaskGroupResult>? {
        try store.resolveTaskGroup(request)
    }
}
