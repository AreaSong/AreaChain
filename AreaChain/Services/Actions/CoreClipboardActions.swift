import ApplicationCore
import CoreContracts
import Foundation

enum CoreClipboardOperation: String, CaseIterable {
    case sample, observe, retain, clear, list, more, resolve, retry, open
    case sampleText = "sample-text", observeText = "observe-text", retainRecord = "retain-record"
    case recordList = "record-list", recordMore = "record-more", recordResolve = "record-resolve"
    case recordRetry = "record-retry", recordOpen = "record-open"
    case sampleOriginal = "sample-original", observeOriginal = "observe-original", retainOriginal = "retain-original"
    var id: String { "clipboard." + rawValue }
    var needsObservationSource: Bool {
        switch self {
        case .sample, .observe, .retain, .sampleText, .observeText, .retainRecord, .sampleOriginal, .observeOriginal, .retainOriginal: true
        case .clear, .list, .more, .resolve, .retry, .open, .recordList, .recordMore, .recordResolve, .recordRetry, .recordOpen: false
        }
    }
    var chinese: String {
        switch self {
        case .sampleOriginal: "原格式示例"
        case .observeOriginal: "读取原格式"
        case .retainOriginal: "归档原格式"
        case .sampleText: "示例文字"
        case .observeText: "读取文字"
        case .retainRecord: "保留为记录"
        case .recordList: "保留记录"
        case .recordMore: "更多记录"
        case .recordResolve: "核对记录"
        case .recordRetry: "重试记录"
        case .recordOpen: "打开记录"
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
        if [.retain, .retainRecord, .retainOriginal].contains(self) {
            parameters = [.init(key: "observation", type: .text, required: true), .init(key: "name", type: .text, required: true)]
        }
        if [.sampleOriginal, .observeOriginal].contains(self) { parameters = [.init(key: "format", type: .choice(["html", "rtf"]), required: true)] }
        if [.resolve, .retry, .open, .recordResolve, .recordRetry, .recordOpen].contains(self) {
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
    var format: CoreClipboardOriginalFormat?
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
        guard let workspace, let clipboard = workspace.clipboard, !clipboard.isRetired,
              workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "clipboard.retention.failed")
        }
        do {
            guard !clipboard.isBusy else { throw CoreClipboardFailure.busy }
            switch operation {
            case .sampleOriginal, .observeOriginal:
                guard let format = input.format else { throw CoreClipboardFailure.invalidTarget }
                try clipboard.observeOriginal(format, sample: operation == .sampleOriginal); workspace.revealClipboard()
            case .retainOriginal:
                guard let id = input.observation, let name = input.name else { throw CoreClipboardFailure.invalidTarget }
                try clipboard.retainOriginal(id, name: name, command: command)
                return .init(success: false, messageKey: clipboard.messageKey)
            case .sampleText, .observeText:
                try clipboard.observeText(sample: operation == .sampleText); workspace.revealClipboard()
            case .retainRecord:
                guard let records = clipboard.records, let id = input.observation, let name = input.name,
                      let snapshot = clipboard.observations.first(where: { $0.id == id }) else { throw CoreClipboardFailure.invalidTarget }
                try records.retain(snapshot, title: name, command: command)
                return .init(success: false, messageKey: records.messageKey)
            case .recordList, .recordMore:
                guard let records = clipboard.records else { throw CoreClipboardFailure.unavailable }
                try records.reload(more: operation == .recordMore, command: command); workspace.revealClipboard()
                return .init(success: false, messageKey: records.messageKey)
            case .recordResolve, .recordRetry:
                guard let records = clipboard.records, let ref = input.request else { throw CoreClipboardFailure.invalidTarget }
                try records.recover(ref, retry: operation == .recordRetry, command: command)
                return .init(success: false, messageKey: records.messageKey)
            case .recordOpen:
                guard let records = clipboard.records, let ref = input.request,
                      workspace.invokeRecord(.open, input: .init(target: try records.published(ref))) else {
                    throw CoreClipboardFailure.invalidTarget
                }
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
        guard let workspace, step.registration == registration else { throw CoreClipboardFailure.unavailable }
        var fields: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreClipboardFailure.invalidTarget }
            switch values[0] {
            case .text(let text), .choice(let text): fields[key] = text
            default: throw CoreClipboardFailure.invalidTarget
            }
        }
        var input = CoreClipboardActionInput(name: fields["name"])
        if let value = fields["format"] {
            guard let format = CoreClipboardOriginalFormat(rawValue: value) else { throw CoreClipboardFailure.invalidTarget }; input.format = format
        }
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
        CoreClipboardOperation.allCases.filter { !$0.needsObservationSource || workspace.clipboard?.hasObservationSource == true }
            .map { CoreClipboardAction($0, workspace: workspace) }
    }
}
extension CoreWorkspaceSession {
    @discardableResult func invokeClipboard(_ operation: CoreClipboardOperation, input: CoreClipboardActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreClipboardAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
    func revealClipboard() { dismissPreview(); navigation.selectedTab = .clipboard }

    func installClipboardWorkspace(_ clipboard: CoreClipboardSession) {
        registry.register(StandardActionCatalog.coreClipboardActions(workspace: self))
        clipboard.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        clipboard.onPublished = { [weak self, weak resources] _ in
            _ = resources?.refreshAfterPublication(); self?.dashboardSourceChanged()
        }
        clipboard.records?.onPublished = { [weak self, weak records] _ in
            _ = records?.refreshAfterPublication(); self?.dashboardSourceChanged()
        }
    }
}
