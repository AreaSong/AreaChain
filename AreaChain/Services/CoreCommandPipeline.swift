import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CorePipelineContext {
    let id: InvocationID
    let submission: CoreCommandSubmission?
    let library: LibraryID
    let taskPort: UUID
    let searchPort: UUID
    let query: ContentSearchQuery
    let time: Instant
    var searchBudget: ContentSearchBudget?
    var durableSearch: (() async throws -> ContentSearchSnapshot)?
    var durableWrite: (() async throws -> CoreTaskWriteConfirmation)?
}

struct CoreTaskWriteConfirmation {
    let outcome: CommitOutcome<TaskAggregateSnapshot>
    let refreshed: Bool
}

struct CoreTaskPipelineCompletion {
    let request: CommitRequestRef
    let time: Instant
    let target: TaskCompletionTargetRevision
}

enum CorePipelineValue {
    case none
    case search(ContentSearchSnapshot)
    case tasks(query: ContentSearchQuery, hits: [ContentSearchHit])
    case write(CoreTaskWriteConfirmation)

    var port: CommandPortType {
        switch self {
        case .none, .write: .none
        case .search: .contentSearch
        case .tasks: .taskSearchMatches
        }
    }
}

enum CorePipelineFailure: Error {
    case invalidPlan, sessionChanged, partialSearch, noTask, multipleTasks, staleMatch
    case unknown(CommitRequestRef)

    var messageKey: String {
        switch self {
        case .invalidPlan: "core.pipeline.invalid"
        case .sessionChanged: "core.pipeline.sessionChanged"
        case .partialSearch: "content.search.partial"
        case .noTask: "core.pipeline.noTask"
        case .multipleTasks: "core.pipeline.multipleTasks"
        case .staleMatch: "core.pipeline.staleMatch"
        case .unknown: "core.pipeline.unknown"
        }
    }
}

@MainActor protocol CorePipelineAction: CoreCommandAction {
    var supportsPipeline: Bool { get }
    var pipelineRegistration: CommandRegistration { get }
    func performPipeline(_ step: BoundCommandStep, input: CorePipelineValue, context: CorePipelineContext) async throws -> CorePipelineValue
}

extension CorePipelineAction {
    var pipelineRegistration: CommandRegistration { registration }
}

/// 每次运行持有已经绑定的动作实例。提示和命令缓冲只投影状态。
@MainActor @Observable
final class CoreCommandPipeline {
    enum Phase: Equatable { case idle, running, stopping, paused, completed, failed, cancelled, unknown }

    var phase = Phase.idle
    var completedSteps = 0
    var request: CommitRequestRef?
    var work: Task<Void, Never>?
    private(set) var write: CoreTaskWriteConfirmation?
    var messageKey = "core.pipeline.idle"
    var context: CorePipelineContext?
    private(set) var journal: CorePipelineJournal?
    var stopRequested: CorePipelineControlOperation?
    var stopSubmission: CoreCommandSubmission?
    var activeJournalRun: InvocationID?
    @ObservationIgnored private var terminalAction: (registration: CommandRegistration, action: any CorePipelineAction)?

    var runID: InvocationID? { journal?.unresolved ?? context?.id ?? journal?.selected?.intent.id }
    var requiresSettlement: Bool { work != nil || journal?.unresolved != nil || (context?.durableWrite == nil && request != nil) }

    func install(_ port: (any PipelineRunPersistencePort)?, library: LibraryID) {
        guard !requiresSettlement else { return }
        journal = port.map { .init(port: $0, library: library) }
        context = nil; request = nil; write = nil; terminalAction = nil; completedSteps = 0
        phase = .idle; messageKey = "core.pipeline.idle"
    }

    var closeSubmission: CoreCommandSubmission? {
        guard !requiresSettlement, let context, let submission = context.submission,
              let stored = journal?.selected, stored.intent.id == context.id, stored.intent.query.query.library == context.library,
              stored.intent.source.utf8.elementsEqual(submission.source.utf8) else { return nil }
        return submission
    }

    func start(_ plan: BoundCommandPipeline, in workspace: CoreWorkspaceSession) throws -> CoreCommandResult {
        guard !requiresSettlement else { return feedback(success: false) }
        let submission = workspace.tasks.commandBuffer.capture(plan.syntax.source)
        guard workspace.tasks.commandBuffer.matches(submission), let search = workspace.search else {
            throw CorePipelineFailure.sessionChanged
        }
        let actions = try actions(for: plan.steps, in: workspace)
        guard let first = plan.steps.first, first.registration == PipelineCompletionContract.query else { throw CorePipelineFailure.invalidPlan }
        let input: CoreSearchCommandInput
        do { input = try CoreSearchCommandInput(first, workspace: workspace) }
        catch LibraryTagError.unavailable { return .init(success: false, messageKey: "content.search.unavailableTag") }
        guard let query = input.value.query else { throw CorePipelineFailure.invalidPlan }
        guard workspace.tasks.commandBuffer.matches(submission) else { throw CorePipelineFailure.sessionChanged }
        if let journal, plan.steps.count == PipelineCompletionContract.registrations.count {
            guard plan.steps.map(\.registration) == PipelineCompletionContract.registrations else { throw CorePipelineFailure.invalidPlan }
            let intent = try PipelineRunIntent(id: .fresh(), source: plan.syntax.source, steps: plan.steps,
                query: .init(query: query, budget: search.budget), submittedAt: Instant(Date()), tagBindings: input.tagBindings)
            startJournal(intent, submission: submission, journal: journal, in: workspace)
            return feedback(success: true)
        }
        guard !query.hasFilters else { throw CorePipelineFailure.invalidPlan }
        let run = try CorePipelineContext(id: .fresh(), submission: submission, library: workspace.library,
            taskPort: workspace.tasks.documentPortGeneration, searchPort: search.portGeneration,
            query: query, time: Instant(Date()))
        context = run; completedSteps = 0; write = nil
        if let step = plan.steps.last, let action = actions.last { terminalAction = (step.registration, action) }
        phase = .running; messageKey = "core.pipeline.running"
        work = Task { [weak self, weak workspace] in
            guard let self else { return }
            defer { self.work = nil }
            guard let workspace else { return }
            do {
                let value = try await self.execute(plan.steps, actions: actions, context: run, workspace: workspace)
                self.finish(value, in: workspace)
            } catch { self.stop(error, in: workspace) }
        }
        return feedback(success: true)
    }

    func actions(for steps: [BoundCommandStep], in workspace: CoreWorkspaceSession) throws -> [any CorePipelineAction] {
        try steps.map { step in
            guard let action = workspace.registry.action(for: .init(step.registration.contract.id)) as? any CorePipelineAction,
                  accepts(step.registration, for: action) else { throw CorePipelineFailure.invalidPlan }
            return action
        }
    }

    private func accepts(_ registration: CommandRegistration, for action: any CorePipelineAction) -> Bool {
        action.supportsPipeline && (action.pipelineRegistration == registration ||
            (registration == PipelineCompletionContract.legacyQuery && action.pipelineRegistration == PipelineCompletionContract.query))
    }

    func execute(_ steps: [BoundCommandStep], actions: [any CorePipelineAction], context: CorePipelineContext,
                 workspace: CoreWorkspaceSession) async throws -> CorePipelineValue {
        var value = CorePipelineValue.none
        for (step, action) in zip(steps, actions) {
            try Task.checkCancellation()
            guard matches(context, in: workspace),
                  workspace.registry.action(for: .init(step.registration.contract.id)) === action,
                  accepts(step.registration, for: action) else { throw CorePipelineFailure.sessionChanged }
            guard value.port == step.registration.syntax.input else { throw CorePipelineFailure.invalidPlan }
            if context.durableWrite != nil, let stored = journal?.selected, stored.intent.id == context.id,
               let output = sealedOutput(step.registration.syntax.output, in: stored) {
                value = output
            } else {
                value = try await action.performPipeline(step, input: value, context: context)
                if context.durableWrite != nil { try await checkpoint(value, in: workspace, context: context) }
            }
            guard value.port == step.registration.syntax.output else { throw CorePipelineFailure.invalidPlan }
            // 写入取得实据后即使停止请求已抵达，也须保留实际效果。
            if value.port != .none {
                try Task.checkCancellation()
                guard matches(context, in: workspace), workspace.registry.action(for: .init(step.registration.contract.id)) === action
                    else { throw CorePipelineFailure.sessionChanged }
            }
            completedSteps += 1
        }
        return value
    }

    private func sealedOutput(_ port: CommandPortType, in run: PipelineRunSnapshot) -> CorePipelineValue? {
        switch port {
        case .contentSearch: return run.search.map(CorePipelineValue.search)
        case .taskSearchMatches: return run.tasks.map { .tasks(query: run.intent.query.query, hits: $0) }
        default: return nil
        }
    }

    private func checkpoint(_ value: CorePipelineValue, in workspace: CoreWorkspaceSession, context: CorePipelineContext) async throws {
        let update: PipelineRunUpdate
        switch value {
        case .search(let snapshot): update = .search(snapshot)
        case .tasks(_, let hits): update = .tasks(hits)
        case .write, .none: return
        }
        try Task.checkCancellation()
        guard matches(context, in: workspace), let journal, let run = journal.selected, run.intent.id == context.id else {
            throw CorePipelineFailure.sessionChanged
        }
        _ = try await journal.update(update, from: run)
    }

    func control(_ operation: CorePipelineControlOperation, expectedRun: InvocationID?, ticket: CorePipelineControlTicket? = nil,
                 explicit: Bool = false, before: Int64? = nil, submission: CoreCommandSubmission? = nil,
                 in workspace: CoreWorkspaceSession) -> CoreCommandResult {
        if operation == .close, let journal {
            journal.closePresentation()
            acknowledge(submission, in: workspace)
            return .init(success: true, messageKey: "core.pipeline.closed")
        }
        if let journal, usesJournal(operation, id: expectedRun, explicit: explicit) {
            return journalControl(operation, id: expectedRun, ticket: ticket, explicit: explicit, before: before,
                submission: submission, journal: journal, in: workspace)
        }
        guard expectedRun == runID else { return .init(success: false, messageKey: "core.pipeline.sessionChanged") }
        switch operation {
        case .status: break
        case .cancel:
            guard let work else { return feedback(success: false) }
            phase = .stopping; messageKey = "core.pipeline.stopping"; work.cancel()
        case .resolve, .retry:
            guard phase == .unknown, let request, let context, matches(context, in: workspace) else { return feedback(success: false) }
            if operation == .retry, !canRetry(in: workspace) {
                return .init(success: false, messageKey: "core.pipeline.sessionChanged")
            }
            phase = .running
            do {
                guard let value = try workspace.tasks.resumePipelineWrite(request, retry: operation == .retry) else {
                    phase = .unknown; messageKey = "core.pipeline.notRecorded"
                    return feedback(success: false)
                }
                completedSteps += 1
                finish(.write(value), in: workspace)
            } catch { stop(error, in: workspace) }
        case .runs, .select, .pause, .resume, .close: return .init(success: false, messageKey: "core.pipeline.unavailable")
        }
        let handled = operation == .status || phase == .stopping || phase == .completed
        if handled { acknowledge(submission, in: workspace) }
        return feedback(success: handled)
    }

    func acknowledge(_ submission: CoreCommandSubmission?, in workspace: CoreWorkspaceSession) {
        if let submission { workspace.tasks.commandBuffer.acknowledge(submission) }
    }

    private func canRetry(in workspace: CoreWorkspaceSession) -> Bool {
        guard let terminalAction else { return false }
        return workspace.registry.action(for: .init(terminalAction.registration.contract.id)) === terminalAction.action &&
            terminalAction.action.registration == terminalAction.registration && terminalAction.action.supportsPipeline
    }

    func matches(_ context: CorePipelineContext, in workspace: CoreWorkspaceSession) -> Bool {
        workspace.library == context.library && workspace.tasks.documentPortGeneration == context.taskPort &&
            workspace.search?.portGeneration == context.searchPort
    }

    func finish(_ value: CorePipelineValue, in workspace: CoreWorkspaceSession) {
        request = nil
        terminalAction = nil
        phase = .completed
        switch value {
        case .write(let receipt):
            write = receipt
            if case .noChange = receipt.outcome { messageKey = "core.pipeline.noChange" }
            else { messageKey = receipt.refreshed ? "core.pipeline.completed" : "core.tasks.savedRefreshFailed" }
        case .tasks(_, let hits): messageKey = hits.isEmpty ? "core.pipeline.noTask" : "core.pipeline.filtered"
        case .none, .search: messageKey = "core.pipeline.completed"
        }
        acknowledge(context?.submission, in: workspace)
        workspace.tasks.reportFeedback(feedback(success: true))
        if stopRequested != nil { workspace.tasks.reportFeedback("core.pipeline.stopTooLate") }
    }

    func stop(_ error: Error, in workspace: CoreWorkspaceSession) {
        if case CorePipelineFailure.unknown(let reference) = error {
            request = reference; phase = .unknown
        } else {
            request = nil; terminalAction = nil; phase = error is CancellationError ? .cancelled : .failed
        }
        if phase == .cancelled { messageKey = "core.pipeline.cancelled" }
        else if let error = error as? CorePipelineFailure { messageKey = error.messageKey }
        else if case CoreTaskFailure.rejected = error { messageKey = "core.tasks.conflict" }
        else { messageKey = "core.pipeline.failed" }
        workspace.tasks.reportFeedback(feedback(success: false))
    }

    func feedback(success: Bool) -> CoreCommandResult { .init(success: success, messageKey: messageKey) }
}
