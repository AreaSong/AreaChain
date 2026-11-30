import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreClipboardFilesOperation: String, CaseIterable {
    case cancel = "cancel-files"
    case sample = "sample-files", observe = "observe-files", retain = "import-files", list = "file-batches", more = "more-file-batches"
    case resolve = "file-resolve", retry = "file-retry", open = "file-open"
    case collect = "import-and-collect", openCollection = "file-open-collection"
    var id: String { "clipboard." + rawValue }
    var needsSource: Bool {
        switch self {
        case .cancel, .sample, .observe, .retain, .collect: true
        case .list, .more, .resolve, .retry, .open, .openCollection: false
        }
    }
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
        case .collect: "导入并建集合"
        case .openCollection: "打开批次集合"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .retain { parameters = [.init(key: "observation", type: .text, required: true)] }
        if self == .collect {
            parameters = [.init(key: "observation", type: .text, required: true),
                .init(key: "title", type: .text, required: true),
                .init(key: "mode", type: .choice(FileImportCollectionMode.allCases.map(\.rawValue)))]
        }
        if [.resolve, .retry, .open, .openCollection].contains(self) {
            parameters = [.init(key: "batch", type: .text, required: true)]
        }
        if self == .open { parameters.append(.init(key: "member", type: .text, required: true)) }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["clipboard", rawValue], ["剪贴板", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}
struct CoreClipboardFilesActionInput {
    var observation: UUID?
    var batch: FileImportBatchRef?
    var member: UUID?
    var collectionTitle: String?
    var collectionMode: FileImportCollectionMode = .current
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
        guard let workspace, let clipboard = workspace.clipboard, !clipboard.isRetired,
              let files = clipboard.files, !files.isRetired, workspace.registry.action(for: id) === self else {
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
            case .collect:
                guard workspace.collections != nil, let observation = input.observation, let title = input.collectionTitle else {
                    throw CoreClipboardFailure.invalidTarget
                }
                try files.retain(observation, collection: .init(title: title, mode: input.collectionMode), command: command)
            case .list, .more: try files.reload(more: operation == .more, command: command)
            case .resolve, .retry:
                guard let batch = input.batch else { throw CoreClipboardFailure.invalidTarget }
                try files.recover(batch, retry: operation == .retry, command: command)
            case .open:
                guard let batch = input.batch, let member = input.member else { throw CoreClipboardFailure.invalidTarget }
                workspace.startResourcePreview(.fixed(try files.published(batch, member: member)))
                if let command { clipboard.commandBuffer.acknowledge(command) }
                return .init(success: true, messageKey: files.messageKey)
            case .openCollection:
                guard let batch = input.batch, let collections = workspace.collections else { throw CoreClipboardFailure.invalidTarget }
                try collections.open(.reference(files.collectionToOpen(batch)), command: command)
                workspace.dismissPreview(); workspace.navigation.selectedTab = .collections
                return .init(success: false, messageKey: collections.messageKey)
            }
            workspace.revealClipboard(); return .init(success: false, messageKey: files.messageKey)
        } catch CoreClipboardFailure.busy { return .init(success: false, messageKey: "clipboard.files.processing") }
        catch CollectionValidation.emptyTitle { return .init(success: false, messageKey: "clipboard.files.collectionTitleRequired") }
        catch { return .init(success: false, messageKey: "clipboard.files.stopped") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreClipboardFailure.unavailable }
        var input = CoreClipboardFilesActionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreClipboardFailure.invalidTarget }
            switch (key, values[0]) {
            case ("title", .text(let text)): input.collectionTitle = text
            case ("mode", .choice(let value)):
                guard let mode = FileImportCollectionMode(rawValue: value) else { throw CoreClipboardFailure.invalidTarget }
                input.collectionMode = mode
            case ("observation", .text(let text)): input.observation = try Self.uuid(text)
            case ("batch", .text(let text)): input.batch = try .init(library: workspace.library, batch: Self.uuid(text))
            case ("member", .text(let text)): input.member = try Self.uuid(text)
            default: throw CoreClipboardFailure.invalidTarget
            }
        }
        return invoke(input, command: workspace.tasks.commandBuffer.capture(source))
    }
    private static func uuid(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw CoreClipboardFailure.invalidTarget }
        return id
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
        guard let clipboard, clipboard.files == nil else { return }
        clipboard.files = files
        let operations = CoreClipboardFilesOperation.allCases.filter {
            (!$0.needsSource || files.hasSource) && (collections != nil || ($0 != .collect && $0 != .openCollection))
        }
        registry.register(operations.map { CoreClipboardFilesAction($0, workspace: self) })
        files.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        files.onPublished = { [weak resources] _ in _ = resources?.refreshAfterPublication() }
    }
    @discardableResult func invokeFiles(_ operation: CoreClipboardFilesOperation, input: CoreClipboardFilesActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreClipboardFilesAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
}
