import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskParentHistoryWorkspaceTests {
    @Test(arguments: [true, false])
    func unknownUndoKeepsItsOriginalRequestAndLeavesTheOpenBodyAlone(savedBeforeReply: Bool) async throws {
        let f = try CoreTaskSessionFixture(directStore: true)
        defer { f.close() }
        let workspace = try CoreWorkspaceAssembly(tasks: f.session, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let root = try f.seed("History parent"), child = try f.seed("History child")
        let tasks = workspace.tasks
        tasks.commandDraft = #"/task parent "History child" --parent "History parent""#
        try #require(tasks.submitCommand())
        tasks.beginEditing(child)
        let draft = try #require(tasks.activeEditDraft)
        draft.body = "Unsubmitted body"

        let retryGate = CoreSearchBarrier()
        defer { retryGate.release() }
        let port = ParentReplyPort(f.store, savedBeforeReply: savedBeforeReply, retryGate: retryGate)
        workspace.installBusinessHistory(port)
        let history = try #require(workspace.businessHistory)
        tasks.commandDraft = "/undo"
        try #require(tasks.submitCommand())
        await history.work?.value
        let original = try #require(history.pendingParent)
        let target = child.definition.reference.object
        let read = try f.store.readTaskRelations(target, limit: 1)
        #expect(read.assignment.parent == (savedBeforeReply ? nil : root.definition.reference.object))

        tasks.commandDraft = savedBeforeReply ? "/history resolve" : "/history retry"
        try #require(tasks.submitCommand())
        if !savedBeforeReply { try await retryGate.wait() }
        tasks.commandDraft = "Later input"
        retryGate.release()
        await history.work?.value
        #expect(history.pendingReference == nil && tasks.commandDraft == "Later input")
        #expect(tasks.activeEditDraft === draft && draft.body == "Unsubmitted body")
        #expect(tasks.taskParents.relations?.assignment.parent == nil)
        #expect(try f.store.readTask(child.occurrence.reference) == child)
        let reuses = port.requests.allSatisfy { $0 == original }
        #expect(reuses && port.requests.count == (savedBeforeReply ? 1 : 2))
    }
}

private final class ParentReplyPort: BusinessHistoryPersistencePort, TaskParentHistoryPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private let savedBeforeReply: Bool
    private let retryGate: CoreSearchBarrier
    private var attempts: [TaskParentHistoryCommand] = []

    init(_ store: TemporaryTaskStore, savedBeforeReply: Bool, retryGate: CoreSearchBarrier) {
        self.store = store; self.savedBeforeReply = savedBeforeReply; self.retryGate = retryGate
    }

    var requests: [TaskParentHistoryCommand] { lock.withLock { attempts } }
    func readBusinessHistory() throws -> BusinessHistorySnapshot { try store.readBusinessHistory() }
    func commitBusinessHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied> {
        try store.commitBusinessHistory(command)
    }
    func resolveBusinessHistory(_ ref: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>? {
        try store.resolveBusinessHistory(ref)
    }
    func commitTaskParentHistory(_ command: TaskParentHistoryCommand) throws -> CommitOutcome<TaskParentHistoryApplied> {
        let first = lock.withLock { attempts.append(command); return attempts.count == 1 }
        if first {
            if savedBeforeReply { _ = try store.commitTaskParentHistory(command) }
            return .indeterminate(command.reference)
        }
        retryGate.pause()
        return try store.commitTaskParentHistory(command)
    }
    func resolveTaskParentHistory(_ ref: CommitRequestRef) throws -> CommitOutcome<TaskParentHistoryApplied>? {
        try store.resolveTaskParentHistory(ref)
    }
}
