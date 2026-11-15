import ApplicationCore
import CoreContracts
import Foundation

enum CoreClipboardFilesOperation: String, CaseIterable {
    case cancel = "cancel-files"
    case sample = "sample-files", observe = "observe-files", retain = "import-files", list = "file-batches", more = "more-file-batches"
    case resolve = "file-resolve", retry = "file-retry", open = "file-open"
    var id: String { "clipboard." + rawValue }
    var chinese: String {
        switch self {
        case .cancel: "停止读取"
        case .sample: "示例文件"
        case .observe: "读取文件"
        case .retain: "导入文件"
        case .list: "文件批次"
        case .more: "更多文件批次"
        case .resolve: "核对文件批次"
        case .retry: "继续文件批次"
        case .open: "打开批次文件"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .retain { parameters = [.init(key: "observation", type: .text, required: true)] }
        if [.resolve, .retry, .open].contains(self) { parameters = [.init(key: "batch", type: .text, required: true)] }
        if self == .open { parameters.append(.init(key: "member", type: .text, required: true)) }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["clipboard", rawValue], ["剪贴板", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}
struct CoreClipboardFilesActionInput {
    var observation: UUID?
    var batch: FileImportBatchRef?
    var member: UUID?
}
@MainActor final class CoreClipboardFilesAction: BaseAction, CoreCommandAction {
    let operation: CoreClipboardFilesOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreClipboardFilesOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: "clipboard.files.action." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreClipboardFilesActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let clipboard = workspace.clipboard, let files = clipboard.files else {
            return .init(success: false, messageKey: "clipboard.files.stopped")
        }
        do {
            guard operation == .cancel || !clipboard.isBusy else { throw CoreClipboardFailure.busy }
            switch operation {
            case .cancel:
                try files.cancelObservation(command: command)
                return .init(success: true, messageKey: files.messageKey)
            case .sample, .observe: try files.observe(sample: operation == .sample, command: command)
            case .retain:
                guard let observation = input.observation else { throw CoreClipboardFailure.invalidTarget }
                try files.retain(observation, command: command)
            case .list, .more: try files.reload(more: operation == .more, command: command)
            case .resolve, .retry:
                guard let batch = input.batch else { throw CoreClipboardFailure.invalidTarget }
                try files.recover(batch, retry: operation == .retry, command: command)
            case .open:
                guard let batch = input.batch, let member = input.member else { throw CoreClipboardFailure.invalidTarget }
                workspace.startResourcePreview(.fixed(try files.published(batch, member: member)))
                if let command { clipboard.commandBuffer.acknowledge(command) }
                return .init(success: true, messageKey: files.messageKey)
            }
            workspace.revealClipboard(); return .init(success: false, messageKey: files.messageKey)
        } catch CoreClipboardFailure.busy { return .init(success: false, messageKey: "clipboard.files.processing") }
        catch { return .init(success: false, messageKey: "clipboard.files.stopped") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreClipboardFailure.unavailable }
        var fields: [String: UUID] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1, case .text(let text) = values[0], let id = UUID(uuidString: text) else { throw CoreClipboardFailure.invalidTarget }
            fields[key] = id
        }
        return invoke(.init(observation: fields["observation"], batch: fields["batch"].map { .init(library: workspace.library, batch: $0) },
            member: fields["member"]), command: workspace.tasks.commandBuffer.capture(source))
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
extension CoreWorkspaceSession {
    func installClipboardFiles(_ files: CoreClipboardFilesSession) {
        clipboard?.files = files
        registry.register(CoreClipboardFilesOperation.allCases.map { CoreClipboardFilesAction($0, workspace: self) })
        files.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        files.onPublished = { [weak resources] _ in _ = resources?.refresh() }
    }
    @discardableResult func invokeFiles(_ operation: CoreClipboardFilesOperation, input: CoreClipboardFilesActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreClipboardFilesAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
}
