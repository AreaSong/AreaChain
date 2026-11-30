import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTrashOperation: String, CaseIterable {
    case list, find, more, inspect, restore, back

    var identity: ActionID { .init("trash." + rawValue) }
    var chinese: String {
        switch self {
        case .list: "列表"
        case .find: "查找"
        case .more: "更多"
        case .inspect: "检查"
        case .restore: "恢复"
        case .back: "返回"
        }
    }
    var registration: CommandRegistration {
        let kind = CommandParameter(key: "kind", type: .choice(["task", "record", "resource", "bookmark", "collection", "tag"]))
        let sort = CommandParameter(key: "sort", type: .choice(TrashSort.allCases.map(\.rawValue)))
        let parameters: [CommandParameter] = switch self {
        case .list: [kind, sort]
        case .find: [.init(key: "text", type: .text, required: true, positional: true), kind, sort]
        case .inspect, .restore: [.init(key: "target", type: .target, required: true, positional: true), kind]
        case .more, .back: []
        }
        return .init(contract: .init(id: identity.rawValue, version: self == .list || self == .find ? 2 : 1), syntax: .init(
            paths: [["trash", rawValue], ["回收站", chinese]], parameters: parameters, input: .none, output: .none))
    }
}

struct CoreTrashInput {
    var text: String?
    var kind: ContentSearchObjectKind?
    var sort: TrashSort?
    var target: TrashTarget?
    var ticket: CoreTrashRowTicket?
    var moreTicket: CoreTrashMoreTicket?
    var returnSource: CoreTrashInspection?
}

@MainActor
final class CoreTrashAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreTrashOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreTrashOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: operation.identity, titleKey: "core.trash." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: ["trash " + operation.rawValue, "回收站 " + operation.chinese], category: .diary, recordsUndo: false)
    }

    func invoke(_ input: CoreTrashInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let trash = workspace.trash, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self,
              command.map(workspace.tasks.commandBuffer.matches) != false else {
            return .init(success: false, messageKey: "core.trash.stale")
        }
        do {
            switch operation {
            case .list, .find:
                let text = input.text ?? ""
                let locale = workspace.searchLocaleIdentifier
                guard text.utf8.count <= 4_096, (1...128).contains(locale.utf8.count),
                      operation != .find || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw TrashReadError.invalidQuery
                }
                workspace.revealTrash()
                let query = TrashQuery(text: .init(library: workspace.library, text: text, localeIdentifier: locale), kind: input.kind,
                    sort: input.sort ?? trash.query?.sort ?? .recent)
                return load(query, more: false, in: workspace, trash: trash, command: command)
            case .more:
                guard workspace.navigation.selectedTab == .trash, let query = trash.query, trash.next != nil, trash.work == nil,
                      input.moreTicket.map({ $0.matches(workspace) }) != false else {
                    throw TrashReadError.staleCursor
                }
                return load(query, more: true, in: workspace, trash: trash, command: command)
            case .inspect, .restore:
                let item: TrashListItem
                if let ticket = input.ticket {
                    guard ticket.matches(workspace) else { throw TrashReadError.staleCursor }
                    item = ticket.item
                } else if let target = input.target { item = try trash.read(target) }
                else { throw TrashReadError.missingTombstone }
                guard command.map(workspace.tasks.commandBuffer.matches) != false else { throw TrashReadError.staleCursor }
                return try workspace.dispatchTrash(operation, item: item, ticket: input.ticket, command: command)
            case .back:
                guard workspace.returnToTrash(input.returnSource) else { throw TrashReadError.staleCursor }
            }
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            return .init(success: true, messageKey: trash.messageKey)
        } catch TrashReadError.ambiguousName { return .init(success: false, messageKey: "core.trash.ambiguous") }
        catch TrashReadError.invalidQuery { return .init(success: false, messageKey: "core.trash.invalid") }
        catch { return .init(success: false, messageKey: "core.trash.stale") }
    }

    private func load(_ query: TrashQuery, more: Bool, in workspace: CoreWorkspaceSession, trash: CoreTrashSession,
                      command: CoreCommandSubmission?) -> CoreCommandResult {
        let tab = workspace.navigation.tabGeneration, port = workspace.tasks.documentPortGeneration
        trash.load(query, more: more) { [weak workspace, weak trash] in
            guard let workspace, let trash, workspace.trash === trash, workspace.tasks.documentEditingAvailable,
                  workspace.tasks.documentPortGeneration == port, workspace.navigation.selectedTab == .trash,
                  workspace.navigation.tabGeneration == tab else { return }
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
        }
        return .init(success: true, messageKey: trash.messageKey)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw TrashReadError.invalidQuery }
        let kind = step.parameters["kind"]?.first.flatMap { value -> ContentSearchObjectKind? in
            guard case .choice(let raw) = value else { return nil }
            return .init(rawValue: raw)
        }
        var input = CoreTrashInput(kind: kind)
        if case .text(let text)? = step.parameters["text"]?.first { input.text = text }
        if case .choice(let raw)? = step.parameters["sort"]?.first {
            guard let sort = TrashSort(rawValue: raw) else { throw TrashReadError.invalidQuery }
            input.sort = sort
        }
        if case .target(let word)? = step.parameters["target"]?.first {
            switch try CommandTargetResolver.classify(word, in: .init(library: workspace.library)) {
            case .lookup(.definition(let ref)): input.target = .object(ref, kind: kind)
            case .lookup(.name(let name)):
                guard let kind else { return .init(success: false, messageKey: "core.trash.kindRequired") }
                input.target = .name(name, kind: kind)
            default: throw TrashReadError.invalidQuery
            }
        }
        return invoke(input, command: workspace.tasks.commandBuffer.capture(source))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw TrashReadError.invalidQuery }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw TrashReadError.invalidQuery }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}
