import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 完整命令和按钮进入同一typed应用入口；草稿修改与持久提交由显式draft选项区分。
@MainActor final class CoreDocumentAction: BaseAction, CoreCommandAction {
    let kind: CoreDocumentActionKind
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { kind.registration }

    init(_ kind: CoreDocumentActionKind, workspace: CoreWorkspaceSession) {
        self.kind = kind; self.workspace = workspace
        super.init(id: .init(kind.rawValue), titleKey: "content.action." + kind.command,
            englishTitle: kind.command, chineseTitle: kind.chinese,
            commandNames: ["content " + kind.command, "正文 " + kind.chinese], category: .diary, recordsUndo: false)
    }

    func invokeDraft(_ operation: CoreDocumentOperation, editor: CoreDocumentEditorSession) -> CoreCommandResult {
        do {
            guard let workspace, workspace.owns(editor), CoreDocumentActionKind.kind(operation) == kind else {
                throw CoreContentFailure.invalidTarget
            }
            try CoreDocumentOperations.apply(operation, to: editor)
            return .init(success: true, messageKey: "content.draft.changed")
        } catch { return .init(success: false, messageKey: "content.operation.failed") }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreContentFailure.invalidTarget }
        let input = try CoreDocumentCommandInput(step)
        let submitted = workspace.tasks.commandBuffer.capture(source)
        let editor: CoreDocumentEditorSession
        let task: TaskAggregateSnapshot?
        let record: RecordAggregateSnapshot?
        if input.draft {
            editor = try workspace.draftEditor(input.target, owner: input.owner); task = nil; record = nil
        } else if input.owner == "task" {
            let value = try workspace.tasks.documentCommandTarget(input.target)
            task = value; record = nil; editor = CoreDocumentEditorSession(value.document)
        } else {
            let value = try workspace.records.commandTarget(input.target)
            record = value; task = nil; editor = CoreDocumentEditorSession(value.document)
        }
        let operation = try input.operation(kind, document: editor.document, workspace: workspace)
        let result: CoreCommandResult
        if input.draft { result = invokeDraft(operation, editor: editor) }
        else if let task {
            guard ![.undoDraft, .redoDraft].contains(kind) else { throw CoreContentFailure.invalidTarget }
            try CoreDocumentOperations.apply(operation, to: editor)
            let submission = try editor.prepareSubmission()
            let success = workspace.tasks.invoke(.edit, input: .init(fields: ["title": task.definition.title],
                target: task.occurrence.reference, snapshot: task, documentSubmission: submission,
                origin: .command(source: source, submission: submitted)))
            result = .init(success: success, messageKey: workspace.tasks.messageKey)
        } else if let record {
            guard ![.undoDraft, .redoDraft].contains(kind) else { throw CoreContentFailure.invalidTarget }
            let success = workspace.records.documentCommand(record, operation: operation, command: submitted)
            result = .init(success: success, messageKey: workspace.records.messageKey)
        } else { throw CoreContentFailure.invalidTarget }
        if input.draft, result.success { workspace.tasks.commandBuffer.acknowledge(submitted) }
        return result
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: CoreDocumentActionKind.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == kind.rawValue else {
            throw CoreContentFailure.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreDocumentActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreDocumentActionKind.allCases.map { CoreDocumentAction($0, workspace: workspace) }
    }
}
