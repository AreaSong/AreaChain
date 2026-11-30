import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreSearchActionInput {
    var text: String?
    var query: ContentSearchQuery?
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
        if self == .query {
            return .init(contract: .init(id: rawValue, version: 3), syntax: .init(paths: PipelineCompletionContract.query.syntax.paths,
                parameters: [.init(key: "text", type: .text, positional: true), .init(key: "types", type: .text), .init(key: "tags", type: .text)],
                input: .none, output: .contentSearch))
        }
        if self == .tasks { return PipelineCompletionContract.tasks }
        var parameters: [CommandParameter] = []
        if self == .open {
            parameters = [.init(key: "target", type: .target, required: true, positional: true),
                .init(key: "title", type: .boolean), .init(key: "url", type: .boolean), .init(key: "notes", type: .boolean), .init(key: "block", type: .text),
                .init(key: "row", type: .text), .init(key: "column", type: .text)]
        }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(
            paths: [["search", names[0]], ["搜索", names[1]]], parameters: parameters, input: .none, output: .none))
    }
}

@MainActor final class CoreSearchAction: BaseAction, CorePipelineAction {
    let operation: CoreSearchOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    var supportsPipeline: Bool { operation == .query || operation == .tasks }
    var pipelineRegistration: CommandRegistration { operation == .query ? PipelineCompletionContract.query : registration }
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
            guard let query = input.query ?? input.text.map({
                ContentSearchQuery(library: workspace.library, text: $0, localeIdentifier: workspace.searchLocaleIdentifier)
            }), query.library == workspace.library else { return .init(success: false, messageKey: "core.tasks.invalid") }
            workspace.savedDefinitionSearchReturn = nil
            workspace.dismissPreview()
            work = search.search(query, immediately: input.immediately)
        case .tasks: return .init(success: false, messageKey: "core.pipeline.inputRequired")
        case .next: workspace.dismissPreview(); work = search.loadMore(from: input.source)
        case .open:
            guard let object = input.object else { return .init(success: false, messageKey: "core.tasks.invalid") }
            let isCollection = search.snapshot?.hit(for: object)?.kind == .collection
            if !isCollection, search.query?.hasFilters != true { workspace.dismissPreview() }
            let current = isCollection ? workspace.collectionSearchOpeningGuard(search, command: command) : nil
            work = search.open(object, location: input.location, from: input.source, acceptsPresentation: current)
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
            workspace.savedDefinitionSearchReturn = nil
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
        do {
            let input = try CoreSearchCommandInput(step, workspace: workspace)
            return invoke(input.value, command: workspace.tasks.commandBuffer.capture(source))
        } catch LibraryTagError.unavailable { return .init(success: false, messageKey: "content.search.unavailableTag") }
    }

    func performPipeline(_ step: BoundCommandStep, input: CorePipelineValue, context: CorePipelineContext) async throws -> CorePipelineValue {
        guard let workspace, let search = workspace.search else { throw CorePipelineFailure.sessionChanged }
        switch (operation, input) {
        case (.query, .none):
            let input = try CoreSearchCommandInput(step, workspace: workspace)
            guard let text = input.value.text else { throw CorePipelineFailure.invalidPlan }
            let value = try await search.readForPipeline(.init(library: context.library, text: text, localeIdentifier: context.locale),
                budget: context.searchBudget)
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

extension CoreWorkspaceSession {
    static func isOrdinarySearchInput(_ text: String) -> Bool {
        if case .search = try? CommandParser.parse(text) { return true }
        return false
    }

    @discardableResult func invokeSearch(_ operation: CoreSearchOperation, input: CoreSearchActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreSearchAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }
}
