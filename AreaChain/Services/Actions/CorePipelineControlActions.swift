import ApplicationCore
import CoreContracts
import Foundation

enum CorePipelineControlOperation: String, CaseIterable {
    case status = "pipeline.status", cancel = "pipeline.cancel", resolve = "pipeline.resolve", retry = "pipeline.retry"
    case runs = "pipeline.runs", select = "pipeline.select", pause = "pipeline.pause", resume = "pipeline.resume"
    case close = "pipeline.close"

    var names: (english: String, chinese: String) {
        switch self {
        case .status: ("status", "状态")
        case .cancel: ("cancel", "停止")
        case .resolve: ("resolve", "核对")
        case .retry: ("retry", "重试")
        case .runs: ("runs", "运行列表")
        case .select: ("select", "选择")
        case .pause: ("pause", "暂停")
        case .resume: ("resume", "继续")
        case .close: ("close", "关闭列表")
        }
    }

    var registration: CommandRegistration {
        .init(contract: .init(id: rawValue, version: 2), syntax: .init(paths: [["pipeline", names.english], ["管道", names.chinese]],
            parameters: parameters, input: .none, output: .none))
    }

    private var parameters: [CommandParameter] {
        if self == .runs { return [.init(key: "before", type: .unsignedInteger)] }
        if self == .close { return [] }
        return [.init(key: "run", type: .text, required: self == .select)]
    }
}

@MainActor final class CorePipelineControlAction: BaseAction, CoreCommandAction {
    private let operation: CorePipelineControlOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CorePipelineControlOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "core." + operation.rawValue,
            englishTitle: operation.names.english, chineseTitle: operation.names.chinese,
            commandNames: ["pipeline " + operation.names.english, "管道 " + operation.names.chinese], category: .task, recordsUndo: false)
    }

    func invoke(expectedRun: InvocationID?, ticket: CorePipelineControlTicket? = nil,
                explicit: Bool = false, before: Int64? = nil, submission: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.registry.action(for: id) === self,
              submission.map(workspace.tasks.commandBuffer.matches) ?? true else { throw CorePipelineFailure.sessionChanged }
        return workspace.pipeline.control(operation, expectedRun: expectedRun, ticket: ticket, explicit: explicit, before: before,
            submission: submission, in: workspace)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CorePipelineFailure.invalidPlan }
        let buffer = workspace.tasks.commandBuffer, submission = buffer.capture(source)
        guard buffer.matches(submission) else { throw CorePipelineFailure.sessionChanged }
        var run = workspace.pipeline.runID, explicit = false, before: Int64?
        if case .text(let raw) = step.parameters["run"]?.first { run = try InvocationID(validating: raw); explicit = true }
        if case .unsignedInteger(let raw) = step.parameters["before"]?.first {
            guard let value = Int64(exactly: raw), value > 0 else { throw CorePipelineFailure.invalidPlan }
            before = value
        }
        return try invoke(expectedRun: run, explicit: explicit, before: before, submission: submission)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CorePipelineFailure.invalidPlan }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CorePipelineFailure.invalidPlan }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func corePipelineControls(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CorePipelineControlOperation.allCases.map { CorePipelineControlAction($0, workspace: workspace) }
    }
}
