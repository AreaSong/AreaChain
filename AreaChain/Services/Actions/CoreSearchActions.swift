import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreSearchActionInput {
    var text: String?
    var object: ObjectRef?
    var location: ContentSearchLocation?
    var immediately = true
    var source: CoreSearchSource?
}

enum CoreSearchOperation: String, CaseIterable {
    case query = "search.query", tasks = "search.tasks", next = "search.next", open = "search.open", cancel = "search.cancel", clear = "search.clear"
    var names: [String] {
        switch self {
        case .query: ["query", "查询"]
        case .tasks: ["tasks", "筛选事项"]
        case .next: ["next", "下一页"]
        case .open: ["open", "打开"]
        case .cancel: ["cancel", "取消"]
        case .clear: ["clear", "清空"]
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .query { parameters.append(.init(key: "text", type: .text, required: true, positional: true)) }
        if self == .open {
            parameters = [.init(key: "target", type: .target, required: true, positional: true),
                .init(key: "title", type: .boolean), .init(key: "url", type: .boolean), .init(key: "notes", type: .boolean), .init(key: "block", type: .text),
                .init(key: "row", type: .text), .init(key: "column", type: .text)]
        }
        return .init(contract: .init(id: rawValue, version: self == .query ? 2 : 1), syntax: .init(
            paths: [["search", names[0]], ["搜索", names[1]]], parameters: parameters,
            input: self == .tasks ? .contentSearch : .none,
            output: self == .query ? .contentSearch : self == .tasks ? .taskSearchMatches : .none,
            pipelineInput: self == .tasks ? .required : nil))
    }
}

@MainActor final class CoreSearchAction: BaseAction, CorePipelineAction {
    let operation: CoreSearchOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    var supportsPipeline: Bool { operation == .query || operation == .tasks }
    init(_ operation: CoreSearchOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "content.search.action." + operation.names[0],
            englishTitle: operation.names[0], chineseTitle: operation.names[1],
            commandNames: ["search " + operation.names[0], "搜索 " + operation.names[1]], category: .diary, recordsUndo: false)
    }

    func invoke(_ input: CoreSearchActionInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let search = workspace.search else { return .init(success: false, messageKey: "content.search.unavailable") }
        guard search.accepts(input.source) else { return .init(success: false, messageKey: "content.search.updated") }
        let work: Task<Void, Never>?
        switch operation {
        case .query:
            guard let text = input.text else { return .init(success: false, messageKey: "core.tasks.invalid") }
            workspace.dismissPreview()
            work = search.search(text, localeIdentifier: workspace.searchLocaleIdentifier, immediately: input.immediately)
        case .tasks: return .init(success: false, messageKey: "core.pipeline.inputRequired")
        case .next: workspace.dismissPreview(); work = search.loadMore(from: input.source)
        case .open:
            guard let object = input.object else { return .init(success: false, messageKey: "core.tasks.invalid") }
            workspace.dismissPreview(); work = search.open(object, location: input.location, from: input.source)
        case .cancel:
            if let query = search.query {
                search.cancel()
                if let command, workspace.tasks.commandBuffer.matches(command) { workspace.restoreSearchInput(query.text) }
            } else {
                search.clear()
                if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            }
            return .init(success: true, messageKey: search.phase.messageKey)
        case .clear:
            let query = search.query
            search.clear()
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            else if let query, workspace.tasks.commandDraft.utf8.elementsEqual(query.text.utf8) { workspace.restoreSearchInput("") }
            return .init(success: true, messageKey: search.phase.messageKey)
        }
        guard let work else { return .init(success: false, messageKey: search.phase.messageKey) }
        let job = search.operationID
        let source = command
        if let source {
            Task { [weak workspace, weak search] in
                await work.value
                guard let workspace, let search, search.operationID == job, search.completedOperation == job,
                      workspace.tasks.commandBuffer.matches(source), let query = search.query else { return }
                workspace.restoreSearchInput(query.text)
            }
        }
        return .init(success: true, messageKey: operation == .open ? "content.search.opening" : "content.search.running")
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreContentFailure.invalidTarget }
        if operation == .open { workspace.search?.enterCommand() }
        let input = try CoreSearchCommandInput(step, workspace: workspace)
        return invoke(input.value, command: workspace.tasks.commandBuffer.capture(source))
    }

    func performPipeline(_ step: BoundCommandStep, input: CorePipelineValue, context: CorePipelineContext) async throws -> CorePipelineValue {
        guard let workspace, let search = workspace.search else { throw CorePipelineFailure.sessionChanged }
        switch (operation, input) {
        case (.query, .none):
            let input = try CoreSearchCommandInput(step, workspace: workspace)
            guard let text = input.value.text else { throw CorePipelineFailure.invalidPlan }
            let value = try await search.readForPipeline(.init(library: context.library, text: text, localeIdentifier: context.locale))
            switch value.status {
            case .complete: return .search(value)
            case .partial: throw CorePipelineFailure.partialSearch
            case .cancelled: throw CancellationError()
            }
        case (.tasks, .search(let snapshot)):
            guard snapshot.query.library == context.library, let hits = snapshot.completeHits(of: .task) else {
                throw CorePipelineFailure.invalidPlan
            }
            return .tasks(query: snapshot.query, hits: hits)
        default: throw CorePipelineFailure.invalidPlan
        }
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: CoreSearchOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreContentFailure.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreSearchActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreSearchOperation.allCases.map { CoreSearchAction($0, workspace: workspace) }
    }
}
