import ApplicationCore
import CoreContracts
import Foundation

enum CoreBusinessHistoryOperation: String, CaseIterable {
    case history, undo, redo, resolve, retry

    var id: ActionID {
        switch self {
        case .history: .historyQuery
        case .undo: .undo
        case .redo: .redo
        case .resolve, .retry: .init("businessHistory." + rawValue)
        }
    }

    var names: (english: String, chinese: String) {
        switch self {
        case .history: ("history", "历史")
        case .undo: ("undo", "撤销")
        case .redo: ("redo", "重做")
        case .resolve: ("resolve", "核对")
        case .retry: ("retry", "重试")
        }
    }

    var registration: CommandRegistration {
        let paths: [[String]], parameters: [CommandParameter]
        switch self {
        case .resolve, .retry:
            paths = [["history", names.english], ["历史", names.chinese]]
            parameters = [.init(key: "invocation", type: .text), .init(key: "request", type: .text)]
        case .history:
            paths = [[names.english], [names.chinese]] + aliases.map { [$0] }
            parameters = [.init(key: "scope", type: .choice(["library", "app"])), .init(key: "query", type: .text, positional: true),
                .init(key: "limit", type: .unsignedInteger)]
        default:
            paths = [[names.english], [names.chinese]] + aliases.map { [$0] }
            parameters = [.init(key: "scope", type: .choice(["library", "app"]))]
        }
        return .init(contract: .init(id: id.rawValue, version: 2), syntax: .init(paths: paths, parameters: parameters, input: .none, output: .none))
    }

    private var aliases: [String] {
        switch self {
        case .history: ["h", "hist", "修改记录", "日志", "action.history"]
        case .undo: ["u", "上一步", "后退", "action.undo"]
        case .redo: ["r", "下一步", "前进", "action.redo"]
        default: []
        }
    }
}

@MainActor final class CoreBusinessHistoryAction: BaseAction, CoreCommandAction {
    let operation: CoreBusinessHistoryOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreBusinessHistoryOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: operation.id, titleKey: "core.history." + operation.rawValue, englishTitle: operation.names.english,
            chineseTitle: operation.names.chinese, commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") },
            category: .history, recordsUndo: false)
    }

    func invoke(reference: CommitRequestRef? = nil) -> CoreCommandResult { performLibrary(reference: reference) }

    private func performLibrary(command: CoreCommandSubmission? = nil, reference: CommitRequestRef? = nil,
                                filter: CoreBusinessHistoryQuery = .init()) -> CoreCommandResult {
        guard let history = workspace?.businessHistory else { return .init(success: false, messageKey: "core.history.unavailable") }
        return history.invoke(operation, command: command, reference: reference, filter: filter)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration, workspace.registry.action(for: id) === self else {
            throw CoreContentFailure.invalidTarget
        }
        let buffer = workspace.tasks.commandBuffer, command = buffer.capture(source)
        guard buffer.matches(command) else { return .init(success: false, messageKey: "pref.feedback.inputChanged") }
        let filter = try Self.filter(step)
        if step.parameters["scope"] == [.choice("app")] { return performApp(command, filter: filter, in: workspace) }
        let reference = try Self.reference(step, library: workspace.library)
        return performLibrary(command: command, reference: reference, filter: filter)
    }

    private func performApp(_ command: CoreCommandSubmission, filter: CoreBusinessHistoryQuery, in workspace: CoreWorkspaceSession) -> CoreCommandResult {
        guard workspace.appHistoryScopeAvailable else { return .init(success: false, messageKey: "core.history.appUnavailable") }
        let store = workspace.registry.historyStore
        do {
            let result: CoreCommandResult
            switch operation {
            case .undo:
                guard store.canUndo else { return .init(success: false, messageKey: "pref.feedback.noUndo") }
                _ = try store.undo(isVaultUnlocked: false)
                result = Self.appFeedback(store.lastReplayFeedback, fallback: "pref.feedback.undone")
            case .redo:
                guard store.canRedo else { return .init(success: false, messageKey: "pref.feedback.noRedo") }
                _ = try store.redo(isVaultUnlocked: false)
                result = Self.appFeedback(store.lastReplayFeedback, fallback: "pref.feedback.redone")
            case .history:
                let lines = store.formattedHistoryLines(keyword: filter.keyword, limit: filter.limit, isVaultUnlocked: false)
                result = lines.isEmpty ? .init(success: true, messageKey: "core.history.empty")
                    : .init(success: true, messageKey: "pref.feedback.command", messageArguments: [lines.joined(separator: " · ")])
            case .resolve, .retry: return .init(success: false, messageKey: "core.history.appUnavailable")
            }
            workspace.tasks.commandBuffer.acknowledge(command)
            return result
        } catch { return .init(success: false, messageKey: "core.history.failed") }
    }

    private static func appFeedback(_ message: String?, fallback: String) -> CoreCommandResult {
        if let message { return .init(success: true, messageKey: "pref.feedback.command", messageArguments: [message]) }
        return .init(success: true, messageKey: fallback)
    }

    private static func filter(_ step: BoundCommandStep) throws -> CoreBusinessHistoryQuery {
        var filter = CoreBusinessHistoryQuery()
        if case .text(let text) = step.parameters["query"]?.first { filter.keyword = text }
        if case .unsignedInteger(let limit) = step.parameters["limit"]?.first {
            guard (1...1000).contains(limit) else { throw CoreContentFailure.invalidTarget }
            filter.limit = Int(limit)
        }
        return filter
    }

    private static func reference(_ step: BoundCommandStep, library: LibraryID) throws -> CommitRequestRef? {
        let invocation = step.parameters["invocation"]?.first, request = step.parameters["request"]?.first
        if invocation == nil, request == nil { return nil }
        guard case .text(let call) = invocation, case .text(let id) = request else { throw CoreContentFailure.invalidTarget }
        return try .init(library: library, invocation: .init(validating: call), request: .init(validating: id))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreContentFailure.invalidTarget }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreBusinessHistoryActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreBusinessHistoryOperation.allCases.map { CoreBusinessHistoryAction($0, workspace: workspace) }
    }
}
