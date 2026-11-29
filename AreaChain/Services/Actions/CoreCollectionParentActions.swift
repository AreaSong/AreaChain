import ApplicationCore
import CoreContracts
import Foundation

enum CoreCollectionParentOperation: String, CaseIterable {
    case hierarchy, reparent
    case detach = "detach-parent"
    case more = "children-more"
    case openParent = "open-parent"
    case openChild = "open-child"
    case history = "parent-history"
    case historyMore = "parent-history-more"
    case resolve = "parent-resolve"
    case retry = "parent-retry"

    var id: String { "collection." + rawValue }
    var titleKey: String { "collections.parent.action." + rawValue }
    var chinese: String {
        switch self {
        case .hierarchy: "查看归属"
        case .reparent: "设置父集合"
        case .detach: "解除父归属"
        case .more: "更多子集合"
        case .openParent: "打开父集合"
        case .openChild: "打开子集合"
        case .history: "归属记录"
        case .historyMore: "更多归属记录"
        case .resolve: "核对归属请求"
        case .retry: "重试归属请求"
        }
    }

    var registration: CommandRegistration {
        var parameters: [CommandParameter]
        if self == .resolve || self == .retry {
            parameters = [.init(key: "request", type: .text, required: true),
                .init(key: "invocation", type: .text, required: true)]
        } else { parameters = [.init(key: "target", type: .target, required: true, positional: true)] }
        if self == .reparent { parameters.append(.init(key: "parent", type: .target, required: true)) }
        if self == .openChild { parameters.append(.init(key: "child", type: .target, required: true)) }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["collection", rawValue], ["集合", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreCollectionParentActionInput {
    var owner: CollectionTargetLookup?
    var target: CollectionTargetLookup?
    var seen: CoreCollectionParentObservation?
    var destination: ObjectRevisionRef?
    var request: CommitRequestRef?
    var childCursor: CollectionChildCursor?
    var historyCursor: CollectionParentHistoryCursor?
}

@MainActor final class CoreCollectionParentAction: BaseAction, CoreCommandAction {
    let operation: CoreCollectionParentOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreCollectionParentOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation
        self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: operation.titleKey, englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .collection, recordsUndo: false)
    }

    func invoke(_ input: CoreCollectionParentActionInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let collections = workspace.collections, let parents = collections.parents else {
            return .init(success: false, messageKey: "collections.parent.readFailed")
        }
        do {
            if let command, !workspace.tasks.commandBuffer.matches(command) { throw CoreCollectionFailure.invalidInput }
            if operation == .resolve || operation == .retry {
                guard let request = input.request else { throw CoreCollectionFailure.invalidInput }
                try parents.recover(request, retry: operation == .retry, command: command, session: collections)
            } else {
                guard let owner = input.owner else { throw CoreCollectionFailure.invalidInput }
                try invoke(owner, input: input, command: command, collections: collections, parents: parents)
            }
            workspace.dismissPreview()
            workspace.navigation.selectedTab = .collections
            return .init(success: false, messageKey: "collections.parent.processing")
        } catch CoreCollectionFailure.unresolved {
            return .init(success: false, messageKey: "collections.parent.uncertain")
        } catch CoreCollectionFailure.busy {
            return .init(success: false, messageKey: "collections.parent.processing")
        } catch {
            return .init(success: false, messageKey: "collections.parent.invalid")
        }
    }

    private func invoke(_ owner: CollectionTargetLookup, input: CoreCollectionParentActionInput, command: CoreCommandSubmission?,
                        collections: CoreCollectionsSession, parents: CoreCollectionParents) throws {
        switch operation {
        case .hierarchy:
            try collections.open(owner, command: command, requiresHierarchy: true)
        case .reparent, .detach:
            if operation == .reparent, input.target == nil { throw CoreCollectionFailure.invalidInput }
            let parent = operation == .reparent ? input.target : nil
            try parents.change(owner, to: parent, seen: input.seen, command: command, session: collections)
        case .more: try parents.moreChildren(owner, cursor: input.childCursor, seen: input.seen, command: command, session: collections)
        case .openParent, .openChild:
            if operation == .openChild, input.target == nil { throw CoreCollectionFailure.invalidInput }
            try parents.openRelative(owner, child: operation == .openChild ? input.target : nil, seen: input.seen,
                destination: input.destination, command: command, session: collections)
        case .history, .historyMore:
            try parents.showHistory(owner, more: operation == .historyMore, cursor: input.historyCursor, command: command, session: collections)
        case .resolve, .retry: throw CoreCollectionFailure.invalidInput
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let collections = workspace.collections else { throw CoreCollectionFailure.invalidInput }
        let command = workspace.tasks.commandBuffer.capture(source)
        var input = CoreCollectionParentActionInput(), request: UUID?, invocation: UUID?
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreCollectionFailure.invalidInput }
            switch (key, values[0]) {
            case ("target", .target(let word)): input.owner = try CoreCollectionAction.lookup(word, collections: collections)
            case ("parent", .target(let word)), ("child", .target(let word)):
                input.target = try CoreCollectionAction.lookup(word, collections: collections)
            case ("request", .text(let value)): request = UUID(uuidString: value)
            case ("invocation", .text(let value)): invocation = UUID(uuidString: value)
            default: throw CoreCollectionFailure.invalidInput
            }
        }
        if operation == .resolve || operation == .retry {
            guard let request, let invocation else { throw CoreCollectionFailure.invalidInput }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: request))
        }
        return invoke(input, command: command)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreCollectionFailure.invalidInput }
        let command = try CommandBinder.bind(syntax, registrations: [registration])
        guard command.steps.count == 1, let step = command.steps.first else { throw CoreCollectionFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreCollectionParentActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreCollectionParentOperation.allCases.map { CoreCollectionParentAction($0, workspace: workspace) }
    }
}

extension CoreWorkspaceSession {
    func invokeCollectionParent(_ operation: CoreCollectionParentOperation, input: CoreCollectionParentActionInput) {
        guard let action = registry.action(for: .init(operation.id)) as? CoreCollectionParentAction else { return }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
    }
}
