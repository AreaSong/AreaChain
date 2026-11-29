import ApplicationCore
import CoreContracts
import Foundation

enum CorePipelineControlOperation: String, CaseIterable {
    case status = "pipeline.status", cancel = "pipeline.cancel", resolve = "pipeline.resolve", retry = "pipeline.retry"

    var names: (english: String, chinese: String) {
        switch self {
        case .status: ("status", "状态")
        case .cancel: ("cancel", "停止")
        case .resolve: ("resolve", "核对")
        case .retry: ("retry", "重试")
        }
    }

    var registration: CommandRegistration {
        .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: [["pipeline", names.english], ["管道", names.chinese]],
            parameters: [], input: .none, output: .none))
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

    func invoke(expectedRun: InvocationID?) throws -> CoreCommandResult {
        guard let workspace else { throw CorePipelineFailure.sessionChanged }
        return workspace.pipeline.control(operation, expectedRun: expectedRun, in: workspace)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CorePipelineFailure.invalidPlan }
        let buffer = workspace.tasks.commandBuffer, submission = buffer.capture(source)
        let result = try invoke(expectedRun: workspace.pipeline.runID)
        if result.success { buffer.acknowledge(submission) }
        return result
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
