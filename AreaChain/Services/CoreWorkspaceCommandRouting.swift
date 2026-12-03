import ApplicationCore
import CoreContracts

extension CoreWorkspaceSession {
    @discardableResult func submit(_ source: String) -> Bool {
        do {
            switch try CommandParser.parse(source) {
            case .search(let query):
                return invokeSearch(.query, input: .init(text: query))
            case .help:
                tasks.commandBuffer.presentCommandHelp(); tasks.reportFeedback("content.command.help"); return true
            case .command(let syntax):
                let bound = try registry.bindCoreCommand(syntax)
                let result = if bound.steps.count > 1 { try pipeline.start(bound, in: self) }
                    else { try registry.performCoreCommand(bound, source: source) }
                tasks.reportFeedback(result)
                return result.success
            }
        } catch {
            let key = switch error {
            case CommandIssue.pipelineTypeMismatch, CommandIssue.pipelineParameterConflict, CommandIssue.pipelineTooLong: "core.pipeline.invalid"
            case CommandIssue.pipelineInputRequired: "core.pipeline.inputRequired"
            case let failure as CorePipelineFailure: failure.messageKey
            default: "core.tasks.invalid"
            }
            tasks.reportFeedback(.init(success: false, messageKey: key))
            return false
        }
    }

    func invokePipelineControl(_ operation: CorePipelineControlOperation, run: InvocationID? = nil,
                               ticket: CorePipelineControlTicket? = nil, before: Int64? = nil) {
        guard ticket != nil || run == nil || pipeline.runID == run,
              let action = registry.action(for: .init(operation.rawValue)) as? CorePipelineControlAction,
              let result = try? action.invoke(expectedRun: run, ticket: ticket, before: before) else { return }
        tasks.reportFeedback(result)
    }
}
