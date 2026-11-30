import ApplicationCore

struct CoreCommandResult {
    let success: Bool
    let messageKey: String
    var messageArguments: [String] = []
}

/// 仅组合实际已注册动作的声明和执行对象；补全/帮助/解析不维护第二份语法。
@MainActor protocol CoreCommandAction: AnyObject {
    var registration: CommandRegistration { get }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult
}

extension ActionRegistry {
    @MainActor func bindCoreCommand(_ pipeline: CommandPipeline) throws -> BoundCommandPipeline {
        let registered = allActions.compactMap { $0 as? any CoreCommandAction }
        let registrations = registered.map { action in
            if pipeline.steps.count > 1, let pipelineAction = action as? any CorePipelineAction {
                return pipelineAction.pipelineRegistration
            }
            return action.registration
        }
        return try CommandBinder.bind(pipeline, registrations: registrations)
    }

    @MainActor func performCoreCommand(_ pipeline: CommandPipeline, source: String) throws -> CoreCommandResult {
        try performCoreCommand(bindCoreCommand(pipeline), source: source)
    }

    @MainActor func performCoreCommand(_ bound: BoundCommandPipeline, source: String) throws -> CoreCommandResult {
        guard bound.steps.count == 1, let step = bound.steps.first,
              let action = action(for: .init(step.registration.contract.id)) as? any CoreCommandAction,
              action.registration == step.registration else {
            throw CoreContentFailure.invalidTarget
        }
        return try action.performCommand(step, source: source)
    }
}

enum CoreContentFailure: Error { case dirtyDraft, richBody, invalidTarget }
