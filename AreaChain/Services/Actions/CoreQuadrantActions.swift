import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreQuadrantOperation: String, CaseIterable {
    case day, previous, next, today, more, refresh, select, clearSelection = "clear-selection", open, complete, move, back

    var names: [String] {
        switch self {
        case .day: ["day", "选日"]
        case .previous: ["previous", "前一天"]
        case .next: ["next", "后一天"]
        case .today: ["today", "今天"]
        case .more: ["more", "更多"]
        case .refresh: ["refresh", "刷新"]
        case .select: ["select", "选择执行"]
        case .clearSelection: ["clear-selection", "清除选择"]
        case .open: ["open", "打开执行"]
        case .complete: ["complete", "完成执行"]
        case .move: ["move", "移入"]
        case .back: ["back", "返回四象限"]
        }
    }

    var id: String { "quadrant." + rawValue }
    var registration: CommandRegistration {
        var paths = [["quadrant", names[0]], ["四象限", names[1]]]
        var parameters: [CommandParameter] = []
        switch self {
        case .day: parameters = [.init(key: "date", type: .text, required: true, positional: true), .init(key: "zone", type: .text)]
        case .select, .open, .complete, .move:
            parameters = [.init(key: "target", type: .target, positional: true)]
            if self == .move {
                paths += [["quad-move"], ["移入象限"]]
                parameters.append(.init(key: "quadrant", type: .choice(TaskPriority.allCases.map(\.rawValue)), required: true))
            }
        default: break
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: paths, parameters: parameters, input: .none, output: .none))
    }
}

struct CoreQuadrantInput {
    var day: CivilDate?
    var zone: PlanningTimeZone?
    var item: TaskRecurrencePlanItem?
    var priority: TaskPriority?
    var source: CorePlanBrowseSource?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
}

@MainActor final class CoreQuadrantAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreQuadrantOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreQuadrantOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), englishTitle: operation.names[0], chineseTitle: operation.names[1],
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .planning, recordsUndo: false)
    }

    func invoke(_ input: CoreQuadrantInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.quadrantAvailable, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self, command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        guard input.returnInput.map(workspace.tasks.commandBuffer.matches) != false,
              input.returnID.map({ $0 == workspace.currentQuadrantReturn?.id }) != false,
              input.source.map({ $0 == workspace.quadrantSource && workspace.tasks.quadrant.isCurrentPage }) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        return try workspace.performQuadrant(operation, input: input, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        let command = workspace.tasks.commandBuffer.capture(source)
        var input = CoreQuadrantInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch (key, values[0]) {
            case ("date", .text(let raw)): input.day = try CoreRecordDates.explicitDay(raw, validation: .storedCivilDate)
            case ("zone", .text(let raw)): input.zone = try PlanningTimeZone(raw)
            case ("quadrant", .choice(let raw)): input.priority = TaskPriority(rawValue: raw)
            case ("target", .target(let word)): input.item = try workspace.quadrantItem(for: word)
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return try invoke(input, command: command)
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
    var quadrantAvailable: Bool { tasks.recurrence.isAvailable && tasks.definitions.isAvailable }
    var quadrantSource: CorePlanBrowseSource { planBrowseSource(tasks.quadrant) }

    func installQuadrant() {
        if quadrantAvailable { registry.register(CoreQuadrantOperation.allCases.map { CoreQuadrantAction($0, workspace: self) }) }
        else { for operation in CoreQuadrantOperation.allCases { registry.unregister(.init(operation.id)) } }
    }

    @discardableResult func invokeQuadrant(_ operation: CoreQuadrantOperation, input: CoreQuadrantInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreQuadrantAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.quadrant.invalid"); return false }
    }

    func quadrantItem(for word: CommandWord) throws -> TaskRecurrencePlanItem {
        let lane = tasks.quadrant
        if let item = try lane.taskCommandItem(word, library: library) { return item }
        guard lane.isCurrentPage, lane.isComplete,
              case .lookup(let lookup) = try CommandTargetResolver.classify(word, in: .init(library: library)) else {
            throw CoreTaskFailure.invalidInput
        }
        let matches = lane.rows.filter { row in
            switch lookup {
            case .name(let title): row.definition.title.utf8.elementsEqual(title.utf8)
            case .definition(let ref): row.reference.task == ref
            case .occurrence: false
            }
        }
        guard matches.count == 1, let item = matches.first else { throw CoreTaskFailure.invalidInput }
        return item
    }

    func performQuadrant(_ operation: CoreQuadrantOperation, input: CoreQuadrantInput,
                         command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let lane = tasks.quadrant
        let origin = command.map { CoreTaskDraftOrigin.command(source: $0.source, submission: $0) }
        switch operation {
        case .back:
            return try backToPlanBrowser(lane, id: input.returnID, command: command)
        case .clearSelection:
            guard lane.isCurrentPage else { throw CoreTaskFailure.invalidInput }
            lane.clearOccurrence()
        case .select, .open, .complete, .move:
            guard lane.isCurrentPage, let item = input.item ?? lane.occurrence.flatMap(lane.item),
                  lane.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
            switch operation {
            case .select:
                _ = try tasks.captureTaskListSelection(item, source: quadrantSource)
                lane.selectOccurrence(item.reference)
            case .open: try openPlanItem(item, from: lane, command: command)
            case .complete:
                var target = item.executionInput
                target.filterSelection = try tasks.captureTaskListSelection(item, source: quadrantSource)
                target.origin = origin
                guard tasks.invoke(.complete, input: target) else { throw CoreTaskFailure.reportedFailure }
                return feedbackForTask()
            case .move:
                try moveQuadrantItem(item, priority: input.priority, origin: origin)
                return feedbackForTask()
            default: break
            }
        default:
            try showQuadrant(operation, lane: lane, input: input, command: command)
            return .init(success: true, messageKey: "core.calendar.ready")
        }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.calendar.ready")
    }

    private func showQuadrant(_ operation: CoreQuadrantOperation, lane: CorePlanBrowseSession, input: CoreQuadrantInput,
                              command: CoreCommandSubmission?) throws {
        let context = try lane.initial(locale: Locale(identifier: searchLocaleIdentifier))
        let day: CivilDate
        switch operation {
        case .day:
            guard let requested = input.day else { throw CoreTaskFailure.invalidInput }; day = requested
        case .previous, .next: day = try CivilCalendarGrid.shift(context.day, by: operation == .previous ? -1 : 1)
        case .today: day = try lane.today(in: context.zone)
        default: day = context.day
        }
        if !lane.isCurrentPage {
            dismissPreview(); search?.dismissResultsForNavigation()
            navigation.selectedTab = .quadrant
        }
        try lane.read(context.changing(day: day, zone: input.zone), in: self, reload: operation == .refresh,
            extending: operation == .more, command: command)
    }

    func moveQuadrantItem(_ item: TaskRecurrencePlanItem, priority: TaskPriority?, origin: CoreTaskDraftOrigin?) throws {
        let lane = tasks.quadrant
        guard let priority, lane.item(item.reference) == item else { throw CoreCalendarPresentationError.staleSource }
        let source = quadrantSource
        let prepared = Result {
            var input = try quadrantPriorityInput(item, priority: priority, origin: origin)
            input.filterSelection = try tasks.captureTaskListSelection(item, source: source)
            return input
        }
        guard tasks.acceptsPlanItem(item, source: source),
              origin?.commandSubmission.map(tasks.commandBuffer.matches) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        guard tasks.invoke(.priority, input: try prepared.get()) else { throw CoreTaskFailure.reportedFailure }
    }

    private func quadrantPriorityInput(_ item: TaskRecurrencePlanItem, priority: TaskPriority, origin: CoreTaskDraftOrigin?) throws
        -> CoreTaskActionInput {
        var input = CoreTaskActionInput(fields: ["priority": priority.rawValue], origin: origin)
        switch item {
        case .recorded(let original) where original.definition.kind == .oneTime:
            let actual = try tasks.readTarget(.occurrence(item.reference))
            guard actual == original else { throw TaskPlanDayQueryError.staleCursor }
            input.target = item.reference; input.snapshot = original
        case .recorded(let original):
            let actual = try tasks.definitions.read(.definition(item.reference.task), library: library)
            guard actual == original.sharedDefinitionContent, try tasks.readTarget(.occurrence(item.reference)) == original else {
                throw TaskPlanDayQueryError.staleCursor
            }
            input.definitionContent = actual
        case .derived(let definition, let selection):
            let actual = try tasks.definitions.read(.definition(item.reference.task), library: library)
            guard actual.definition == definition else { throw TaskPlanDayQueryError.staleCursor }
            try tasks.recurrence.check(selection)
            input.definitionContent = actual
            input.recurrenceTarget = selection
        }
        return input
    }

    private func feedbackForTask() -> CoreCommandResult {
        .init(success: true, messageKey: tasks.messageKey, messageArguments: tasks.messageArguments)
    }
}

extension TaskRecurrencePlanItem {
    var definition: TaskDefinition {
        switch self {
        case .recorded(let snapshot): snapshot.definition
        case .derived(let definition, _): definition
        }
    }

    var executionInput: CoreTaskActionInput {
        switch self {
        case .recorded(let snapshot): .init(target: reference, snapshot: snapshot)
        case .derived(_, let selection): .init(target: reference, recurrenceTarget: selection)
        }
    }

    var quadrantSlot: QuadrantSlot {
        .of(important: definition.priority.isImportant, urgent: definition.priority.isUrgent)
    }
}

extension QuadrantSlot {
    var priority: TaskPriority { .init(isImportant: isImportant, isUrgent: isUrgent) }
}
