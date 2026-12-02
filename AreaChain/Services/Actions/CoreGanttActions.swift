import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreGanttOperation: String, CaseIterable {
    case show, month, previous, next, current, refresh, more, select, clearSelection = "clear-selection", open, complete, back
    case sort

    var chinese: String {
        switch self {
        case .show: "打开"
        case .month: "选月"
        case .previous: "上月"
        case .next: "下月"
        case .current: "本月"
        case .refresh: "刷新"
        case .more: "更多"
        case .select: "选择执行"
        case .clearSelection: "清除选择"
        case .open: "打开执行"
        case .complete: "完成执行"
        case .back: "返回安排"
        case .sort: "排序"
        }
    }

    var id: String { "gantt." + rawValue }
    var registration: CommandRegistration {
        let parameters: [CommandParameter] = switch self {
        case .month: [.init(key: "date", type: .text, required: true, positional: true), .init(key: "zone", type: .text)]
        case .select, .open, .complete: [.init(key: "target", type: .target, positional: true)]
        case .sort:
            [.init(key: "order", type: .choice(TaskPlanRangeOrder.allCases.map(\.rawValue)), required: true, positional: true)]
        default: []
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["gantt", rawValue], ["安排", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreGanttInput {
    var day: CivilDate?
    var zone: PlanningTimeZone?
    var item: TaskRecurrencePlanItem?
    var source: CorePlanBrowseSource?
    var cursor: TaskPlanRangeCursor?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
    var order: TaskPlanRangeOrder?
}

@MainActor final class CoreGanttAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreGanttOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreGanttOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") },
            category: .planning, recordsUndo: false)
    }

    func invoke(_ input: CoreGanttInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.ganttAvailable, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self, command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        let lane = workspace.tasks.gantt
        guard input.source.map({ $0 == workspace.ganttSource && lane.isCurrentPage }) != false,
              input.cursor.map({ $0 == lane.range?.next }) != false,
              input.returnInput.map(workspace.tasks.commandBuffer.matches) != false else { throw CoreCalendarPresentationError.staleSource }
        return try workspace.performGantt(operation, input: input, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        var input = CoreGanttInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch (key, values[0]) {
            case ("date", .text(let raw)): input.day = try CoreRecordDates.explicitDay(raw, validation: .storedCivilDate)
            case ("zone", .text(let raw)): input.zone = try PlanningTimeZone(raw)
            case ("order", .choice(let raw)): input.order = TaskPlanRangeOrder(rawValue: raw)
            case ("target", .target(let word)):
                guard let item = try workspace.tasks.gantt.taskCommandItem(word, library: workspace.library) else {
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
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreGanttActions(workspace: CoreWorkspaceSession) -> [CoreGanttAction] {
        CoreGanttOperation.allCases.filter { $0 != .sort || workspace.ganttSortAvailable }.map { CoreGanttAction($0, workspace: workspace) }
    }
}

extension CoreWorkspaceSession {
    var ganttAvailable: Bool { tasks.recurrence.isAvailable && tasks.definitions.isAvailable }
    var supportsGanttPriority: Bool { tasks.port is any TaskOrderedPlanReadingPort }
    var ganttSortAvailable: Bool { supportsGanttPriority || tasks.gantt.order == .priority }
    var ganttSource: CorePlanBrowseSource { planBrowseSource(tasks.gantt) }

    func installGantt() {
        if ganttAvailable {
            registry.register(StandardActionCatalog.coreGanttActions(workspace: self))
            if !ganttSortAvailable { registry.unregister(.init(CoreGanttOperation.sort.id)) }
        } else {
            for operation in CoreGanttOperation.allCases { registry.unregister(.init(operation.id)) }
        }
    }

    @discardableResult func invokeGantt(_ operation: CoreGanttOperation, input: CoreGanttInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreGanttAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.gantt.invalid"); return false }
    }

    func performGantt(_ operation: CoreGanttOperation, input: CoreGanttInput,
                      command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let lane = tasks.gantt
        switch operation {
        case .back:
            return try backToPlanBrowser(lane, id: input.returnID, command: command)
        case .clearSelection:
            guard lane.isCurrentPage else { throw CoreTaskFailure.invalidInput }
            lane.clearOccurrence()
            if let command { tasks.commandBuffer.acknowledge(command) }
        case .select, .open, .complete:
            return try applyGanttRowAction(operation, input: input, command: command)
        case .sort:
            guard lane.isCurrentPage, let order = input.order, order == .stable || supportsGanttPriority else {
                throw CoreTaskFailure.invalidInput
            }
            let context = try lane.initial(locale: Locale(identifier: searchLocaleIdentifier), systemZone: lane.displayZone())
            try lane.read(context, in: self, reload: order != lane.order, command: command, order: order)
        default:
            try showGantt(operation, input: input, command: command)
        }
        return .init(success: true, messageKey: "core.gantt.ready")
    }

    private func applyGanttRowAction(_ operation: CoreGanttOperation, input: CoreGanttInput,
                                     command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let lane = tasks.gantt
        guard lane.isCurrentPage, let item = input.item ?? lane.occurrence.flatMap(lane.item), lane.item(item.reference) == item else {
            throw CoreTaskFailure.invalidInput
        }
        let source = ganttSource
        let qualification = Result { try tasks.captureTaskListSelection(item.reference, from: lane.location) }
        guard lane.isCurrentPage, ganttSource == source, lane.item(item.reference) == item,
              command.map(tasks.commandBuffer.matches) != false else { throw CoreCalendarPresentationError.staleSource }
        let filterSelection = try qualification.get()
        if operation == .complete {
            var target = item.executionInput
            target.filterSelection = filterSelection
            target.origin = command.map { .command(source: $0.source, submission: $0) }
            guard tasks.invoke(.complete, input: target) else { throw CoreTaskFailure.reportedFailure }
            return .init(success: true, messageKey: tasks.messageKey, messageArguments: tasks.messageArguments)
        }
        if operation == .open { try openPlanItem(item, from: lane, command: command) }
        else { lane.selectOccurrence(item.reference) }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.gantt.ready")
    }

    private func showGantt(_ operation: CoreGanttOperation, input: CoreGanttInput, command: CoreCommandSubmission?) throws {
        let lane = tasks.gantt
        let initial = try lane.initial(locale: Locale(identifier: searchLocaleIdentifier), systemZone: lane.displayZone())
        let day: CivilDate
        switch operation {
        case .month:
            guard let requested = input.day else { throw CoreTaskFailure.invalidInput }
            day = requested
        case .previous, .next:
            day = try CivilCalendarGrid.shiftMonth(initial.day, by: operation == .previous ? -1 : 1)
        case .current:
            day = try lane.today(in: initial.zone)
        default:
            day = initial.day
        }
        let first = try CivilDate(year: day.year, month: day.month, day: 1)
        let context = initial.changing(day: first, zone: input.zone)
        _ = try context.dates
        if operation == .more, !lane.isCurrentPage { throw CoreTaskFailure.invalidInput }
        if !lane.isCurrentPage {
            dismissPreview(); search?.dismissResultsForNavigation()
            navigation.selectedTab = .gantt
        }
        try lane.read(context, in: self, reload: operation == .refresh, extending: operation == .more, command: command)
    }
}
