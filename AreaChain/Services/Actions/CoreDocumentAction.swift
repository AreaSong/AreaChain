import ApplicationCore
import CoreContracts
import Domain
import Foundation

@MainActor enum CoreDocumentCommandTarget {
    case draft(CoreDocumentEditorSession), task(TaskAggregateSnapshot), taskDefinition(TaskDefinitionContent), record(RecordAggregateSnapshot)

    init(_ input: CoreDocumentCommandInput, workspace: CoreWorkspaceSession) throws {
        if input.draft { self = .draft(try workspace.draftEditor(input.target, owner: input.owner)) }
        else if input.owner == "task" {
            if let content = try workspace.tasks.sharedCommandTarget(input.target, allowsOccurrence: true) { self = .taskDefinition(content) }
            else { self = .task(try workspace.tasks.documentCommandTarget(input.target)) }
        }
        else { self = .record(try workspace.records.commandTarget(input.target)) }
    }

    var document: ContentDocument {
        switch self {
        case .draft(let editor): editor.document
        case .task(let value): value.document
        case .taskDefinition(let value): value.document
        case .record(let value): value.document
        }
    }
}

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
        guard let workspace, workspace.tasks.documentEditingAvailable, workspace.registry.action(for: id) === self,
              step.registration == registration else {
            throw CoreContentFailure.invalidTarget
        }
        let input = try CoreDocumentCommandInput(step)
        let buffer = workspace.tasks.commandBuffer, submitted = buffer.capture(source)
        let changesReference = kind == .insertReference || kind == .replaceReference
        if changesReference || kind == .importCSV, !buffer.matches(submitted) {
            return .init(success: false, messageKey: kind == .importCSV ? "content.table.csv.changed" : "content.operation.failed")
        }
        let target = try CoreDocumentCommandTarget(input, workspace: workspace)
        if kind == .importCSV {
            let before = try input.beforeTableOrBlock(in: target.document)
            return try beginImport(target, before: before, command: submitted) { try input.csvSource(in: workspace) }
        }
        let operation = try input.operation(kind, document: target.document, workspace: workspace)
        if changesReference, !buffer.matches(submitted) { return .init(success: false, messageKey: "content.operation.failed") }
        return try apply(operation, target: target, command: submitted, workspace: workspace)
    }

    func beginImport(_ target: CoreDocumentCommandTarget, before: BodyBlockID? = nil, command: CoreCommandSubmission? = nil,
                     source: () throws -> ContentVersionRef) throws -> CoreCommandResult {
        guard kind == .importCSV, let workspace else { throw CoreContentFailure.invalidTarget }
        return try workspace.tableImport.begin(target, before: before, command: command,
            workspace: workspace, source: source) { [weak self, weak workspace] operation in
            guard let self, let workspace else { throw CoreContentFailure.invalidTarget }
            return try self.apply(operation, target: target, command: command, workspace: workspace)
        }
    }

    private func apply(_ operation: CoreDocumentOperation, target: CoreDocumentCommandTarget,
                       command: CoreCommandSubmission?, workspace: CoreWorkspaceSession) throws -> CoreCommandResult {
        switch target {
        case .draft(let editor):
            let result = invokeDraft(operation, editor: editor)
            if result.success, let command { workspace.tasks.commandBuffer.acknowledge(command) }
            return result
        case .task(let task):
            guard let command else { throw CoreContentFailure.invalidTarget }
            guard ![.undoDraft, .redoDraft].contains(kind) else { throw CoreContentFailure.invalidTarget }
            let editor = CoreDocumentEditorSession(task.document)
            try CoreDocumentOperations.apply(operation, to: editor)
            let submission = try editor.prepareSubmission()
            let success = workspace.tasks.invoke(.edit, input: .init(fields: ["title": task.definition.title],
                target: task.occurrence.reference, snapshot: task, documentSubmission: submission,
                origin: .command(source: command.source, submission: command)))
            return .init(success: success, messageKey: workspace.tasks.messageKey)
        case .taskDefinition(let content):
            guard let command, ![.undoDraft, .redoDraft].contains(kind) else { throw CoreContentFailure.invalidTarget }
            let editor = CoreDocumentEditorSession(content.document)
            try CoreDocumentOperations.apply(operation, to: editor)
            let submission = try editor.prepareSubmission()
            let success = workspace.tasks.invoke(.edit, input: .init(definitionContent: content, documentSubmission: submission,
                origin: .command(source: command.source, submission: command)))
            return .init(success: success, messageKey: workspace.tasks.messageKey)
        case .record(let record):
            guard let command else { throw CoreContentFailure.invalidTarget }
            guard ![.undoDraft, .redoDraft].contains(kind) else { throw CoreContentFailure.invalidTarget }
            let success = workspace.records.documentCommand(record, operation: operation, command: command)
            return .init(success: success, messageKey: workspace.records.messageKey)
        }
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
        CoreDocumentActionKind.allCases.filter { $0 != .importCSV || workspace.resources != nil }
            .map { CoreDocumentAction($0, workspace: workspace) }
    }
}
