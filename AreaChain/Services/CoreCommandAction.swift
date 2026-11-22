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
    @MainActor func performCoreCommand(_ pipeline: CommandPipeline, source: String) throws -> CoreCommandResult {
        let registered = allActions.compactMap { $0 as? any CoreCommandAction }
        let bound = try CommandBinder.bind(pipeline, registrations: registered.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first,
              let action = action(for: .init(step.registration.contract.id)) as? any CoreCommandAction else {
            throw CoreContentFailure.invalidTarget
        }
        return try action.performCommand(step, source: source)
    }
}

enum CoreContentFailure: Error { case dirtyDraft, richBody, invalidTarget }
