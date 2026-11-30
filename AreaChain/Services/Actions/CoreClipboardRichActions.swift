import ApplicationCore
import CoreContracts
import Foundation

enum CoreClipboardRichOperation: String, CaseIterable {
    case convert, convertOriginal = "convert-original", list = "conversions", more = "more-conversions"
    case accept = "accept-conversion", resolve = "conversion-resolve", retry = "conversion-retry", open = "open-conversion"
    var id: String { "clipboard." + rawValue }
    var chinese: String {
        switch self {
        case .convert: "转换并保留"
        case .convertOriginal: "转换已存原件"
        case .list: "转换提案"
        case .more: "更多提案"
        case .accept: "接纳转换"
        case .resolve: "核对转换"
        case .retry: "重试转换"
        case .open: "打开转换记录"
        }
    }
    var registration: CommandRegistration {
        var params: [CommandParameter] = []
        if self == .convert { params = [.init(key: "observation", type: .text, required: true), .init(key: "name", type: .text, required: true)] }
        if [.convertOriginal, .accept, .resolve, .retry, .open].contains(self) {
            params = [.init(key: "request", type: .text, required: true), .init(key: "invocation", type: .text, required: true)]
        }
        if self == .convertOriginal { params.append(.init(key: "name", type: .text, required: true)) }
        if self == .accept { params.append(.init(key: "losses", type: .text)) }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["clipboard", rawValue], ["剪贴板", chinese]],
            parameters: params, input: .none, output: .none))
    }
}
struct CoreClipboardRichActionInput {
    var observation: UUID?
    var name: String?
    var request: CommitRequestRef?
    var losses: Set<String> = []
}
@MainActor final class CoreClipboardRichAction: BaseAction, CoreCommandAction {
    let operation: CoreClipboardRichOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreClipboardRichOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: "clipboard.rich.action." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreClipboardRichActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let clipboard = workspace.clipboard, !clipboard.isRetired, let rich = clipboard.rich,
              workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "clipboard.rich.failed")
        }
        do {
            guard !clipboard.isBusy else { throw CoreClipboardFailure.busy }
            switch operation {
            case .convert:
                guard let id = input.observation, let name = input.name else { throw CoreClipboardFailure.invalidTarget }
                try rich.convert(id, title: name, command: command)
            case .convertOriginal:
                guard let ref = input.request, let name = input.name else { throw CoreClipboardFailure.invalidTarget }
                try rich.convertArchived(ref, title: name, command: command)
            case .list, .more: try rich.reload(more: operation == .more, command: command)
            case .accept:
                guard let ref = input.request else { throw CoreClipboardFailure.invalidTarget }
                try rich.accept(ref, lossIDs: input.losses, command: command)
            case .resolve, .retry:
                guard let ref = input.request else { throw CoreClipboardFailure.invalidTarget }
                try rich.recover(ref, retry: operation == .retry, command: command)
            case .open:
                guard let ref = input.request, workspace.invokeRecord(.open, input: .init(target: try rich.published(ref))) else {
                    throw CoreClipboardFailure.invalidTarget
                }
                if let command { clipboard.commandBuffer.acknowledge(command) }
                return .init(success: true, messageKey: rich.messageKey)
            }
            workspace.revealClipboard(); return .init(success: false, messageKey: rich.messageKey)
        } catch CoreClipboardFailure.busy { return .init(success: false, messageKey: "clipboard.rich.processing") }
        catch { return .init(success: false, messageKey: "clipboard.rich.failed") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreClipboardFailure.unavailable }
        var fields: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1, case .text(let text) = values[0] else { throw CoreClipboardFailure.invalidTarget }; fields[key] = text
        }
        var input = CoreClipboardRichActionInput(name: fields["name"])
        if let raw = fields["observation"] {
            guard let id = UUID(uuidString: raw) else { throw CoreClipboardFailure.invalidTarget }; input.observation = id
        }
        if let raw = fields["request"], let invocation = fields["invocation"] {
            guard let request = UUID(uuidString: raw), let invocation = UUID(uuidString: invocation) else { throw CoreClipboardFailure.invalidTarget }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: request))
        }
        if let raw = fields["losses"], !raw.isEmpty {
            let ids = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard ids.count == Set(ids).count, ids.allSatisfy({ !$0.isEmpty }) else { throw CoreClipboardFailure.invalidTarget }
            input.losses = Set(ids)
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
    static func coreClipboardRichActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreClipboardRichOperation.allCases.filter { $0 != .convert || workspace.clipboard?.hasObservationSource == true }
            .map { CoreClipboardRichAction($0, workspace: workspace) }
    }
}
extension CoreWorkspaceSession {
    func installClipboardRich(_ rich: CoreClipboardRichSession) {
        clipboard?.rich = rich; registry.register(StandardActionCatalog.coreClipboardRichActions(workspace: self))
        rich.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        rich.onPublished = { [weak records] _ in _ = records?.refreshAfterPublication() }
    }
    @discardableResult func invokeRich(_ operation: CoreClipboardRichOperation, input: CoreClipboardRichActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreClipboardRichAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
}
