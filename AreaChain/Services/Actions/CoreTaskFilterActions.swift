import ApplicationCore
import CoreContracts
import Domain
import Foundation

@MainActor final class CoreTaskFilterAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    static let identity = ActionID("task.filter")

    var registration: CommandRegistration {
        .init(contract: .init(id: Self.identity.rawValue, version: 1),
            syntax: .init(paths: [["task", "filter"], ["事项", "筛选"]], parameters: [
                .init(key: "tag", type: .target),
                .init(key: "tags", type: .choice(["all", "untagged"])),
                .init(key: "priority", type: .choice(TaskListFilter.Priority.allCases.map(\.rawValue))),
                .init(key: "reminders", type: .choice(TaskListFilter.Reminders.allCases.map(\.rawValue))),
                .init(key: "more-tags", type: .boolean)
            ], input: .none, output: .none))
    }

    init(workspace: CoreWorkspaceSession) {
        self.workspace = workspace
        super.init(id: Self.identity, englishTitle: "Filter Tasks", chineseTitle: "筛选事项",
            commandNames: ["task filter", "事项 筛选"], category: .task, recordsUndo: false)
    }

    func invoke(_ filter: TaskListFilter, source: CorePlanBrowseSource,
                command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace else { throw CoreCalendarPresentationError.staleSource }
        try requireCurrent(workspace, source: source, command: command)
        var tagName: String?
        if case .direct(let object) = filter.tags {
            let read = Result { try workspace.tags?.port.readTag(.reference(object)) }
            try requireCurrent(workspace, source: source, command: command)
            guard let tag = try read.get(),
                  !tag.isRecycled, tag.reference.object == object, object.library == workspace.library else {
                throw ContentSearchError.unavailableTag
            }
            tagName = tag.name
        }
        try workspace.applyTaskFilter(filter, tagName: tagName, to: source.lane)
        if let command { workspace.tasks.commandBuffer.acknowledge(command) }
        return .init(success: true, messageKey: "core.tasks.ready")
    }

    private func requireCurrent(_ workspace: CoreWorkspaceSession, source: CorePlanBrowseSource,
                                command: CoreCommandSubmission?) throws {
        guard workspace.registry.action(for: id) === self, workspace.taskFilterSource == source,
              command.map(workspace.tasks.commandBuffer.matches) != false else { throw CoreCalendarPresentationError.staleSource }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let origin = workspace.taskFilterSource, step.registration == registration,
              step.parameters["tag"] == nil || step.parameters["tags"] == nil else { throw CoreTaskFailure.invalidInput }
        let submitted = workspace.tasks.commandBuffer.capture(source)
        if step.parameters["more-tags"] == [.boolean(true)], step.parameters.count == 1 {
            try moreTags(origin)
            try requireCurrent(workspace, source: origin, command: submitted)
            workspace.tasks.commandBuffer.acknowledge(submitted)
            return .init(success: true, messageKey: "core.tasks.ready")
        }
        var filter = step.parameters.isEmpty ? TaskListFilter() : workspace.tasks.taskFilters.value(for: origin.lane)
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch (key, values[0]) {
            case ("tag", .target(let word)):
                let read = Result { try tagReference(word, workspace: workspace) }
                try requireCurrent(workspace, source: origin, command: submitted)
                filter.tags = .direct(try read.get())
            case ("tags", .choice(let raw)): filter.tags = raw == "untagged" ? .untagged : .any
            case ("priority", .choice(let raw)): filter.priority = TaskListFilter.Priority(rawValue: raw) ?? .all
            case ("reminders", .choice(let raw)): filter.reminders = TaskListFilter.Reminders(rawValue: raw) ?? .all
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return try invoke(filter, source: origin, command: submitted)
    }

    func moreTags(_ source: CorePlanBrowseSource, cursor: TagCursor? = nil) throws {
        guard let workspace, workspace.taskFilterSource == source, let tags = workspace.tags,
              let next = tags.nextActiveTag, cursor == nil || cursor == next else { throw CoreCalendarPresentationError.staleSource }
        try tags.loadActiveCatalog(after: next)
    }

    private func tagReference(_ word: CommandWord, workspace: CoreWorkspaceSession) throws -> ObjectRef {
        switch try CommandTargetResolver.classify(word, in: .init(library: workspace.library)) {
        case .lookup(.definition(let object)): return object
        case .lookup(.name(let name)):
            guard let tag = try workspace.tags?.port.readTag(.name(name)), !tag.isRecycled else { throw ContentSearchError.unavailableTag }
            return tag.reference.object
        default: throw ContentSearchError.unavailableTag
        }
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else { throw CoreTaskFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreTaskFilterAction(workspace: CoreWorkspaceSession) -> CoreTaskFilterAction { .init(workspace: workspace) }
}

extension CoreWorkspaceSession {
    func installTaskFilter() {
        if tasks.taskFiltersAvailable { registry.register([StandardActionCatalog.coreTaskFilterAction(workspace: self)]) }
        else { registry.unregister(CoreTaskFilterAction.identity) }
    }

    var taskFilterSource: CorePlanBrowseSource? {
        let tab = navigation.selectedTab
        guard tasks.taskFiltersAvailable, tasks.documentEditingAvailable, showsPlanLocation(.tab(tab)) else { return nil }
        if tab == .calendar { return tasks.recurrence.isAvailable ? calendarSource : nil }
        if tab == .quadrant {
            return quadrantAvailable && tasks.port is any TaskDefinitionFilteredPriorityPort ? quadrantSource : nil
        }
        if tab == .gantt { return ganttAvailable ? ganttSource : nil }
        guard tab == .today && todayAvailable || tab == .pending && attentionAvailable ||
              tab == .allItems && !tasks.recycling.showingRecycled else { return nil }
        return planBrowseSource(.tab(tab), generation: tasks.taskFilters.generation)
    }

    @discardableResult func invokeTaskFilter(_ filter: TaskListFilter, source: CorePlanBrowseSource) -> Bool {
        guard let action = registry.action(for: CoreTaskFilterAction.identity) as? CoreTaskFilterAction else { return false }
        do { return try action.invoke(filter, source: source).success }
        catch CoreCalendarPresentationError.staleSource { return false }
        catch { tasks.reportFeedback("core.task.filter.unavailable"); return false }
    }

    func moreTaskFilterTags(_ source: CorePlanBrowseSource, cursor: TagCursor) {
        guard let action = registry.action(for: CoreTaskFilterAction.identity) as? CoreTaskFilterAction else { return }
        do { try action.moreTags(source, cursor: cursor) }
        catch CoreCalendarPresentationError.staleSource { return }
        catch { tasks.reportFeedback("core.task.filter.unavailable") }
    }

    func applyTaskFilter(_ filter: TaskListFilter, tagName: String?, to tab: WorkspaceTab) throws {
        tasks.taskFilters.update(filter, tagName: tagName, for: tab)
        switch tab {
        case .today:
            tasks.today.invalidate()
            tasks.todayPreviews.invalidate()
            observeToday(force: true)
            observeTodayPreviews(force: true)
        case .pending:
            tasks.attention.invalidate()
            observeAttention(force: true)
        case .gantt:
            _ = try performGantt(.refresh, input: .init(), command: nil)
        case .calendar, .quadrant:
            let lane = tab == .calendar ? tasks.calendar : tasks.quadrant
            let context = try lane.initial(locale: Locale(identifier: searchLocaleIdentifier))
            if tab == .quadrant { tasks.quadrantDrag = nil }
            try lane.read(context, in: self, reload: true, confirmedRefresh: true)
        case .allItems:
            try tasks.refresh()
        default: throw CoreTaskFailure.invalidInput
        }
    }
}
