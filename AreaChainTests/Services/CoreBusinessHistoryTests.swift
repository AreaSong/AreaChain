import ApplicationCore
import CoreContracts
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreBusinessHistoryTests {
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
