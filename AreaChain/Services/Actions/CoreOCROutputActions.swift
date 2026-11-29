import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreOCROutputInput {
    var job: OCRJobRef?
    var title: String?
    var targetName: String?
    var task: TaskAggregateSnapshot?
    var taskDescription: TaskDefinitionContent?
    var record: RecordAggregateSnapshot?
    var request: CommitRequestRef?
    var expectedJob: OCRJobRef?
    var previewID: UUID?
    var selectionSource: CoreOCRSelectionSource?
}

extension CoreOCROutputOperation {
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = [.init(key: "job", type: .text, positional: true)]
        if self == .newRecord || self == .newTask { parameters.append(.init(key: "title", type: .text, required: self == .newTask)) }
        if self == .appendRecord || self == .appendTask { parameters.append(.init(key: "target", type: .target, required: true)) }
        if self == .resolve || self == .retry { parameters += [.init(key: "request", type: .text), .init(key: "invocation", type: .text)] }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: [["ocr", command], ["识别", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

/// 显式输出才准备目标请求；首先持久绑定完整payload，再调用原Task/Record端口。
@MainActor final class CoreOCROutputAction: BaseAction, CoreCommandAction {
    let operation: CoreOCROutputOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreOCROutputOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "ocr.action." + operation.command,
            englishTitle: operation.command, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreOCROutputInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let ocr = workspace.ocr, !ocr.isRetired, workspace.registry.action(for: id) === self,
              let reference = input.job ?? ocr.selected,
              let job = ocr.jobs[reference], ocr.outputs != nil else { return .init(success: false, messageKey: "ocr.failed") }
        do {
            if let preview = input.previewID, workspace.resourcePreview?.id != preview { throw CoreOCRSessionError.invalidInput }
            if let selection = input.selectionSource, ocr.selectionSource != selection { throw CoreOCRSessionError.invalidInput }
            if let expected = input.expectedJob, ocr.selected != expected { throw CoreOCRSessionError.invalidInput }
            if operation == .resolve || operation == .retry {
                let request: CommitRequestRef
                if let selected = input.request { request = selected }
                else {
                    guard job.bindings.count == 1, let binding = job.bindings.first else { throw CoreOCRSessionError.invalidInput }
                    request = binding.request.reference
                }
                try ocr.recoverOutput(job: reference, request: request, retry: operation == .retry, command: command)
            } else {
                guard job.isComplete, ocr.outputs?.settled(job.bindings) == true else { throw CoreOCRSessionError.pending }
                if ocr.drafts.contains(where: { $0.key.job == reference && $0.value.isDirty }) { throw CoreOCRSessionError.dirtyDraft }
                let resolved = try resolveTask(input, workspace: workspace)
                let record = try input.record ?? readRecord(input.targetName, workspace: workspace)
                try guardTargetDraft(task: resolved.task?.definition.reference.object ?? resolved.description?.definition.reference.object,
                    record: record, workspace: workspace)
                if resolved.description != nil, ocr.outputs?.supportsTaskDescription != true { throw CoreOCRSessionError.invalidInput }
                let titles = job.pages.map { page in
                    let name = workspace.referenceDisplayTitle(page.input.source.object) ?? L10n.string("content.untitled", locale: .current)
                    return name + " — " + L10n.format("ocr.sourcePage", locale: Locale(identifier: workspace.searchLocaleIdentifier), page.input.page)
                }
                let target = try CoreOCRTargetPreparation.prepare(operation, job: job, title: input.title, task: resolved.task,
                    record: record, sectionTitles: titles, taskDescription: resolved.description)
                try ocr.submitOutput(job: reference, target: target, command: command)
                if input.expectedJob != nil && (operation == .newRecord || operation == .newTask) {
                    ocr.outputs?.rememberInput(job: reference, request: target.reference)
                }
            }
            if let work = ocr.work {
                Task { [weak workspace, weak ocr] in
                    await work.value
                    guard let workspace, ocr?.isRetired == false else { return }
                    _ = workspace.records.refresh(); try? workspace.tasks.refresh()
                }
            }
            return .init(success: false, messageKey: ocr.messageKey)
        } catch CoreOCRSessionError.pending { return .init(success: false, messageKey: "ocr.output.needsResolve") }
        catch CoreOCRSessionError.dirtyDraft { return .init(success: false, messageKey: "core.tasks.unsaved") }
        catch { return .init(success: false, messageKey: "ocr.failed") }
    }
    private func resolveTask(_ input: CoreOCROutputInput, workspace: CoreWorkspaceSession) throws
        -> (task: TaskAggregateSnapshot?, description: TaskDefinitionContent?) {
        guard operation == .appendTask else { return (nil, nil) }
        if let target = input.taskDescription { return (nil, target) }
        if let task = input.task { return (task, nil) }
        guard let name = input.targetName, !name.isEmpty else { return (nil, nil) }
        let tasks = workspace.tasks
        if tasks.definitions.isAvailable {
            let value = try tasks.definitions.read(.name(name), library: tasks.library)
            if value.definition.kind == .repeating { return (nil, value) }
            return (try legacyTask(value, tasks: tasks), nil)
        }
        return (try tasks.readTarget(.name(name)), nil)
    }

    private func legacyTask(_ observed: TaskDefinitionContent, tasks: CoreTaskSession) throws -> TaskAggregateSnapshot {
        let task = try tasks.readTarget(.definition(observed.definition.reference.object))
        guard task.sharedDefinitionContent == observed else { throw CoreOCRSessionError.invalidInput }
        return task
    }
    private func readRecord(_ name: String?, workspace: CoreWorkspaceSession) throws -> RecordAggregateSnapshot? {
        guard operation == .appendRecord, let name, !name.isEmpty else { return nil }
        return try workspace.records.readTarget(.name(name))
    }
    private func guardTargetDraft(task: ObjectRef?, record: RecordAggregateSnapshot?, workspace: CoreWorkspaceSession) throws {
        if let record, workspace.records.isDirty(record.metadata.reference.object) { throw CoreOCRSessionError.dirtyDraft }
        if let task, workspace.tasks.definitions.hasDirtyDraft(task) { throw CoreOCRSessionError.dirtyDraft }
        if let task, workspace.tasks.hasPendingSharedContent(for: task) { throw CoreOCRSessionError.pending }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let ocr = workspace.ocr, !ocr.isRetired,
              workspace.registry.action(for: id) === self, step.registration == registration else { throw CoreOCRSessionError.invalidInput }
        var input = CoreOCROutputInput()
        var requestID: UUID?, invocationID: UUID?
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreOCRSessionError.invalidInput }
            switch (key, values[0]) {
            case ("job", .text(let text)):
                if text != "@current" {
                    guard let id = UUID(uuidString: text) else { throw CoreOCRSessionError.invalidInput }
                    input.job = .init(library: ocr.library, invocation: .init(rawValue: id))
                }
            case ("title", .text(let text)): input.title = text
            case ("invocation", .text(let text)):
                guard let id = UUID(uuidString: text) else { throw CoreOCRSessionError.invalidInput }; invocationID = id
            case ("request", .text(let text)):
                guard let id = UUID(uuidString: text) else { throw CoreOCRSessionError.invalidInput }; requestID = id
            case ("target", .target(let word)):
                if operation == .appendRecord { input.record = try workspace.records.commandTarget(word) }
                else if operation == .appendTask {
                    let tasks = workspace.tasks
                    if let shared = try tasks.sharedCommandTarget(word, allowsOccurrence: true) {
                        if shared.definition.kind == .repeating { input.taskDescription = shared }
                        else { input.task = try legacyTask(shared, tasks: tasks) }
                    } else {
                        input.task = try tasks.documentCommandTarget(word)
                    }
                }
                else { throw CoreOCRSessionError.invalidInput }
            default: throw CoreOCRSessionError.invalidInput
            }
        }
        if let requestID {
            guard let reference = input.job ?? ocr.selected, let job = ocr.jobs[reference] else { throw CoreOCRSessionError.invalidInput }
            let matches = job.bindings.filter {
                $0.request.reference.request.rawValue == requestID &&
                    (invocationID == nil || $0.request.reference.invocation.rawValue == invocationID)
            }
            guard matches.count == 1 else { throw CoreOCRSessionError.invalidInput }
            input.request = matches[0].request.reference
        } else if invocationID != nil { throw CoreOCRSessionError.invalidInput }
        return invoke(input, command: ocr.commandBuffer.capture(source))
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreOCRSessionError.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreOCROutputOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreOCRSessionError.invalidInput
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreOCROutputActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreOCROutputOperation.allCases.map { CoreOCROutputAction($0, workspace: workspace) }
    }
}
