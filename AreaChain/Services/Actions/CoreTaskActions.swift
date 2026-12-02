import ApplicationCore
import Domain
import Foundation

enum CoreTaskOperation: String, CaseIterable {
    case create = "task.create", edit = "task.edit", complete = "task.complete", reopen = "task.reopen"
    case start = "task.start", cancel = "task.cancel", skip = "task.skip"
    case list = "task.list"
    case refresh = "task.refresh", more = "task.more", reconnect = "task.reconnect", resolve = "task.resolve", retry = "task.retry"

    case open = "task.open", draftSave = "task.draft-save", draftDiscard = "task.draft-discard"
    case schedule = "task.schedule", reminders = "task.reminders"
    case priority = "task.priority"
    case parent = "task.parent", unparent = "task.unparent", childrenMore = "task.children-more"
    case repeatRule = "task.repeat-rule", pauseRepeat = "task.pause-repeat", resumeRepeat = "task.resume-repeat", endRepeat = "task.end-repeat"
    case fixRepeat = "task.fix-repeat"
    case recycle = "task.recycle", restore = "task.restore", inspectRecycled = "task.inspect-recycled"
    case recycledList = "task.recycled-list", recycledMore = "task.recycled-more"

    var requiresRecycling: Bool { [.recycle, .restore, .inspectRecycled, .recycledList, .recycledMore].contains(self) }

    var requiresParents: Bool { self == .parent || self == .unparent || self == .childrenMore }
    var controlsRecurrenceSeries: Bool { self == .repeatRule || self == .pauseRepeat || self == .resumeRepeat || self == .endRepeat }
    var requiresRecurrence: Bool { controlsRecurrenceSeries || self == .fixRepeat }

    var occurrenceCommand: OccurrenceCommand? {
        switch self {
        case .complete: .complete
        case .reopen: .reopen
        case .start: .start
        case .cancel: .cancel
        case .skip: .skip
        default: nil
        }
    }

    var names: [String] {
        switch self {
        case .create: ["create", "新建"]
        case .edit: ["edit", "编辑"]
        case .schedule: ["schedule", "改期"]
        case .reminders: ["reminders", "提醒安排"]
        case .priority: ["priority", "优先级"]
        case .parent: ["parent", "设父项"]
        case .unparent: ["unparent", "解除归属"]
        case .childrenMore: ["children-more", "更多子项"]
        case .complete: ["complete", "完成"]
        case .reopen: ["reopen", "重开"]
        case .start: ["start", "开始"]
        case .cancel: ["cancel", "取消本次"]
        case .skip: ["skip", "跳过本次"]
        case .list: ["list", "列表"]
        case .refresh: ["refresh", "刷新"]
        case .more: ["more", "更多"]
        case .reconnect: ["reconnect", "重新连接"]
        case .resolve: ["resolve", "核对结果"]
        case .retry: ["retry", "重试"]
        case .open: ["open", "打开"]
        case .draftSave: ["draft-save", "保存草稿"]
        case .draftDiscard: ["draft-discard", "放弃草稿"]
        case .repeatRule: ["repeat-rule", "修改重复规则"]
        case .pauseRepeat: ["pause-repeat", "暂停重复"]
        case .resumeRepeat: ["resume-repeat", "恢复重复"]
        case .endRepeat: ["end-repeat", "结束重复"]
        case .fixRepeat: ["fix-repeat", "固定本次执行"]
        case .recycle: ["recycle", "回收事项"]
        case .restore: ["restore", "还原事项"]
        case .inspectRecycled: ["inspect-recycled", "检查回收事项"]
        case .recycledList: ["recycled-list", "回收事项列表"]
        case .recycledMore: ["recycled-more", "更多回收事项"]
        }
    }

    var registration: CommandRegistration {
        if self == .complete { return PipelineCompletionContract.complete }
        var parameters: [CommandParameter] = []
        if self == .create { parameters.append(.init(key: "title", type: .text, required: true, positional: true)) }
        let targeted: [Self] = [.edit, .schedule, .reminders, .priority, .open, .draftSave, .draftDiscard, .parent, .unparent, .fixRepeat,
            .recycle, .restore, .inspectRecycled]
        if occurrenceCommand != nil || targeted.contains(self) {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if self == .parent { parameters.append(.init(key: "parent", type: .target, required: true)) }
        if self == .edit { parameters.append(.init(key: "title", type: .text, required: true)) }
        if self == .create || self == .edit { parameters.append(.init(key: "body", type: .text, required: false)) }
        if self == .create || self == .priority {
            parameters.append(.init(key: "priority", type: .choice(TaskPriority.allCases.map(\.rawValue)), required: self == .priority))
        }
        if self == .create || self == .schedule { parameters += CoreTaskTimingInput.parameters(allowsClear: self == .schedule) }
        if self == .create { parameters.append(.init(key: "remind-at", type: .text, multiple: true)) }
        if self == .create { parameters.append(.init(key: "allow-skip", type: .boolean)) }
        if self == .create { parameters += CoreTaskRecurrenceInput.ruleParameters }
        if controlsRecurrenceSeries {
            parameters += [.init(key: "series", type: .target, required: true, positional: true), .init(key: "from-slot", type: .text, required: true)]
        }
        if self == .repeatRule {
            parameters += CoreTaskRecurrenceInput.ruleParameters + [.init(key: "new-from", type: .text), .init(key: "new-from-zone", type: .text)]
        }
        if self == .reminders {
            parameters += [.init(key: "at", type: .text, multiple: true), .init(key: "clear", type: .boolean)]
        }
        if self == .draftDiscard { parameters.append(.init(key: "scope", type: .choice(["reminders"]))) }
        if self == .list { parameters += (["plan-day", "zone"] + CoreTaskRecurrenceInput.rangeKeys).map { .init(key: $0, type: .text) } }
        if self == .refresh || self == .more {
            parameters.append(.init(key: "scope", type: .choice(CoreTaskListScope.allCases.map(\.rawValue))))
        }
        return .init(contract: .init(id: rawValue, version: self == .create ? 5 : self == .list || self == .draftDiscard ? 2 : 1), syntax: .init(
            paths: [["task", names[0]], ["事项", names[1]]], parameters: parameters, input: .none, output: .none))
    }
}

/// 元数据与执行对象共用注册来源；该动作只持有显式临时事项会话，不取得生产访问资格。
@MainActor final class CoreTaskAction: BaseAction, CorePipelineAction {
    private weak var session: CoreTaskSession?
    let operation: CoreTaskOperation
    var registration: CommandRegistration { operation.registration }
    var supportsPipeline: Bool { operation == .complete }

    init(_ operation: CoreTaskOperation, session: CoreTaskSession) {
        self.operation = operation; self.session = session
        super.init(id: ActionID(operation.rawValue), titleKey: "core." + operation.rawValue,
            englishTitle: operation.names[0], chineseTitle: operation.names[1],
            commandNames: ["task " + operation.names[0], "事项 " + operation.names[1]], category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreTaskActionInput) throws {
        guard let session, session.registry.action(for: id) === self else { throw CoreTaskFailure.invalidInput }
        try session.execute(operation, input: input)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let session else { throw CoreTaskFailure.invalidInput }
        let submitted = session.commandBuffer.capture(source)
        if operation == .priority || operation == .reminders || operation.requiresRecycling {
            guard session.commandBuffer.matches(submitted), session.registry.action(for: id) === self,
                  step.registration == registration else { throw CoreTaskFailure.invalidInput }
        }
        let bound: CoreTaskActionInput
        do { bound = try session.input(for: step) }
        catch CoreTaskFailure.invalidReminders { return .init(success: false, messageKey: "core.task.reminders.invalid") }
        let recurrence = CoreTaskRecurrenceInput.ruleKeys.contains { bound.fields[$0] != nil }
        let range = CoreTaskRecurrenceInput.rangeKeys.contains { bound.fields[$0] != nil }
        if bound.recurrenceTarget != nil || bound.planBrowseOpening != nil || recurrence || range || operation.requiresRecurrence {
            guard session.commandBuffer.matches(submitted), session.registry.action(for: id) === self,
                  step.registration == registration else { throw CoreTaskFailure.invalidInput }
        }
        if bound.definitionContent != nil || bound.definitionDraft != nil {
            guard session.registry.action(for: id) === self, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        }
        if bound.reminderDiscard != nil, !session.commandBuffer.matches(submitted) { throw CoreTaskFailure.invalidInput }
        var input = bound
        input.origin = .command(source: source, submission: submitted)
        return .init(success: session.invoke(operation, input: input), messageKey: session.messageKey)
    }

    func performPipeline(_ step: BoundCommandStep, input: CorePipelineValue, context: CorePipelineContext) async throws -> CorePipelineValue {
        guard operation == .complete, let session, case .tasks(let query, let hits) = input,
              query.library == context.library, step.parameters["target"] == nil else { throw CorePipelineFailure.invalidPlan }
        guard let hit = hits.first else { throw CorePipelineFailure.noTask }
        guard hits.count == 1 else { throw CorePipelineFailure.multipleTasks }
        if let submit = context.durableWrite {
            guard !session.hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
            return .write(try await submit())
        }
        return .write(try session.completePipelineMatch(hit, context: context))
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard let session, case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else {
            throw CoreTaskFailure.invalidInput
        }
        let bound = try CommandBinder.bind(syntax, registrations: CoreTaskOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first,
              step.registration.contract.id == operation.rawValue else { throw CoreTaskFailure.invalidInput }
        let submitted = session.commandBuffer.capture(arguments.rawInput)
        if operation == .reminders || operation.requiresRecycling {
            guard session.commandBuffer.matches(submitted), session.registry.action(for: id) === self,
                  step.registration == registration else { throw CoreTaskFailure.invalidInput }
        }
        var input = try session.input(for: step)
        if input.reminderDiscard != nil, !session.commandBuffer.matches(submitted) { throw CoreTaskFailure.invalidInput }
        input.origin = .command(source: arguments.rawInput, submission: submitted)
        try invoke(input)
        return .init(message: L10n.string(String.LocalizationValue(session.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreTaskActions(session: CoreTaskSession) -> [BaseAction] {
        let ordinary: [BaseAction] = CoreTaskOperation.allCases.filter {
            (!$0.requiresParents || session.taskParents.isEnabled) && (!$0.requiresRecurrence || session.recurrence.isAvailable) &&
                (!$0.requiresRecycling || session.recycling.isAvailable)
        }
            .map { CoreTaskAction($0, session: session) }
        return session.port is any TaskGroupPersistencePort ? ordinary + [CoreTaskGroupAction(session: session)] : ordinary
    }
}
