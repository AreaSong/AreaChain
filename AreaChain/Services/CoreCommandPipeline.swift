import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CorePipelineContext {
    let id: InvocationID
    let submission: CoreCommandSubmission
    let library: LibraryID
    let taskPort: UUID
    let searchPort: UUID
    let locale: String
    let time: Instant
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
    func performPipeline(_ step: BoundCommandStep, input: CorePipelineValue, context: CorePipelineContext) async throws -> CorePipelineValue
}

/// 每次运行持有已经绑定的动作实例。提示和命令缓冲只投影状态。
@MainActor @Observable
final class CoreCommandPipeline {
    enum Phase: Equatable { case idle, running, stopping, completed, failed, cancelled, unknown }

    private(set) var phase = Phase.idle
    private(set) var completedSteps = 0
    private(set) var request: CommitRequestRef?
    private(set) var work: Task<Void, Never>?
    private(set) var write: CoreTaskWriteConfirmation?
    private(set) var messageKey = "core.pipeline.idle"
    private var context: CorePipelineContext?
    @ObservationIgnored private var terminalAction: (registration: CommandRegistration, action: any CorePipelineAction)?

    var runID: InvocationID? { context?.id }
    var requiresSettlement: Bool { work != nil || request != nil }

    func start(_ plan: BoundCommandPipeline, in workspace: CoreWorkspaceSession) throws -> CoreCommandResult {
        guard !requiresSettlement else { return feedback(success: false) }
        let submission = workspace.tasks.commandBuffer.capture(plan.syntax.source)
        guard workspace.tasks.commandBuffer.matches(submission), let search = workspace.search else {
            throw CorePipelineFailure.sessionChanged
        }
        let actions = try plan.steps.map { step in
            guard let action = workspace.registry.action(for: .init(step.registration.contract.id)) as? any CorePipelineAction,
                  action.supportsPipeline, action.registration == step.registration else { throw CorePipelineFailure.invalidPlan }
            return action
        }
        let run = try CorePipelineContext(id: .fresh(), submission: submission, library: workspace.library,
            taskPort: workspace.tasks.documentPortGeneration, searchPort: search.portGeneration,
            locale: workspace.searchLocaleIdentifier, time: Instant(Date()))
        context = run; completedSteps = 0; write = nil
        if let step = plan.steps.last, let action = actions.last { terminalAction = (step.registration, action) }
        phase = .running; messageKey = "core.pipeline.running"
        work = Task { [weak self, weak workspace] in
            guard let self else { return }
            defer { self.work = nil }
            guard let workspace else { return }
            do {
                let value = try await self.execute(plan, actions: actions, context: run, workspace: workspace)
                self.finish(value, in: workspace)
            } catch { self.stop(error, in: workspace) }
        }
        return feedback(success: true)
    }

    private func execute(_ plan: BoundCommandPipeline, actions: [any CorePipelineAction], context: CorePipelineContext,
                         workspace: CoreWorkspaceSession) async throws -> CorePipelineValue {
        var value = CorePipelineValue.none
        for (step, action) in zip(plan.steps, actions) {
            try Task.checkCancellation()
            guard matches(context, in: workspace),
                  workspace.registry.action(for: .init(step.registration.contract.id)) === action,
                  action.registration == step.registration, action.supportsPipeline else { throw CorePipelineFailure.sessionChanged }
            guard value.port == step.registration.syntax.input else { throw CorePipelineFailure.invalidPlan }
            value = try await action.performPipeline(step, input: value, context: context)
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

    func control(_ operation: CorePipelineControlOperation, expectedRun: InvocationID?, in workspace: CoreWorkspaceSession) -> CoreCommandResult {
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
        }
        return feedback(success: operation == .status || phase == .stopping || phase == .completed)
    }

    private func canRetry(in workspace: CoreWorkspaceSession) -> Bool {
        guard let terminalAction else { return false }
        return workspace.registry.action(for: .init(terminalAction.registration.contract.id)) === terminalAction.action &&
            terminalAction.action.registration == terminalAction.registration && terminalAction.action.supportsPipeline
    }

    private func matches(_ context: CorePipelineContext, in workspace: CoreWorkspaceSession) -> Bool {
        workspace.library == context.library && workspace.tasks.documentPortGeneration == context.taskPort &&
            workspace.search?.portGeneration == context.searchPort
    }

    private func finish(_ value: CorePipelineValue, in workspace: CoreWorkspaceSession) {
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
        if let context { workspace.tasks.commandBuffer.acknowledge(context.submission) }
        workspace.tasks.reportFeedback(feedback(success: true))
    }

    private func stop(_ error: Error, in workspace: CoreWorkspaceSession) {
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

    private func feedback(success: Bool) -> CoreCommandResult { .init(success: success, messageKey: messageKey) }
}
