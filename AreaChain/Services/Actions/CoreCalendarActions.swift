import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreCalendarOperation: String, CaseIterable {
    case day, mode, previous, next, today, more, refresh, list, focusDates = "focus-dates"
    case dayStep = "day-step", rowStep = "row-step", select, open, back

    var chinese: String {
        switch self {
        case .day: "选日"
        case .mode: "视图"
        case .previous: "上一段"
        case .next: "下一段"
        case .today: "今天"
        case .more: "更多"
        case .refresh: "刷新"
        case .list: "进入清单"
        case .focusDates: "返回日期"
        case .dayStep: "移动选日"
        case .rowStep: "移动事项焦点"
        case .select: "选择执行"
        case .open: "打开执行"
        case .back: "返回日历"
        }
    }

    var id: String { "calendar." + rawValue }
    var registration: CommandRegistration {
        let parameters: [CommandParameter] = switch self {
        case .day: [.init(key: "date", type: .text, required: true, positional: true), .init(key: "zone", type: .text)]
        case .mode: [.init(key: "span", type: .choice(["month", "week"]), required: true, positional: true)]
        case .dayStep: [.init(key: "step", type: .choice(["left", "right", "up", "down"]), required: true, positional: true)]
        case .rowStep: [.init(key: "step", type: .choice(["up", "down"]), required: true, positional: true)]
        case .select, .open: [.init(key: "target", type: .target, positional: true)]
        default: []
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["calendar", rawValue], ["日历", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CorePlanBrowseSource: Equatable {
    let location: CorePlanReadLocation
    var lane: WorkspaceTab { location.tab }
    let range: UUID
    let tab: UUID
    let port: UUID
    let input: CoreCommandSubmission

    func hasSamePresentation(as other: Self) -> Bool {
        location == other.location && range == other.range && tab == other.tab && port == other.port
    }
}

struct CoreCalendarInput {
    var day: CivilDate?
    var zone: PlanningTimeZone?
    var span: CalendarSpan?
    var offset = 0
    var item: TaskRecurrencePlanItem?
    var source: CorePlanBrowseSource?
    var returnID: UUID?
    var returnInput: CoreCommandSubmission?
}

enum CoreCalendarPresentationError: Error { case staleSource }

@MainActor final class CoreCalendarAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    let operation: CoreCalendarOperation
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreCalendarOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .task, recordsUndo: false)
    }

    func invoke(_ input: CoreCalendarInput, command: CoreCommandSubmission? = nil) throws -> CoreCommandResult {
        guard let workspace, workspace.tasks.calendar.workspace === workspace, workspace.tasks.documentEditingAvailable,
              workspace.tasks.recurrence.isAvailable,
              workspace.registry.action(for: id) === self,
              command.map(workspace.tasks.commandBuffer.matches) != false else {
            throw CoreTaskFailure.invalidInput
        }
        guard input.returnInput.map(workspace.tasks.commandBuffer.matches) != false,
              input.returnID.map({ $0 == workspace.currentCalendarReturn?.id }) != false,
              input.source.map({ $0 == workspace.calendarSource && workspace.tasks.calendar.isCurrentPage }) != false else {
            throw CoreCalendarPresentationError.staleSource
        }
        return try workspace.performCalendar(operation, input: input, command: command)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, step.registration == registration else { throw CoreTaskFailure.invalidInput }
        let command = workspace.tasks.commandBuffer.capture(source)
        var input = CoreCalendarInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch (key, values[0]) {
            case ("date", .text(let raw)): input.day = try CoreRecordDates.explicitDay(raw, validation: .storedCivilDate)
            case ("zone", .text(let raw)): input.zone = try PlanningTimeZone(raw)
            case ("span", .choice(let raw)): input.span = CalendarSpan(rawValue: raw)
            case ("step", .choice(let raw)):
                input.offset = ["left": -1, "right": 1, "up": operation == .dayStep ? -7 : -1, "down": operation == .dayStep ? 7 : 1][raw] ?? 0
            case ("target", .target(let word)): input.item = try workspace.calendarCommandItem(word)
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
    func installCalendar() {
        tasks.calendar.workspace = self
        tasks.quadrant.workspace = self
        tasks.today.workspace = self
        tasks.gantt.workspace = self
        tasks.attention.workspace = self
        tasks.todayPreviews.attach(to: self)
        let port = tasks.documentPortGeneration
        tasks.onConfirmedContentChange = { [weak self] in
            guard let self, self.tasks.documentEditingAvailable, self.tasks.documentPortGeneration == port else { return }
            self.refreshPlanBrowsersAfterChange()
            self.dashboardSourceChanged()
            self.smartCollectionSourceChanged()
        }
        if tasks.recurrence.isAvailable { registry.register(CoreCalendarOperation.allCases.map { CoreCalendarAction($0, workspace: self) }) }
        installQuadrant()
        installToday()
        installGantt()
        installAttention()
        installTaskFilter()
        installTaskCatalog()
    }

    var calendarSource: CorePlanBrowseSource { planBrowseSource(tasks.calendar) }

    func planBrowseSource(_ lane: CorePlanBrowseSession) -> CorePlanBrowseSource {
        planBrowseSource(lane.location, generation: lane.generation)
    }

    func planBrowseSource(_ location: CorePlanReadLocation, generation: UUID) -> CorePlanBrowseSource {
        let buffer = tasks.commandBuffer
        return .init(location: location, range: generation, tab: navigation.tabGeneration, port: tasks.documentPortGeneration,
            input: buffer.capture(buffer.text))
    }

    @discardableResult func invokeCalendar(_ operation: CoreCalendarOperation, input: CoreCalendarInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreCalendarAction else { return false }
        do { return try action.invoke(input).success }
        catch CoreCalendarPresentationError.staleSource, CoreTaskFailure.reportedFailure { return false }
        catch { tasks.reportFeedback("core.calendar.invalid"); return false }
    }

    func performCalendar(_ operation: CoreCalendarOperation, input: CoreCalendarInput,
                         command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let calendar = tasks.calendar
        if operation == .back { return try backToPlanBrowser(calendar, id: input.returnID, command: command) }
        let locale = Locale(identifier: searchLocaleIdentifier)
        let initial = try calendar.initial(locale: locale)
        switch operation {
        case .select, .open, .list, .focusDates, .rowStep:
            guard calendar.isCurrentPage else { throw CoreTaskFailure.invalidInput }
            if operation == .list { calendar.enterList() }
            else if operation == .focusDates { calendar.focusDates() }
            else if operation == .rowStep {
                guard input.offset == -1 || input.offset == 1 else { throw CoreTaskFailure.invalidInput }
                calendar.moveListFocus(input.offset)
            }
            else {
                guard let item = input.item ?? calendar.occurrence.flatMap(calendar.item), calendar.item(item.reference) == item else {
                    throw CoreTaskFailure.invalidInput
                }
                if operation == .open { try openPlanItem(item, from: calendar, command: command) }
                else {
                    _ = try tasks.captureTaskListSelection(item, source: calendarSource)
                    calendar.selectOccurrence(item.reference)
                }
            }
            if let command { tasks.commandBuffer.acknowledge(command) }
        default:
            let requested = try calendarContext(operation, input: input, initial: initial)
            if operation != .more, operation != .refresh { calendar.focusDates() }
            if !calendar.isCurrentPage {
                dismissPreview(); search?.dismissResultsForNavigation()
                navigation.selectedTab = .calendar
            }
            try calendar.read(requested, in: self, reload: operation == .refresh, extending: operation == .more, command: command)
        }
        return .init(success: true, messageKey: "core.calendar.ready")
    }

    private func calendarContext(_ operation: CoreCalendarOperation, input: CoreCalendarInput, initial: CorePlanBrowseSession.Context) throws
    -> CorePlanBrowseSession.Context {
        switch operation {
        case .day:
            guard let day = input.day else { throw CoreTaskFailure.invalidInput }
            return initial.changing(day: day, zone: input.zone)
        case .mode:
            guard let span = input.span else { throw CoreTaskFailure.invalidInput }
            return initial.changing(span: span)
        case .previous, .next:
            let offset = operation == .next ? 1 : -1
            let day = try initial.span == .month ? CivilCalendarGrid.shiftMonth(initial.day, by: offset) :
                CivilCalendarGrid.shift(initial.day, by: offset * 7)
            return initial.changing(day: day)
        case .today: return try initial.changing(day: tasks.calendar.today(in: initial.zone))
        case .dayStep:
            guard [-7, -1, 1, 7].contains(input.offset) else { throw CoreTaskFailure.invalidInput }
            return try initial.changing(day: CivilCalendarGrid.shift(initial.day, by: input.offset))
        default: return initial
        }
    }
}
