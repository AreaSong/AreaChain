import ApplicationCore
import CoreContracts
import Foundation

@MainActor
final class CoreTaskGroupAction: BaseAction, CoreCommandAction {
    private weak var session: CoreTaskSession?
    static let actionID = ActionID(CompleteGroupAction.definition.contract.id)

    var registration: CommandRegistration {
        let declaration = CompleteGroupAction.definition
        return .init(contract: declaration.contract, syntax: .init(paths: declaration.command.paths,
            parameters: declaration.command.parameters, input: .none, output: .none))
    }

    init(session: CoreTaskSession) {
        self.session = session
        super.init(id: Self.actionID, titleKey: "core.task.complete-group", englishTitle: "Complete Group", chineseTitle: "整组完成",
            commandNames: ["task complete-group", "事项 整组完成"], category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreTaskActionInput) -> CoreCommandResult {
        guard let session, session.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "core.task.complete-group.failed")
        }
        do {
            try input.beforeLifecycleAction?()
            try session.taskGroup.start(input, in: session)
            return .init(success: true, messageKey: session.messageKey)
        } catch {
            let key = CoreTaskGroupSession.failure(error)
            session.reportFeedback(key)
            return .init(success: false, messageKey: key)
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let session, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        let submitted = session.commandBuffer.capture(source)
        guard session.commandBuffer.matches(submitted) else { throw CoreTaskFailure.invalidInput }
        var input: CoreTaskActionInput
        do { input = try session.input(for: step) }
        catch TaskTargetLookupError.ambiguousDefinition {
            return .init(success: false, messageKey: "core.task.complete-group.unsupported")
        }
        input.origin = .command(source: source, submission: submitted)
        return invoke(input)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard context.host == "workspace", case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else {
            throw CoreTaskFailure.invalidInput
        }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreTaskFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}
