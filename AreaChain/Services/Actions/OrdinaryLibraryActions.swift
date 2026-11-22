import ApplicationCore
import Foundation

enum OrdinaryLibraryOperation: String, CaseIterable {
    case create = "library.create", open = "library.open", close = "library.close"

    var names: [String] {
        switch self {
        case .create: ["create", "创建"]
        case .open: ["open", "打开"]
        case .close: ["close", "关闭"]
        }
    }
    var title: String { rawValue + ".title" }
    var icon: String {
        switch self {
        case .create: "plus"
        case .open: "folder"
        case .close: "xmark"
        }
    }
    var registration: CommandRegistration {
        .init(contract: .init(id: rawValue, version: 1), syntax: .init(
            paths: [["library", names[0]], ["资料库", names[1]]], parameters: [], input: .none, output: .none))
    }

    static func isCloseCommand(_ source: String) -> Bool {
        guard case .command(let pipeline) = try? CommandParser.parse(source),
              let bound = try? CommandBinder.bind(pipeline, registrations: [close.registration]) else { return false }
        return bound.steps.count == 1
    }
}

@MainActor final class OrdinaryLibraryAction: BaseAction, CoreCommandAction {
    let operation: OrdinaryLibraryOperation
    private weak var workspace: OrdinaryLibraryWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: OrdinaryLibraryOperation, workspace: OrdinaryLibraryWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: operation.title,
            englishTitle: operation.names[0], chineseTitle: operation.names[1],
            commandNames: ["library " + operation.names[0], "资料库 " + operation.names[1]], category: .settings, recordsUndo: false)
    }

    func invoke(command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "library.sessionChanged")
        }
        return workspace.execute(operation, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration.contract.id == operation.rawValue else {
            throw CoreContentFailure.invalidTarget
        }
        return invoke(command: workspace.commandBuffer.capture(source))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let pipeline) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(pipeline, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreContentFailure.invalidTarget }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func ordinaryLibraryActions(_ operations: [OrdinaryLibraryOperation], workspace: OrdinaryLibraryWorkspaceSession) -> [BaseAction] {
        operations.map { OrdinaryLibraryAction($0, workspace: workspace) }
    }
}
