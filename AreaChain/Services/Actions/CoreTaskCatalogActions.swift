import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTaskCatalogOperation: String, CaseIterable {
    case open = "open-definition", back = "back-to-list"

    var registration: CommandRegistration {
        .init(contract: .init(id: "task." + rawValue, version: 1),
            syntax: .init(paths: [["task", rawValue], ["事项", self == .open ? "打开定义" : "返回列表"]],
                parameters: self == .open ? [.init(key: "target", type: .target, required: true, positional: true)] : [],
                input: .none, output: .none))
    }
}

struct CoreTaskCatalogInput {
    var candidate: TaskDefinitionPage.Candidate?
    var source: CorePlanBrowseSource?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
}

@MainActor final class CoreTaskCatalogAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreTaskCatalogOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreTaskCatalogOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        let declaration = operation.registration
        super.init(id: .init(declaration.contract.id),
            englishTitle: operation == .open ? "Open task definition" : "Return to task list",
            chineseTitle: declaration.syntax.paths[1][1], commandNames: declaration.syntax.paths.map { $0.joined(separator: " ") },
            category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreTaskCatalogInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.registry.action(for: id) === self, workspace.tasks.documentEditingAvailable,
              command.map(workspace.tasks.commandBuffer.matches) != false,
              input.returnInput.map(workspace.tasks.commandBuffer.matches) != false else { throw CoreTaskFailure.invalidInput }
        switch operation {
        case .open:
            guard let candidate = input.candidate, let source = input.source else { throw CoreTaskFailure.invalidInput }
            try workspace.openCatalogDefinition(candidate, source: source, command: command)
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
        case .back:
            try workspace.returnToTaskCatalog(input.returnID, command: command)
        }
        return .init(success: true, messageKey: "core.tasks.ready")
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        let command = workspace.tasks.commandBuffer.capture(source)
        if operation == .back { return try invoke(.init(), command: command) }
        guard step.parameters["target"]?.count == 1, case .target(let word) = step.parameters["target"]?.first else {
            throw CoreTaskFailure.invalidInput
        }
        let origin = workspace.taskCatalogSource
        let candidate = try workspace.catalogDefinition(word)
        return try invoke(.init(candidate: candidate, source: origin), command: command)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else { throw CoreTaskFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreTaskCatalogActions(workspace: CoreWorkspaceSession) -> [CoreTaskCatalogAction] {
        CoreTaskCatalogOperation.allCases.map { CoreTaskCatalogAction($0, workspace: workspace) }
    }
}

extension CoreWorkspaceSession {
    func installTaskCatalog() {
        if tasks.taskCatalogAvailable, tasks.definitions.isAvailable {
            registry.register(StandardActionCatalog.coreTaskCatalogActions(workspace: self))
        } else {
            for operation in CoreTaskCatalogOperation.allCases { registry.unregister(.init(operation.registration.contract.id)) }
        }
    }

    var taskCatalogSource: CorePlanBrowseSource { planBrowseSource(.tab(.allItems), generation: tasks.taskCatalog.generation) }

    @discardableResult func invokeTaskCatalog(_ operation: CoreTaskCatalogOperation, input: CoreTaskCatalogInput) -> Bool {
        guard let action = registry.action(for: .init(operation.registration.contract.id)) as? CoreTaskCatalogAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource { return false }
        catch { tasks.reportFeedback("core.task.catalog.failed"); return false }
    }

    func catalogDefinition(_ word: CommandWord) throws -> TaskDefinitionPage.Candidate {
        guard tasks.usesTaskCatalog, showsPlanLocation(.tab(.allItems)) else { throw CoreTaskFailure.invalidInput }
        let object: ObjectRef
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.definition(let ref)): object = ref
        case .lookup(.name(let name)): object = try tasks.definitions.read(.name(name), library: library).definition.reference.object
        default: throw CoreTaskFailure.invalidInput
        }
        guard let candidate = tasks.taskCatalog.items.first(where: { $0.object == object })?.repeatingCandidate else {
            throw CoreTaskFailure.invalidInput
        }
        return candidate
    }

    func openCatalogDefinition(_ candidate: TaskDefinitionPage.Candidate, source: CorePlanBrowseSource,
                               command: CoreCommandSubmission?) throws {
        let object = candidate.definition.reference.object
        let verify = {
            guard self.taskCatalogSource == source, self.tasks.usesTaskCatalog, self.showsPlanLocation(.tab(.allItems)),
                  self.tasks.taskCatalog.items.first(where: { $0.object == object })?.repeatingCandidate == candidate,
                  self.tasks.taskCatalog.messageKey == nil, let evidence = self.tasks.taskCatalog.evidence,
                  evidence.filter == self.tasks.taskFilters.value(for: .allItems),
                  let reader = self.tasks.port as? any TaskMixedListPersistencePort else { throw CoreCalendarPresentationError.staleSource }
            try reader.verifyTaskListFilter(evidence)
        }
        try verify()
        let content = try tasks.definitions.read(.definition(object), library: library)
        guard content.definition == candidate.definition, content.document.version == candidate.content else {
            throw CoreCalendarPresentationError.staleSource
        }
        try tasks.openTaskEditor(.init(beforeLifecycleAction: verify, expectedDefinition: candidate.definition.reference,
            definitionContent: content, origin: command.map { .command(source: $0.source, submission: $0) }))
        guard let draft = tasks.activeSharedDraft, draft.object == object else { throw CoreTaskFailure.invalidInput }
        tasks.taskCatalog.returnedFrom = .init(object: object, filter: tasks.taskFilters.value(for: .allItems),
            port: tasks.documentPortGeneration, tab: navigation.tabGeneration, editor: tasks.editorSelectionGeneration, draft: draft.id)
    }

    var currentTaskCatalogReturn: CoreTaskCatalogReturn? {
        guard let ticket = tasks.taskCatalog.returnedFrom, tasks.usesTaskCatalog,
              ticket.filter == tasks.taskFilters.value(for: .allItems), tasks.definitionEditing == ticket.object,
              activePlanEditorMatches(port: ticket.port, tab: ticket.tab, editor: ticket.editor, draft: ticket.draft) else { return nil }
        return ticket
    }

    fileprivate func returnToTaskCatalog(_ id: UUID?, command: CoreCommandSubmission?) throws {
        guard let ticket = currentTaskCatalogReturn, id == nil || ticket.id == id else { throw CoreTaskFailure.invalidInput }
        tasks.definitionEditing = nil
        tasks.taskCatalog.returnedFrom = nil
        tasks.taskCatalog.reveal = ticket.object
        try tasks.readTaskCatalog(command: command)
    }
}
