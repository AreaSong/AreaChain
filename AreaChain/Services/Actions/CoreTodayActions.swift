import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTodayOperation: String, CaseIterable {
    case show, refresh, more, select, clearSelection = "clear-selection", complete, open, back

    private var chinese: String {
        switch self {
        case .show: "打开"
        case .refresh: "刷新"
        case .more: "更多"
        case .select: "选择执行"
        case .clearSelection: "清除选择"
        case .complete: "完成执行"
        case .open: "打开执行"
        case .back: "返回今日"
        }
    }

    var id: String { "today." + rawValue }

    var registration: CommandRegistration {
        let takesTarget = self == .select || self == .complete || self == .open
        return .init(contract: .init(id: id, version: 1),
            syntax: .init(paths: [["today", rawValue], ["今日", chinese]],
                parameters: takesTarget ? [.init(key: "target", type: .target, positional: true)] : [],
                input: .none, output: .none))
    }
}

struct CoreTodayInput {
    var item: TaskRecurrencePlanItem?
    var source: CorePlanBrowseSource?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
    var cursor: TaskPlanRangeCursor?
}

@MainActor final class CoreTodayAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreTodayOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreTodayOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        let paths = operation.registration.syntax.paths
        super.init(id: .init(operation.id), englishTitle: paths[0][1], chineseTitle: paths[1][1],
            commandNames: paths.map { $0.joined(separator: " ") }, category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreTodayInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.todayAvailable, workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self, command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        let lane = workspace.tasks.today
        guard input.returnInput.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        if operation == .back, workspace.todayReturnHasExpired(input.returnID) { throw CoreTaskFailure.invalidInput }
        guard input.returnID.map({ $0 == workspace.currentTodayReturn?.id }) != false,
              input.cursor.map({ $0 == lane.range?.next }) != false,
              input.source.map({ accepts($0, in: workspace) }) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        return try workspace.performToday(operation, input: input, command: command)
    }

    private func accepts(_ source: CorePlanBrowseSource, in workspace: CoreWorkspaceSession) -> Bool {
        let lane = workspace.tasks.today
        guard source == workspace.todaySource, lane.isCurrentPage else { return false }
        // 刷新只用实时日期重新读取，因此还可以从失效日期的当前界面发起。
        return operation == .refresh || lane.hasCurrentDate(lane.context)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        let command = workspace.tasks.commandBuffer.capture(source)
        var input = CoreTodayInput()
        if let values = step.parameters["target"] {
            guard values.count == 1, case .target(let word) = values[0],
                  let item = try workspace.tasks.today.taskCommandItem(word, library: workspace.library) else {
                throw CoreTaskFailure.invalidInput
            }
            input.item = item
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
    var todayAvailable: Bool { tasks.recurrence.isAvailable && tasks.definitions.isAvailable }
    var todaySource: CorePlanBrowseSource { planBrowseSource(tasks.today) }

    func installToday() {
        if todayAvailable { registry.register(CoreTodayOperation.allCases.map { CoreTodayAction($0, workspace: self) }) }
        else { for operation in CoreTodayOperation.allCases { registry.unregister(.init(operation.id)) } }
        installTodayPreviews()
    }

    @discardableResult func invokeToday(_ operation: CoreTodayOperation, input: CoreTodayInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreTodayAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.today.invalid"); return false }
    }

    func observeToday(force: Bool = false) {
        let lane = tasks.today
        guard todayAvailable, tasks.documentEditingAvailable, lane.isCurrentPage else { return }
        do {
            let context = try lane.currentDay()
            if context == lane.context, lane.hasCurrentRead { return }
            if !force, lane.context == context, lane.range != nil || lane.messageKey != nil { return }
            try lane.read(context, in: self, reload: force, confirmedRefresh: true)
        } catch {
            tasks.reportFeedback("core.today.invalid")
        }
    }

    func performToday(_ operation: CoreTodayOperation, input: CoreTodayInput,
                      command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let lane = tasks.today
        switch operation {
        case .show, .refresh, .more:
            try showToday(operation, command: command)
            if operation == .refresh { observeTodayPreviews(force: true) }
            return .init(success: true, messageKey: "core.today.ready")
        case .back:
            return try backToPlanBrowser(lane, id: input.returnID, command: command)
        case .clearSelection:
            guard lane.isCurrentPage, lane.hasCurrentDate(lane.context) else { throw CoreTaskFailure.invalidInput }
            lane.clearOccurrence()
        case .select, .complete, .open:
            guard let item = input.item ?? lane.occurrence.flatMap(lane.item),
                  lane.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
            let filterSelection = try tasks.captureTaskListSelection(item.reference, from: lane.location)
            if operation == .select { lane.selectOccurrence(item.reference); tasks.todayPreviews.focused = nil }
            if operation == .open { try openPlanItem(item, from: lane, command: command) }
            if operation == .complete {
                var target = item.executionInput
                target.filterSelection = filterSelection
                target.origin = command.map { .command(source: $0.source, submission: $0) }
                guard tasks.invoke(.complete, input: target) else { throw CoreTaskFailure.reportedFailure }
                return .init(success: true, messageKey: tasks.messageKey, messageArguments: tasks.messageArguments)
            }
        }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.today.ready")
    }

    private func showToday(_ operation: CoreTodayOperation, command: CoreCommandSubmission?) throws {
        let lane = tasks.today, context = try lane.currentDay()
        if operation == .more {
            guard lane.isCurrentPage, lane.hasCurrentDate(lane.context) else { throw CoreTaskFailure.invalidInput }
        } else if !lane.isCurrentPage {
            dismissPreview(); search?.dismissResultsForNavigation()
            navigation.selectedTab = .today
        }
        try lane.read(context, in: self, reload: operation != .more, extending: operation == .more,
            preservingSelection: lane.hasCurrentDate(lane.context), command: command,
            confirmedRefresh: operation == .refresh && command == nil)
    }
}
