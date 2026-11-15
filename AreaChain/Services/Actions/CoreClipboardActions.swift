import ApplicationCore
import CoreContracts
import Foundation

enum CoreClipboardOperation: String, CaseIterable {
    case sample, observe, retain, clear, list, more, resolve, retry, open
    var id: String { "clipboard." + rawValue }
    var chinese: String {
        switch self {
        case .sample: "示例图片"
        case .observe: "读取"
        case .retain: "正式保留"
        case .clear: "清历史"
        case .list: "已保留"
        case .more: "更多"
        case .resolve: "核对"
        case .retry: "重试"
        case .open: "打开"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .retain {
            parameters = [.init(key: "observation", type: .text, required: true), .init(key: "name", type: .text, required: true)]
        }
        if [.resolve, .retry, .open].contains(self) {
            parameters = [.init(key: "request", type: .text, required: true), .init(key: "invocation", type: .text, required: true)]
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["clipboard", rawValue], ["剪贴板", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}
struct CoreClipboardActionInput {
    var observation: UUID?
    var name: String?
    var request: CommitRequestRef?
}
@MainActor final class CoreClipboardAction: BaseAction, CoreCommandAction {
    let operation: CoreClipboardOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreClipboardOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: "clipboard.retention.action." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreClipboardActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let clipboard = workspace.clipboard else { return .init(success: false, messageKey: "clipboard.retention.failed") }
        do {
            switch operation {
            case .sample, .observe:
                try clipboard.observe(sample: operation == .sample); workspace.revealClipboard()
            case .retain:
                guard let id = input.observation, let name = input.name else { throw CoreClipboardFailure.invalidTarget }
                try clipboard.retain(id, name: name, command: command)
                return .init(success: false, messageKey: clipboard.messageKey)
            case .clear: try clipboard.clearHistory()
            case .list, .more:
                try clipboard.reload(more: operation == .more, command: command); workspace.revealClipboard()
                return .init(success: false, messageKey: clipboard.messageKey)
            case .resolve, .retry:
                guard let ref = input.request else { throw CoreClipboardFailure.invalidTarget }
                try clipboard.recover(ref, retry: operation == .retry, command: command)
                return .init(success: false, messageKey: clipboard.messageKey)
            case .open:
                guard let ref = input.request else { throw CoreClipboardFailure.invalidTarget }
                workspace.startResourcePreview(.fixed(try clipboard.published(ref)))
            }
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            return .init(success: true, messageKey: clipboard.messageKey)
        } catch CoreClipboardFailure.busy { return .init(success: false, messageKey: "clipboard.retention.processing") }
        catch { return .init(success: false, messageKey: "clipboard.retention.failed") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreClipboardFailure.unavailable }
        var fields: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1, case .text(let text) = values[0] else { throw CoreClipboardFailure.invalidTarget }
            fields[key] = text
        }
        var input = CoreClipboardActionInput(name: fields["name"])
        if let value = fields["observation"] {
            guard let id = UUID(uuidString: value) else { throw CoreClipboardFailure.invalidTarget }; input.observation = id
        }
        if let request = fields["request"], let invocation = fields["invocation"] {
            guard let rid = UUID(uuidString: request), let iid = UUID(uuidString: invocation) else { throw CoreClipboardFailure.invalidTarget }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: iid), request: .init(rawValue: rid))
        }
        return invoke(input, command: workspace.tasks.commandBuffer.capture(source))
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreClipboardFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreClipboardFailure.invalidTarget }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}
extension StandardActionCatalog {
    static func coreClipboardActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreClipboardOperation.allCases.map { CoreClipboardAction($0, workspace: workspace) }
    }
}
extension CoreWorkspaceSession {
    @discardableResult func invokeClipboard(_ operation: CoreClipboardOperation, input: CoreClipboardActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreClipboardAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
    func revealClipboard() { dismissPreview(); navigation.selectedTab = .clipboard }
}
