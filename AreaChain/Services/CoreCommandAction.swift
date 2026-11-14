import ApplicationCore

struct CoreCommandResult {
    let success: Bool
    let messageKey: String
}

/// 仅组合实际已注册动作的声明和执行对象；补全/帮助/解析不维护第二份语法。
@MainActor protocol CoreCommandAction: AnyObject {
    var registration: CommandRegistration { get }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult
}

enum CoreContentFailure: Error { case dirtyDraft, richBody, invalidTarget }
