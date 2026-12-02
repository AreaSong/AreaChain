import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTodayPreviewOperation: String, CaseIterable {
    case show, collapse, refresh, more, select, clearSelection = "clear-selection", open, complete, back

    private var chinese: String {
        switch self {
        case .show: "展开"
        case .collapse: "收起"
        case .refresh: "刷新"
        case .more: "更多"
        case .select: "选择执行"
        case .clearSelection: "清除选择"
        case .open: "打开执行"
        case .complete: "完成执行"
        case .back: "返回"
        }
    }

    func registration(for kind: CoreTodayPreviewKind) -> CommandRegistration {
        let hasTarget = self == .select || self == .open || self == .complete
        let group = kind == .yesterday ? "昨天" : "即将"
        return .init(contract: .init(id: "today." + kind.rawValue + "." + rawValue, version: 1),
            syntax: .init(paths: [["today", kind.rawValue, rawValue], ["今日", group, chinese]],
                parameters: hasTarget ? [.init(key: "target", type: .target, positional: true)] : [], input: .none, output: .none))
    }
}

enum CoreTodayPreviewCursor: Equatable {
    case yesterday(TaskPlanRangeCursor)
    case upcoming(TaskAttentionCursor)
}

struct CoreTodayPreviewInput {
    var item: TaskRecurrencePlanItem?
    var source: CorePlanBrowseSource?
    var cursor: CoreTodayPreviewCursor?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
}

@MainActor final class CoreTodayPreviewAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let kind: CoreTodayPreviewKind
    let operation: CoreTodayPreviewOperation
    var registration: CommandRegistration { operation.registration(for: kind) }

    init(kind: CoreTodayPreviewKind, operation: CoreTodayPreviewOperation, workspace: CoreWorkspaceSession) {
        self.kind = kind; self.operation = operation; self.workspace = workspace
        let registration = operation.registration(for: kind), paths = registration.syntax.paths
        super.init(id: .init(registration.contract.id), englishTitle: paths[0].dropFirst().joined(separator: " "),
            chineseTitle: paths[1].dropFirst().joined(), commandNames: paths.map { $0.joined(separator: " ") },
            category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreTodayPreviewInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.todayPreviewAvailable(kind), workspace.tasks.documentEditingAvailable,
              workspace.registry.action(for: id) === self, command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        guard input.source.map({ $0 == workspace.todayPreviewSource(kind) && workspace.tasks.today.isCurrentPage }) != false,
              input.cursor.map({ $0 == workspace.tasks.todayPreviews.cursor(in: kind) }) != false,
              input.returnInput.map(workspace.tasks.commandBuffer.matches) != false else { throw CoreCalendarPresentationError.staleSource }
        return try workspace.performTodayPreview(kind, operation: operation, input: input, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        var input = CoreTodayPreviewInput()
        if let values = step.parameters["target"] {
            guard values.count == 1, case .target(let word) = values[0],
                  let item = try workspace.tasks.todayPreviews.commandItem(word, library: workspace.library, in: kind) else {
                throw CoreTaskFailure.invalidInput
            }
            input.item = item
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
    static func coreTodayPreviewActions(_ kind: CoreTodayPreviewKind, workspace: CoreWorkspaceSession) -> [CoreTodayPreviewAction] {
        CoreTodayPreviewOperation.allCases.map { CoreTodayPreviewAction(kind: kind, operation: $0, workspace: workspace) }
    }
}

extension CoreTodayPreviews {
    func cursor(in kind: CoreTodayPreviewKind) -> CoreTodayPreviewCursor? {
        switch kind {
        case .yesterday: yesterday.canExtend ? yesterday.range?.next.map(CoreTodayPreviewCursor.yesterday) : nil
        case .upcoming: upcoming.canExtend ? upcoming.next.map(CoreTodayPreviewCursor.upcoming) : nil
        }
    }

    func commandItem(_ word: CommandWord, library: LibraryID, in kind: CoreTodayPreviewKind) throws -> TaskRecurrencePlanItem? {
        switch kind {
        case .yesterday: try yesterday.taskCommandItem(word, library: library)
        case .upcoming: try upcoming.explicitItem(word, library: library)
        }
    }
}

extension CoreWorkspaceSession {
    var upcomingTodayAvailable: Bool { todayAvailable && tasks.port is any TaskAttentionPersistencePort }

    func todayPreviewAvailable(_ kind: CoreTodayPreviewKind) -> Bool {
        kind == .yesterday ? todayAvailable : upcomingTodayAvailable
    }

    func installTodayPreviews() {
        for kind in CoreTodayPreviewKind.allCases {
            if todayPreviewAvailable(kind) { registry.register(StandardActionCatalog.coreTodayPreviewActions(kind, workspace: self)) }
            else {
                for operation in CoreTodayPreviewOperation.allCases {
                    registry.unregister(.init(operation.registration(for: kind).contract.id))
                }
            }
        }
    }

    @discardableResult func invokeTodayPreview(_ kind: CoreTodayPreviewKind, _ operation: CoreTodayPreviewOperation,
                                                input: CoreTodayPreviewInput = .init()) -> Bool {
        let id = ActionID(operation.registration(for: kind).contract.id)
        guard let action = registry.action(for: id) as? CoreTodayPreviewAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.today.invalid"); return false }
    }

    func performTodayPreview(_ kind: CoreTodayPreviewKind, operation: CoreTodayPreviewOperation,
                             input: CoreTodayPreviewInput, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let previews = tasks.todayPreviews
        if operation == .show {
            try showTodayPreview(kind, command: command)
        } else if operation == .back {
            try backToTodayPreview(kind, id: input.returnID, command: command)
        } else {
            guard showsPlanLocation(.todayPreview(kind)) else { throw CoreTaskFailure.invalidInput }
            switch operation {
            case .collapse:
                previews.collapse(kind)
                if let command { tasks.commandBuffer.acknowledge(command) }
            case .refresh, .more:
                try readTodayPreview(kind, extending: operation == .more, command: command)
            case .clearSelection:
                previews.select(nil, in: kind)
                if let command { tasks.commandBuffer.acknowledge(command) }
            case .select, .open, .complete:
                return try applyTodayPreviewRow(kind, operation: operation, item: input.item, command: command)
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return .init(success: true, messageKey: "core.today.ready")
    }

    private func applyTodayPreviewRow(_ kind: CoreTodayPreviewKind, operation: CoreTodayPreviewOperation,
                                      item: TaskRecurrencePlanItem?, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let previews = tasks.todayPreviews
        guard let ref = item?.reference ?? previews.occurrence(in: kind),
              let current = previews.item(ref, in: kind), item.map({ $0 == current }) != false else { throw CoreTaskFailure.invalidInput }
        let filterSelection = try tasks.captureTaskListSelection(ref, from: .todayPreview(kind))
        if operation == .complete {
            var target = current.executionInput
            target.filterSelection = filterSelection
            target.origin = command.map { .command(source: $0.source, submission: $0) }
            guard tasks.invoke(.complete, input: target) else { throw CoreTaskFailure.reportedFailure }
            return .init(success: true, messageKey: tasks.messageKey, messageArguments: tasks.messageArguments)
        }
        if operation == .select { previews.select(ref, in: kind) }
        else if kind == .yesterday { try openPlanItem(current, from: previews.yesterday, command: command) }
        else { try openAttentionItem(current, command: command, in: previews.upcoming) }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.today.ready")
    }

    private func showTodayPreview(_ kind: CoreTodayPreviewKind, command: CoreCommandSubmission?) throws {
        switch kind {
        case .yesterday: _ = try tasks.today.previousDayContext()
        case .upcoming: _ = try tasks.todayPreviews.upcoming.makeQuery(.init(lane: .upcoming))
        }
        revealTodayForPreview()
        tasks.todayPreviews.expand(kind)
        observeToday()
        try readTodayPreview(kind, extending: false, command: command)
        observeTodayPreviews()
    }

    private func revealTodayForPreview() {
        if tasks.today.isCurrentPage { return }
        dismissPreview(); search?.dismissResultsForNavigation()
        navigation.selectedTab = .today
    }

    private func readTodayPreview(_ kind: CoreTodayPreviewKind, extending: Bool, command: CoreCommandSubmission?) throws {
        let previews = tasks.todayPreviews
        switch kind {
        case .yesterday:
            let lane = previews.yesterday
            try lane.read(tasks.today.previousDayContext(), in: self, reload: !extending, extending: extending,
                preservingSelection: lane.hasCurrentDate(lane.context), command: command)
        case .upcoming:
            try previews.upcoming.read(.init(lane: .upcoming), extending: extending, command: command)
        }
    }

    func todayPreviewReturnID(_ kind: CoreTodayPreviewKind) -> UUID? {
        let previews = tasks.todayPreviews
        guard previews.expanded.contains(kind) else { return nil }
        switch kind {
        case .yesterday: return currentPlanReturn(from: previews.yesterday)?.id
        case .upcoming: return currentAttentionReturn(for: previews.upcoming)?.id
        }
    }

    private func backToTodayPreview(_ kind: CoreTodayPreviewKind, id: UUID?, command: CoreCommandSubmission?) throws {
        let previews = tasks.todayPreviews
        guard let active = todayPreviewReturnID(kind), id == nil || active == id else { throw CoreTaskFailure.invalidInput }
        switch kind {
        case .yesterday:
            _ = try backToPlanBrowser(previews.yesterday, id: active, command: command)
        case .upcoming:
            let upcoming = previews.upcoming
            upcoming.returnedFrom = nil
            previews.focused = kind
            revealTodayForPreview()
            try upcoming.read(.init(lane: .upcoming), command: command)
        }
        observeToday()
        observeTodayPreviews()
    }
}
