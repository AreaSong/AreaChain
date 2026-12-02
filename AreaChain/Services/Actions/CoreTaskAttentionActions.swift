import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreAttentionOperation: String, CaseIterable {
    case show, filters, refresh, more, select, clearSelection = "clear-selection", open, complete, back

    private var chinese: String {
        switch self {
        case .show: "打开"
        case .filters: "范围"
        case .refresh: "刷新"
        case .more: "更多"
        case .select: "选择执行"
        case .clearSelection: "清除选择"
        case .open: "打开执行"
        case .complete: "完成执行"
        case .back: "返回待处理"
        }
    }
    var id: String { "pending." + rawValue }
    var registration: CommandRegistration {
        let parameters: [CommandParameter] = switch self {
        case .filters:
            [.init(key: "scope", type: .choice(TaskAttentionLane.allCases.map(\.rawValue)), positional: true),
             .init(key: "days", type: .text)]
        case .select, .open, .complete: [.init(key: "target", type: .target, positional: true)]
        default: []
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["pending", rawValue], ["待处理", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreAttentionInput {
    var filter: TaskAttentionLane?
    var days: Int?
    var item: TaskRecurrencePlanItem?
    var source: CorePlanBrowseSource?
    var cursor: TaskAttentionCursor?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
}

struct CoreAttentionReturn {
    let id = UUID()
    let scope: CoreTaskAttentionSession.Scope
    let query: TaskAttentionQuery
    let through: Instant?
    let occurrence: OccurrenceRef
    let filter: TaskListFilter
    let port: UUID
    let tab: UUID
    let editor: UUID
    let draft: UUID
}

@MainActor final class CoreAttentionAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreAttentionOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreAttentionOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        let paths = operation.registration.syntax.paths
        super.init(id: .init(operation.id), englishTitle: paths[0][1], chineseTitle: paths[1][1],
            commandNames: paths.map { $0.joined(separator: " ") }, category: .planning, recordsUndo: false)
    }

    func invoke(_ input: CoreAttentionInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.attentionAvailable, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self, command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        let session = workspace.tasks.attention
        guard input.returnInput.map(workspace.tasks.commandBuffer.matches) != false,
              input.returnID.map({ $0 == workspace.currentAttentionReturn?.id }) != false,
              input.cursor.map({ $0 == session.next }) != false,
              input.source.map({ $0 == workspace.attentionSource && session.isCurrentPage }) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        return try workspace.performAttention(operation, input: input, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        var input = CoreAttentionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch (key, values[0]) {
            case ("scope", .choice(let raw)): input.filter = TaskAttentionLane(rawValue: raw)
            case ("days", .text(let raw)):
                guard let days = Int(raw), days > 0 else { throw CoreTaskFailure.invalidInput }
                input.days = days
            case ("target", .target(let word)):
                guard let item = try workspace.tasks.attention.explicitItem(word, library: workspace.library) else {
                    throw CoreTaskFailure.invalidInput
                }
                input.item = item
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return try invoke(input, command: workspace.tasks.commandBuffer.capture(source))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else { throw CoreTaskFailure.invalidInput }
        let reply = try performCommand(step, source: arguments.rawInput)
        guard reply.success else { throw ActionExecutionError.executionFailed(reply.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(reply.messageKey), locale: .current))
    }
}

extension CoreWorkspaceSession {
    private var attention: CoreTaskAttentionSession { tasks.attention }
    var attentionAvailable: Bool { tasks.port is any TaskAttentionPersistencePort && tasks.definitions.isAvailable }
    var attentionSource: CorePlanBrowseSource { planBrowseSource(attention.location, generation: attention.generation) }
    var currentAttentionReturn: CoreAttentionReturn? {
        currentAttentionReturn(for: attention)
    }

    func currentAttentionReturn(for attention: CoreTaskAttentionSession) -> CoreAttentionReturn? {
        guard let ticket = attention.returnedFrom,
              activePlanEditorMatches(port: ticket.port, tab: ticket.tab, editor: ticket.editor, draft: ticket.draft),
              attention.isCurrent(ticket.query, through: ticket.through),
              ticket.filter == tasks.taskFilters.value(for: attention.location.tab) else { return nil }
        return ticket
    }

    func installAttention() {
        if attentionAvailable { registry.register(CoreAttentionOperation.allCases.map { CoreAttentionAction($0, workspace: self) }) }
        else { for operation in CoreAttentionOperation.allCases { registry.unregister(.init(operation.id)) } }
    }

    @discardableResult func invokeAttention(_ operation: CoreAttentionOperation, input: CoreAttentionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreAttentionAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.pending.invalid"); return false }
    }

    func observeAttention(force: Bool = false) {
        guard attentionAvailable else { return }
        observeAttention(attention, scope: attention.scope, force: force)
    }

    func observeAttention(_ attention: CoreTaskAttentionSession, scope: CoreTaskAttentionSession.Scope, force: Bool) {
        guard attention.isCurrentPage, tasks.documentEditingAvailable else { return }
        if attention.isReading, attention.currentEnvironment { return }
        if !force, attention.scope == scope, attention.currentEnvironment, attention.query != nil,
           attention.next != nil || !attention.rows.isEmpty || attention.complete || attention.messageKey != nil { return }
        do { try attention.read(scope) }
        catch { tasks.reportFeedback("core.pending.invalid") }
    }

    func performAttention(_ operation: CoreAttentionOperation, input: CoreAttentionInput,
                          command: CoreCommandSubmission?) throws -> CoreCommandResult {
        switch operation {
        case .show, .filters, .refresh, .more, .back:
            try showAttention(operation, input: input, command: command)
            return .init(success: true, messageKey: "core.pending.ready")
        case .clearSelection:
            guard attention.isCurrentPage, attention.currentEnvironment else { throw CoreTaskFailure.invalidInput }
            attention.select(nil)
        case .select, .open, .complete:
            guard let item = input.item ?? attention.occurrence.flatMap(attention.item),
                  attention.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
            let filterSelection = try tasks.captureTaskListSelection(item.reference, from: attention.location)
            if operation == .select { attention.select(item.reference) }
            if operation == .open { try openAttentionItem(item, command: command) }
            if operation == .complete {
                var target = item.executionInput
                target.filterSelection = filterSelection
                target.origin = command.map { .command(source: $0.source, submission: $0) }
                guard tasks.invoke(.complete, input: target) else { throw CoreTaskFailure.reportedFailure }
                return .init(success: true, messageKey: tasks.messageKey, messageArguments: tasks.messageArguments)
            }
        }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.pending.ready")
    }

    private func showAttention(_ operation: CoreAttentionOperation, input: CoreAttentionInput,
                               command: CoreCommandSubmission?) throws {
        var scope = attention.scope
        if operation == .filters {
            if let filter = input.filter { scope.lane = filter }
            if let days = input.days { scope.upcomingDays = days }
            guard input.filter != nil || input.days != nil else { throw CoreTaskFailure.invalidInput }
        }
        if operation == .more, !attention.isCurrentPage { throw CoreTaskFailure.invalidInput }
        if operation == .back {
            guard let ticket = currentAttentionReturn else { throw CoreTaskFailure.invalidInput }
            scope = ticket.scope; attention.returnedFrom = nil
        }
        _ = try attention.makeQuery(scope)
        if !attention.isCurrentPage {
            dismissPreview(); search?.dismissResultsForNavigation()
            navigation.selectedTab = .pending
        }
        try attention.read(scope, extending: operation == .more, command: command)
    }

    func openAttentionItem(_ item: TaskRecurrencePlanItem, command: CoreCommandSubmission?, in session: CoreTaskAttentionSession? = nil) throws {
        let attention = session ?? self.attention
        guard let query = attention.query, attention.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
        let scope = attention.scope
        var source = attention.source
        let draft = try openPlanExecution(item, command: command, assertCurrent: {
            guard attention.source == source, attention.item(item.reference) == item else {
                throw CoreCalendarPresentationError.staleSource
            }
            _ = try self.tasks.captureTaskListSelection(item.reference, from: attention.location)
        }, select: {
            attention.select(item.reference); source = attention.source
        })
        if let preview = attention.location.preview { tasks.todayPreviews.focused = preview }
        attention.returnedFrom = .init(scope: scope, query: query, through: attention.nextChange,
            occurrence: item.reference, filter: tasks.taskFilters.value(for: attention.location.tab), port: tasks.documentPortGeneration,
            tab: navigation.tabGeneration, editor: tasks.editorSelectionGeneration, draft: draft.id)
    }
}
