import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreDurablePipelineTests {
    private let source = #"/search query "prepare" | search tasks | task complete"#

    @Test func filteredLostReplyRemainsOriginalAfterTagRetirementAndReopening() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let task = try f.seedTask("Prepare target")
        let a = try f.seedPipelineTag("First", for: task)
        let b = try f.seedPipelineTag("Second", for: task)
        let fault = CorePipelineFaultPort(f.task.store, lose: .completed)
        f.workspace.pipeline.install(fault, library: f.task.library)
        let command = "/search query --types task --tags First,Second | search tasks | task complete"
        try #require(f.command(command))
        await f.workspace.pipeline.work?.value
        let id = try #require(f.workspace.pipeline.runID)
        let saved = try #require(try f.task.store.readPipelineRun(id))
        let receipt = try #require(saved.prepared)
        #expect(saved.phase == .completed && f.workspace.pipeline.phase == .unknown)
        #expect(saved.intent.tagBindings == [a.reference.object, b.reference.object])
        #expect(saved.tasks?.first?.locations == [.object] && f.port.recordedRequests.isEmpty)

        let retired = TagLifecycleEdit(expected: a.reference, newRevision: .fresh(), isRecycled: true, effectiveAt: try Instant(Date()))
        guard case .committed = try f.task.store.commitTag(.init(reference: f.task.request(), mutation: .lifecycle(retired))) else {
            Issue.record("Expected tag retirement"); return
        }
        let pending = try #require(f.workspace.pipeline.journal?.currentTicket(id))
        f.task.session.commandDraft = "/record create Later"
        f.workspace.invokePipelineControl(.resolve, run: id, ticket: pending)
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .completed && f.task.session.commandDraft == "/record create Later")
        try f.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? reopened.close() }
        let second = try CoreWorkspaceAssembly(tasks: CoreTaskSession(port: reopened, library: f.task.library),
            recordPort: reopened, objects: reopened, search: reopened, navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        second.tasks.commandDraft = "/pipeline resolve --run " + id.rawValue.uuidString
        try #require(second.tasks.submitCommand()); await second.pipeline.work?.value
        #expect(second.pipeline.journal?.selected == saved && second.pipeline.phase == .completed)
        let actual = try #require(try reopened.readTask(task.occurrence.reference))
        guard case .state(let edit) = receipt.mutation else { Issue.record("Expected the original completion"); return }
        #expect(actual.occurrence.facts.count == 1 && actual.occurrence.facts.last?.time == edit.fact)
    }

    @Test func explicitlySavedV2BindingResumesWithoutReRegisteringTheOldGrammar() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("prepare item")
        guard case .command(let command) = try CommandParser.parse(source) else { throw PipelineRunError.unsupportedPlan }
        let steps = try CommandBinder.bind(command, registrations: PipelineCompletionContract.legacyRegistrations).steps
        let intent = PipelineRunIntent(id: .fresh(), source: source, steps: steps,
            query: .init(query: .init(library: f.task.library, text: "prepare", localeIdentifier: "en_US")), submittedAt: try Instant(Date()))
        guard case .confirmed(let begun) = try f.task.store.beginPipelineRun(intent),
              case .confirmed = try f.task.store.updatePipelineRun(begun.version, .pause) else { throw PipelineRunError.invalidTransition }
        try f.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? reopened.close() }
        let workspace = try CoreWorkspaceAssembly(tasks: CoreTaskSession(port: reopened, library: f.task.library),
            recordPort: reopened, objects: reopened, search: reopened, navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        workspace.tasks.commandDraft = "/pipeline resume --run " + intent.id.rawValue.uuidString
        try #require(workspace.tasks.submitCommand())
        await workspace.pipeline.work?.value
        let resumed = try #require(try reopened.readPipelineRun(intent.id))
        #expect(resumed.phase == .completed && resumed.intent == intent)
        #expect(try reopened.readTask(item.occurrence.reference)?.occurrence.state == .completed)
    }

    @Test func inMemoryQueryKeepsTheSubmittedLocaleAndCannotRunFilteredCompletion() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare item")
        #expect(!f.command("/search query --types task | search tasks | task complete"))
        #expect(f.port.recordedRequests.isEmpty && f.workspace.pipeline.work == nil)
        f.workspace.updateSearchLocale("en_US")
        try #require(f.command(source))
        f.workspace.updateSearchLocale("tr_TR")
        await f.workspace.pipeline.work?.value
        #expect(f.port.recordedRequests.map(\.query.localeIdentifier) == ["en_US"])
        #expect(try f.task.store.readTask(item.occurrence.reference)?.occurrence.state == .completed)
    }

    @Test func pausedOriginalInputCanCloseAndExplicitResumeRebindsWithoutRepeatingSealedReads() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("prepare item")
        let fault = CorePipelineFaultPort(f.task.store, lose: .prepared)
        f.workspace.pipeline.install(fault, library: f.task.library)
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        let first = try #require(f.workspace.pipeline.runID)
        #expect(f.workspace.pipeline.phase == .unknown && !f.workspace.checkCanClose())
        #expect(f.task.session.commandDraft == source)
        let firstTicket = try #require(f.workspace.pipeline.journal?.currentTicket(first))
        let external = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        let externalRun = try external.readPipelineRun(first)
        let observed = try #require(externalRun)
        let stop = try external.updatePipelineRun(observed.version, .pause)
        guard case .confirmed(let paused) = stop else { Issue.record("Expected a durable pause"); return }
        try external.close()
        f.workspace.invokePipelineControl(.retry, run: first, ticket: firstTicket)
        await f.workspace.pipeline.work?.value
        let afterStaleRetry = try f.task.store.readPipelineRun(first)
        #expect(afterStaleRetry == paused && f.workspace.pipeline.phase == .unknown)
        f.workspace.invokePipelineControl(.resolve, run: first, ticket: firstTicket)
        await f.workspace.pipeline.work?.value
        let resolved = f.workspace.pipeline.journal?.selected
        let saved = try #require(resolved)
        #expect(saved.prepared != nil && saved.tasks?.count == 1)
        #expect(f.workspace.pipeline.phase == .paused && f.workspace.checkCanClose())
        let ticket = try #require(f.workspace.pipeline.journal?.currentTicket(first))
        #expect(f.workspace.pipeline.journal?.selected?.phase == .paused)
        try #require(f.workspace.prepareToClose())
        try f.task.store.close()

        let reopened = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? reopened.close() }
        let search = CoreSearchBarrierPort(reopened)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection()); navigation.selectedTab = .allItems
        let workspace = try CoreWorkspaceAssembly(tasks: CoreTaskSession(port: reopened, library: f.task.library),
            recordPort: reopened, objects: reopened, search: search, navigation: navigation).makeWorkspace()
        let runs = try #require(workspace.pipeline.journal?.runs)
        #expect(runs.map(\.id) == [first])
        #expect(search.recordedRequests.isEmpty && workspace.pipeline.journal?.selected == nil)
        let before = try reopened.readTask(item.occurrence.reference)
        #expect(before == item)
        workspace.invokePipelineControl(.resume, run: first, ticket: ticket)
        #expect(workspace.pipeline.work == nil)
        let discovered = try #require(runs.first)
        let journal = try #require(workspace.pipeline.journal)
        let freshTicket = journal.ticket(discovered)
        workspace.invokePipelineControl(.select, run: first, ticket: freshTicket)
        await workspace.pipeline.work?.value
        let actionID = ActionID("task.complete")
        let registered = try #require(workspace.registry.action(for: actionID))
        workspace.registry.register(BaseAction(id: actionID, englishTitle: "Unavailable", chineseTitle: "不可用",
            commandNames: [], category: .task, recordsUndo: false))
        workspace.tasks.commandDraft = "/pipeline resume"
        try #require(workspace.tasks.submitCommand())
        await workspace.pipeline.work?.value
        #expect(workspace.tasks.commandDraft == "/pipeline resume" && workspace.pipeline.journal?.selected == paused)
        workspace.registry.register(registered)
        workspace.tasks.commandDraft = source
        workspace.invokePipelineControl(.resume, run: first, ticket: freshTicket)
        await workspace.pipeline.work?.value
        let completed = try reopened.readTask(item.occurrence.reference)
        #expect(completed?.occurrence.state == .completed && completed?.occurrence.facts.count == 1)
        #expect(search.recordedRequests.isEmpty && workspace.pipeline.journal?.selected?.prepared == saved.prepared)
        #expect(workspace.tasks.commandDraft == source)
        let history = try reopened.readBusinessHistory()
        #expect(history.events.filter { $0.kind == .taskState }.count == 1)
    }

    @Test func stoppingControlAcknowledgesOnlyItsConfirmedGeneration() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("prepare item")
        let barrier = f.port.holdSearch("prepare")
        defer { barrier.release() }
        try #require(f.command(source))
        try await barrier.wait()
        try #require(f.command("/pipeline pause"))
        #expect(f.task.session.commandDraft == "/pipeline pause" && f.workspace.pipeline.phase == .stopping)
        f.task.session.commandDraft = "/pipeline pause"
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.journal?.selected?.phase == .paused)
        #expect(f.task.session.commandDraft == "/pipeline pause" && f.port.recordedRequests.count == 1)
        try #require(f.command("/pipeline resume"))
        await f.workspace.pipeline.work?.value
        #expect(f.task.session.commandDraft.isEmpty && f.workspace.pipeline.phase == .completed)
        #expect(f.port.recordedRequests.count == 2)
    }

    @Test func retainedControlSourceOrHandlerCannotCancelTheCurrentRun() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("prepare item")
        let barrier = f.port.holdSearch("prepare")
        defer { barrier.release() }
        let cancel = "/pipeline cancel"
        guard case .command(let syntax) = try CommandParser.parse(cancel) else { Issue.record("Expected a control command"); return }
        let bound = try f.workspace.registry.bindCoreCommand(syntax)
        let step = try #require(bound.steps.first)
        let old = f.workspace.registry.action(for: .init(step.registration.contract.id)) as? CorePipelineControlAction
        let retained = try #require(old)
        try #require(f.command(source))
        try await barrier.wait()
        #expect(throws: CorePipelineFailure.self) { try retained.performCommand(step, source: cancel) }
        #expect(f.workspace.pipeline.phase == .running && f.task.session.commandDraft == source)
        f.workspace.registry.register(CorePipelineControlAction(.cancel, workspace: f.workspace))
        f.task.session.commandDraft = cancel
        #expect(throws: CorePipelineFailure.self) { try retained.performCommand(step, source: cancel) }
        #expect(f.workspace.pipeline.phase == .running && f.task.session.commandDraft == cancel)
        try #require(f.task.session.submitCommand())
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.journal?.selected?.phase == .cancelled && f.task.session.commandDraft.isEmpty)
    }

    @Test func lostCommitReplyResolvesOnceAndOldTicketCannotChangeLaterRun() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("prepare item")
        let fault = CorePipelineFaultPort(f.task.store, lose: .completed)
        f.workspace.pipeline.install(fault, library: f.task.library)
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        let first = try #require(f.workspace.pipeline.runID)
        let journal = try #require(f.workspace.pipeline.journal)
        let ticket = try #require(journal.currentTicket(first))
        let afterCommit = try f.task.store.readTask(item.occurrence.reference)
        #expect(afterCommit?.occurrence.state == .completed && !f.workspace.checkCanClose())
        f.task.session.commandDraft = source
        f.workspace.invokePipelineControl(.resolve, run: first, ticket: ticket)
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .completed && f.task.session.commandDraft == source)
        #expect(f.port.recordedRequests.count == 1)
        let barrier = f.port.holdSearch("prepare")
        defer { barrier.release() }
        try #require(f.command(source))
        try await barrier.wait()
        f.workspace.invokePipelineControl(.cancel, run: first, ticket: ticket)
        #expect(f.workspace.pipeline.phase == .running)
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.messageKey == "core.pipeline.noChange")
        let unchanged = try f.task.store.readTask(item.occurrence.reference)
        #expect(unchanged == afterCommit)
    }

    @Test func closingTheListSuppressesALatePresentationAndAReadFailureKeepsItsOwnFeedback() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("prepare item")
        let adapter = CorePipelineFaultPort(f.task.store, lose: .none)
        f.workspace.pipeline.install(adapter, library: f.task.library)
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        let journal = try #require(f.workspace.pipeline.journal)
        let completed = journal.selected
        #expect(completed?.phase == .completed)
        let list = "/pipeline runs"
        try #require(f.command(list))
        await f.workspace.pipeline.work?.value
        #expect(journal.isPresented)

        let barrier = CoreSearchBarrier()
        defer { barrier.release() }
        adapter.onNextList { barrier.pause() }
        try #require(f.command(list))
        try await barrier.wait()
        #expect(!f.command("/pipeline status"))
        #expect(f.task.session.commandDraft == "/pipeline status" && f.workspace.pipeline.phase == .completed)
        f.workspace.invokePipelineControl(.close)
        #expect(!journal.isPresented)
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(!journal.isPresented && journal.selected == completed)

        adapter.onNextList { throw TaskPersistenceError.unavailable }
        try #require(f.command(list))
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.messageKey == "core.pipeline.readFailed" && f.task.session.commandDraft == list)
        #expect(!journal.isPresented && journal.selected == completed && f.workspace.pipeline.phase == .completed)

        adapter.onNextRead { throw TaskPersistenceError.unavailable }
        let stop = "/pipeline cancel --run \(InvocationID.fresh().rawValue.uuidString)"
        try #require(f.command(stop))
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.messageKey == "core.pipeline.readFailed" && f.task.session.commandDraft == stop)
        #expect(journal.selected == completed && f.workspace.pipeline.phase == .completed)
    }

    @Test func aReplacedCompletionHandlerCannotCommitAfterDurablePreparation() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("prepare item")
        let adapter = CorePipelineFaultPort(f.task.store, lose: .none)
        f.workspace.pipeline.install(adapter, library: f.task.library)
        let barrier = CoreSearchBarrier()
        defer { barrier.release() }
        adapter.onNextPreparation { barrier.pause() }
        try #require(f.command(source))
        try await barrier.wait()
        f.workspace.registry.register(CoreTaskAction(.complete, session: f.task.session))
        barrier.release()
        await f.workspace.pipeline.work?.value
        let current = try f.task.store.readTask(item.occurrence.reference)
        #expect(current == item && f.task.session.commandDraft == source)
        #expect(f.workspace.pipeline.journal?.selected?.prepared != nil)
        #expect(f.workspace.messageKey == "core.pipeline.sessionChanged")
        try #require(f.command("/pipeline resume"))
        await f.workspace.pipeline.work?.value
        let resumed = try f.task.store.readTask(item.occurrence.reference)
        #expect(resumed?.occurrence.state == .completed && f.port.recordedRequests.count == 1)
    }
}

private final class CorePipelineFaultPort: PipelineRunPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lose: PipelineRunPhaseOrPreparation
    private let lock = NSLock()
    private var nextList: (@Sendable () throws -> Void)?
    private var nextRead: (@Sendable () throws -> Void)?
    private var afterPreparation: (@Sendable () -> Void)?

    enum PipelineRunPhaseOrPreparation: Sendable { case none, prepared, completed }

    init(_ store: TemporaryTaskStore, lose: PipelineRunPhaseOrPreparation) { self.store = store; self.lose = lose }
    func beginPipelineRun(_ intent: PipelineRunIntent) throws -> PipelineRunWrite { try store.beginPipelineRun(intent) }
    func readPipelineSearch(_ version: PipelineRunVersion, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        try store.readPipelineSearch(version, cancellation: cancellation)
    }
    func readPipelineRun(_ id: InvocationID) throws -> PipelineRunSnapshot? {
        let operation = lock.withLock {
            defer { nextRead = nil }
            return nextRead
        }
        try operation?()
        return try store.readPipelineRun(id)
    }
    func onNextList(_ operation: @escaping @Sendable () throws -> Void) { lock.withLock { nextList = operation } }
    func onNextRead(_ operation: @escaping @Sendable () throws -> Void) { lock.withLock { nextRead = operation } }
    func onNextPreparation(_ operation: @escaping @Sendable () -> Void) { lock.withLock { afterPreparation = operation } }
    func listPipelineRuns(limit: Int, before: Int64?) throws -> [PipelineRunSummary] {
        let operation = lock.withLock {
            defer { nextList = nil }
            return nextList
        }
        try operation?()
        return try store.listPipelineRuns(limit: limit, before: before)
    }
    func updatePipelineRun(_ version: PipelineRunVersion, _ update: PipelineRunUpdate) throws -> PipelineRunWrite {
        let saved = try store.updatePipelineRun(version, update)
        if case .prepare = update {
            let operation = lock.withLock {
                defer { afterPreparation = nil }
                return afterPreparation
            }
            operation?()
        }
        switch (lose, update, saved) {
        case (.prepared, .prepare, .confirmed): return .unknown
        case (.completed, .commit, .confirmed(let value)):
            if case .alreadyCommitted = value.result { return .unknown }
            return saved
        default: return saved
        }
    }
}
