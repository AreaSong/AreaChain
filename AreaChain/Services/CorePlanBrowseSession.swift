import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CorePlanBrowseSession {
    struct Context: Equatable {
        let day: CivilDate
        let zone: PlanningTimeZone
        let span: CalendarSpan
        let firstWeekday: Int
        var singleDay = false

        var dates: CivilDateInterval {
            get throws {
                if singleDay { return try .init(start: day, endExclusive: day.nextDay()) }
                return switch span {
                case .month: try CivilCalendarGrid.month(containing: day)
                case .week: try CivilCalendarGrid.week(containing: day, firstWeekday: firstWeekday)
                }
            }
        }

        func changing(day: CivilDate? = nil, zone: PlanningTimeZone? = nil, span: CalendarSpan? = nil) -> Self {
            .init(day: day ?? self.day, zone: zone ?? self.zone, span: span ?? self.span, firstWeekday: firstWeekday, singleDay: singleDay)
        }
    }

    let location: CorePlanReadLocation
    var tab: WorkspaceTab { location.tab }
    private(set) var context: Context?
    private(set) var today: CivilDate?
    private(set) var range: CoreTaskPlanRange?
    private(set) var order = TaskPlanRangeOrder.stable
    private(set) var ganttTimeline: CoreGanttTimeline?
    private(set) var generation = UUID()
    private(set) var occurrence: OccurrenceRef?
    private(set) var listFocused = false
    private(set) var messageKey: String?
    var returnedFrom: CorePlanBrowseReturn?
    @ObservationIgnored var clock: () -> Date = Date.init
    @ObservationIgnored var displayZone: () -> TimeZone = { .autoupdatingCurrent }
    @ObservationIgnored weak var workspace: CoreWorkspaceSession?
    var navigation: WorkspaceNavigation? { workspace?.navigation }
    private var reading = UUID()
    private var readingTab: UUID?
    @ObservationIgnored private var filterCancellation: ContentSearchCancellation?
    private var windows: [CivilDate: OccurrencePlanRange] = [:]
    private var windowScope: OccurrencePlanRange?

    init(tab: WorkspaceTab = .calendar) { location = .tab(tab) }
    init(location: CorePlanReadLocation) { self.location = location }

    var isCurrentPage: Bool { workspace?.showsPlanLocation(location) == true }
    var work: Task<Void, Never>? { workspace?.tasks.planReads.work(for: location) }
    var canExtend: Bool { range?.next != nil && hasCurrentDate(context) && !hasCurrentRead && messageKey == nil }
    var isComplete: Bool { range != nil && range?.next == nil && hasCurrentDate(context) && !hasCurrentRead && messageKey == nil }
    var hasCurrentRead: Bool {
        workspace?.tasks.planReads.contains(reading) == true && readingTab == navigation?.tabGeneration
    }

    fileprivate struct ReadIntent {
        let job: UUID
        let source: CorePlanBrowseSource
        let buffer: CoreCommandBuffer
        let submitted: CoreCommandSubmission
        let command: CoreCommandSubmission?
        let confirmedRefresh: Bool
        let port: any TaskRecurrencePersistencePort
        let library: LibraryID
        let query: OccurrencePlanRange
        let filter: TaskListFilter
        let order: TaskPlanRangeOrder
        let cancellation: ContentSearchCancellation
        let previous: CoreTaskPlanRange?
    }

    func initial(locale: Locale, systemZone: TimeZone = .autoupdatingCurrent) throws -> Context {
        if tab == .today { return try currentDay() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let zone = try context?.zone ?? PlanningTimeZone(systemZone.identifier)
        let day = try today(in: zone)
        return .init(day: context?.day ?? day, zone: zone, span: context?.span ?? .month, firstWeekday: calendar.firstWeekday,
            singleDay: tab == .quadrant)
    }

    func today(in zone: PlanningTimeZone) throws -> CivilDate {
        try civilDay(at: clock(), in: zone)
    }

    private func civilDay(at now: Date, in zone: PlanningTimeZone) throws -> CivilDate {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let date = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = date.year, let month = date.month, let day = date.day else { throw DomainValidation.invalidDate }
        return try .init(year: year, month: month, day: day)
    }

    func currentDay() throws -> Context {
        let zone = try PlanningTimeZone(displayZone().identifier)
        return try .init(day: today(in: zone), zone: zone, span: .week, firstWeekday: 1, singleDay: true)
    }

    func hasCurrentDate(_ value: Context?) -> Bool {
        guard tab == .today else { return true }
        if location.preview == .yesterday {
            guard let value, let actual = try? workspace?.tasks.today.previousDayContext() else { return false }
            return value == actual
        }
        guard let value, let actual = try? currentDay() else { return false }
        return value == actual
    }

    func previousDayContext() throws -> Context {
        let current = try currentDay()
        return try current.changing(day: current.day.previousDay())
    }

    func timeUntilNextDay() throws -> TimeInterval {
        let now = clock()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = displayZone()
        guard let day = calendar.dateInterval(of: .day, for: now), day.end > now else { throw DomainValidation.invalidDate }
        return day.end.timeIntervalSince(now)
    }

    func refreshToday() {
        if let context, let newDay = try? today(in: context.zone), today != newDay { today = newDay }
    }

    func dayRows() -> (scheduled: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem]) {
        guard let context, hasCurrentDate(context), let range, messageKey == nil, let day = windows[context.day] else {
            return ([], [])
        }
        let openOnly = tab == .quadrant || location.preview == .yesterday
        return (range.items.filter { day.contains($0.plan) && (!openOnly || Self.isOpen($0)) },
                range.unresolved.filter { day.includesUnresolved($0.plan) && (!openOnly || Self.isOpen($0)) })
    }

    var rows: [TaskRecurrencePlanItem] {
        let visible = tab == .gantt ? monthRows() : dayRows()
        return visible.scheduled + visible.unresolved
    }

    func monthRows() -> (scheduled: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem]) {
        guard let range, messageKey == nil else { return ([], []) }
        return (range.items, range.unresolved)
    }

    var todayScheduleCounts: [OccurrenceState: Int]? {
        guard tab == .today, isComplete else { return nil }
        return Dictionary(grouping: dayRows().scheduled, by: \.planBrowseState).mapValues(\.count)
    }

    func item(_ ref: OccurrenceRef) -> TaskRecurrencePlanItem? {
        guard isCurrentPage else { return nil }
        return rows.first { $0.reference == ref }
    }

    func openCounts() -> [String: Int] {
        guard isComplete, let range else { return [:] }
        return Dictionary(uniqueKeysWithValues: windows.map { day, window in
            (CoreRecordDates.key(day), range.items.filter { window.contains($0.plan) && Self.isOpen($0) }.count)
        })
    }

    func selectOccurrence(_ ref: OccurrenceRef, focusList: Bool = true) {
        guard item(ref) != nil else { return }
        if occurrence != ref { generation = UUID() }
        occurrence = ref; listFocused = focusList
    }

    func enterList() {
        guard let next = rows.first(where: Self.isOpen) ?? rows.first else { return }
        selectOccurrence(next.reference)
    }

    func focusDates() { listFocused = false }

    func clearOccurrence() {
        guard occurrence != nil else { return }
        occurrence = nil; listFocused = false; generation = UUID()
    }

    func moveListFocus(_ offset: Int) {
        let rows = self.rows
        guard let occurrence, let index = rows.firstIndex(where: { $0.reference == occurrence }),
              rows.indices.contains(index + offset) else { return }
        selectOccurrence(rows[index + offset].reference)
    }

    func invalidate() {
        filterCancellation?.cancel(); filterCancellation = nil
        workspace?.tasks.planReads.removePending(for: location); reading = UUID()
        range = nil; ganttTimeline = nil; generation = UUID(); messageKey = nil
    }

    func suspend(from tab: UUID) {
        if readingTab == tab { invalidate() }
    }

    func reportInvalidRange() {
        invalidate()
        messageKey = "core.calendar.readFailed"
    }

    func read(_ requested: Context, in workspace: CoreWorkspaceSession, reload: Bool,
              extending: Bool = false, preservingSelection: Bool = false, command: CoreCommandSubmission? = nil,
              confirmedRefresh: Bool = false, order requestedOrder: TaskPlanRangeOrder? = nil) throws {
        let tasks = workspace.tasks, nav = workspace.navigation
        guard navigation === nav, tasks.documentEditingAvailable, hasCurrentDate(requested), !confirmedRefresh || command == nil,
              let port = tasks.port as? any TaskRecurrencePersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        let query = try OccurrencePlanRange(dates: requested.dates, zone: requested.zone)
        let filter = tasks.taskFilters.value(for: tab)
        let order = requestedOrder ?? self.order
        guard order == .stable || (tab == .gantt && port is any TaskOrderedPlanReadingPort) else { throw TaskPersistenceError.unavailable }
        if windowScope != query {
            windows = try dayWindows(query)
            windowScope = query
        }
        let previous = extending ? range : nil
        if extending, !canExtend || previous?.query != query || previous?.filter != filter || previous?.order != order {
            throw TaskPlanDayQueryError.staleCursor
        }
        if !preservingSelection, context?.day != requested.day || context?.zone != requested.zone {
            occurrence = nil; listFocused = false
        }
        if context != requested { generation = UUID() }
        self.order = order
        context = requested; today = try today(in: requested.zone)
        if !reload, !extending, !hasCurrentRead, range?.query == query, range?.filter == filter, range?.order == order, messageKey == nil {
            if let command { tasks.commandBuffer.acknowledge(command) }
            return
        }
        if !extending { invalidate() }
        let job = UUID()
        let cancellation = ContentSearchCancellation()
        filterCancellation = cancellation
        let buffer = tasks.commandBuffer, submitted = command ?? buffer.capture(buffer.text)
        reading = job; readingTab = nav.tabGeneration; messageKey = nil
        let intent = ReadIntent(job: job, source: workspace.planBrowseSource(self), buffer: buffer, submitted: submitted,
            command: command, confirmedRefresh: confirmedRefresh, port: port, library: tasks.library, query: query,
            filter: filter, order: order, cancellation: cancellation, previous: previous)
        tasks.planReads.submit(intent, to: self)
    }

    fileprivate func publish(_ outcome: Result<CoreTaskPlanRange, Error>, for request: ReadIntent) {
        guard accepts(request) else { return }
        switch outcome {
        case .success(let page):
            range = page
            if tab == .gantt { ganttTimeline = .init(windows: windows, items: page.items) }
            if occurrence.flatMap(item) == nil, page.next == nil { occurrence = nil }
            if let command = request.command { request.buffer.acknowledge(command) }
        case .failure(TaskPlanDayQueryError.staleCursor), .failure(TaskPlanDayQueryError.cursorMismatch):
            messageKey = "core.task.list.refreshNeeded"
        case .failure(TaskRecurrenceValidation.invalidClock): messageKey = "core.calendar.unavailableTiming"
        case .failure(ContentSearchError.unavailableTag): messageKey = "core.task.filter.unavailable"
        case .failure: messageKey = "core.calendar.readFailed"
        }
    }

    fileprivate func accepts(_ request: ReadIntent) -> Bool {
        guard request.job == reading, request.order == order, let workspace, isCurrentPage, hasCurrentDate(context),
              request.filter == workspace.tasks.taskFilters.value(for: tab) else { return false }
        let current = workspace.planBrowseSource(self)
        if tab == .gantt || tab == .today {
            // 同一页、同一查询仍可发布。只有原提交代次可以确认命令。
            return workspace.tasks.documentEditingAvailable && request.source.tab == current.tab &&
                request.source.port == current.port && request.query == windowScope
        }
        guard workspace.tasks.documentEditingAvailable, request.source.hasSamePresentation(as: current) else { return false }
        // 确认写后的刷新只更新仍显示的日期范围，没有提交或清除后来输入的权限。
        return request.confirmedRefresh || (request.source == current && workspace.tasks.commandBuffer === request.buffer &&
            request.buffer.matches(request.submitted))
    }

    private func oneDay(_ day: CivilDate, zone: PlanningTimeZone) throws -> OccurrencePlanRange {
        try .init(dates: .init(start: day, endExclusive: day.nextDay()), zone: zone)
    }

    private func dayWindows(_ range: OccurrencePlanRange) throws -> [CivilDate: OccurrencePlanRange] {
        var day = range.dates.start, result: [CivilDate: OccurrencePlanRange] = [:]
        while day < range.dates.endExclusive {
            result[day] = try oneDay(day, zone: range.zone)
            day = try day.nextDay()
        }
        return result
    }

    static func isOpen(_ row: TaskRecurrencePlanItem) -> Bool {
        row.planBrowseState == .pending || row.planBrowseState == .inProgress
    }
}

extension TaskRecurrencePlanItem {
    var planBrowseState: OccurrenceState {
        if case .recorded(let snapshot) = self { return snapshot.occurrence.state }
        return .pending
    }
}

extension CoreTaskSession {
    func invalidatePlanBrowsers() {
        calendar.invalidate(); quadrant.invalidate(); today.invalidate(); gantt.invalidate()
        attention.invalidate(); todayPreviews.invalidate(); taskCatalog.invalidate(in: self); quadrantDrag = nil
    }

    var planCommandAttention: CoreTaskAttentionSession? {
        switch calendar.navigation?.selectedTab {
        case .pending: attention
        case .today where todayPreviews.focused == .upcoming: todayPreviews.upcoming
        default: nil
        }
    }

    func recurrenceSelection(_ reference: OccurrenceRef) -> TaskRecurrenceSelection? {
        if let attention = planCommandAttention {
            if case .derived(_, let selection) = attention.item(reference) { return selection }
            return nil
        }
        guard let lane = activePlanBrowse else { return recurrence.selection(reference) }
        if case .derived(_, let selection) = lane.item(reference) { return selection }
        return nil
    }

    func acceptsPlanItem(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> Bool {
        if source.lane == .pending {
            return attention.workspace?.attentionSource == source && attention.item(item.reference) == item
        }
        if let kind = source.location.preview {
            return today.workspace?.todayPreviewSource(kind) == source && todayPreviews.item(item.reference, in: kind) == item
        }
        if source.lane == .today {
            return today.workspace?.todaySource == source && today.item(item.reference) == item
        }
        guard let lane = activePlanBrowse else { return false }
        return lane.workspace?.planBrowseSource(lane) == source && lane.item(item.reference) == item
    }
}

extension CorePlanBrowseReadQueue {
    fileprivate func submit(_ intent: CorePlanBrowseSession.ReadIntent, to lane: CorePlanBrowseSession) {
        submit(location: lane.location, job: intent.job, accepts: { lane.accepts(intent) }) {
            let query = intent.query, library = intent.library, port = intent.port, previous = intent.previous
            let filter = intent.filter, order = intent.order, cancellation = intent.cancellation
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try CoreTaskPlanRangeRead.read(query, library: library, port: port, continuing: previous,
                        filter: filter, order: order, cancellation: cancellation)
                }
            }.value
            lane.publish(result, for: intent)
        }
    }

}

extension CorePlanBrowseSession {
    func taskCommandItem(_ word: CommandWord, library: LibraryID) throws -> TaskRecurrencePlanItem? {
        guard navigation?.selectedTab == tab else { return nil }
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current, .selected:
            guard let current = occurrence.flatMap(item) else { throw CoreTaskFailure.invalidInput }
            return current
        case .lookup(.occurrence(let value)): return item(value)
        default: return nil
        }
    }
}

extension CoreWorkspaceSession {
    func calendarCommandItem(_ word: CommandWord) throws -> TaskRecurrencePlanItem {
        guard let result = try tasks.calendar.taskCommandItem(word, library: library) else { throw CoreTaskFailure.invalidInput }
        return result
    }

    func refreshPlanBrowsersAfterChange() {
        tasks.invalidatePlanBrowsers()
        if refreshVisibleTaskCatalog() { return }
        if tasks.attention.isCurrentPage {
            observeAttention(force: true)
            return
        }
        let visible = tasks.today.isCurrentPage ? tasks.today : tasks.activePlanBrowse
        guard let lane = visible, lane.isCurrentPage, let context = lane.context else { return }
        let generation = lane.generation, tab = navigation.tabGeneration, port = tasks.documentPortGeneration
        Task { [weak self] in
            guard let self, lane.isCurrentPage, lane.generation == generation,
                  self.navigation.tabGeneration == tab, self.tasks.documentPortGeneration == port else { return }
            if lane.tab == .today {
                self.observeToday(force: true)
                self.observeTodayPreviews(force: true)
            } else { try? lane.read(context, in: self, reload: true, preservingSelection: true, confirmedRefresh: true) }
        }
    }

    func openPlanItem(_ item: TaskRecurrencePlanItem, from lane: CorePlanBrowseSession, command: CoreCommandSubmission?) throws {
        guard let context = lane.context, lane.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
        var source = planBrowseSource(lane)
        func requireCurrentSource() throws {
            guard lane.isCurrentPage, source == planBrowseSource(lane), lane.item(item.reference) == item else {
                throw CoreCalendarPresentationError.staleSource
            }
        }
        let draft = try openPlanExecution(item, command: command, assertCurrent: {
            try requireCurrentSource()
            let qualification = Result { try self.tasks.captureTaskListSelection(item.reference, from: lane.location) }
            try requireCurrentSource()
            _ = try qualification.get()
        }, select: {
            lane.selectOccurrence(item.reference); source = self.planBrowseSource(lane)
        })
        if lane.tab == .today { tasks.todayPreviews.focused = lane.location.preview }
        lane.returnedFrom = .init(origin: lane.tab, context: context, occurrence: item.reference,
            filter: tasks.taskFilters.value(for: lane.tab), order: lane.order, port: tasks.documentPortGeneration,
            tab: navigation.tabGeneration, editor: tasks.editorSelectionGeneration, draft: draft.id)
    }

    func openPlanExecution(_ item: TaskRecurrencePlanItem, command: CoreCommandSubmission?,
                           assertCurrent: @escaping () throws -> Void, select: () -> Void) throws -> CoreTaskSharedDraft {
        let buffer = tasks.commandBuffer
        let submitted = command ?? buffer.capture(buffer.text)
        var input: CoreTaskActionInput
        switch item {
        case .recorded(let snapshot):
            let actual = try tasks.readTarget(.occurrence(item.reference))
            guard actual == snapshot else { throw TaskPlanDayQueryError.staleCursor }
            input = .init(target: item.reference, snapshot: snapshot, expectedDefinition: snapshot.definition.reference,
                expectedOccurrenceRevision: snapshot.occurrence.revision)
        case .derived(let definition, let selection):
            try tasks.recurrence.check(selection)
            let actual = try tasks.definitions.read(.definition(item.reference.task), library: library)
            guard actual.definition == definition else { throw TaskPlanDayQueryError.staleCursor }
            input = .init(expectedDefinition: definition.reference, definitionContent: actual)
        }
        try assertCurrent()
        guard buffer.matches(submitted) else { throw CoreCalendarPresentationError.staleSource }
        select()
        input.beforeLifecycleAction = { [weak self] in
            if case .derived(_, let selection) = item { try self?.tasks.recurrence.check(selection) }
            try assertCurrent()
            guard buffer.matches(submitted) else { throw CoreCalendarPresentationError.staleSource }
        }
        guard tasks.invoke(.open, input: input), let draft = tasks.activeSharedDraft else { throw CoreTaskFailure.reportedFailure }
        return draft
    }

    var currentCalendarReturn: CorePlanBrowseReturn? { currentPlanReturn(from: tasks.calendar) }
    var currentQuadrantReturn: CorePlanBrowseReturn? { currentPlanReturn(from: tasks.quadrant) }
    var currentTodayReturn: CorePlanBrowseReturn? { currentPlanReturn(from: tasks.today) }
    var currentGanttReturn: CorePlanBrowseReturn? { currentPlanReturn(from: tasks.gantt) }

    func currentPlanReturn(from lane: CorePlanBrowseSession) -> CorePlanBrowseReturn? {
        guard let ticket = planReturnForCurrentEditor(from: lane), lane.hasCurrentDate(ticket.context),
              ticket.filter == tasks.taskFilters.value(for: lane.tab), ticket.order == lane.order else { return nil }
        return ticket
    }

    func todayReturnHasExpired(_ id: UUID?) -> Bool {
        let lane = tasks.today
        guard let ticket = planReturnForCurrentEditor(from: lane), id.map({ $0 == ticket.id }) != false else { return false }
        return !lane.hasCurrentDate(ticket.context)
    }

    private func planReturnForCurrentEditor(from lane: CorePlanBrowseSession) -> CorePlanBrowseReturn? {
        guard let ticket = lane.returnedFrom,
              activePlanEditorMatches(port: ticket.port, tab: ticket.tab, editor: ticket.editor, draft: ticket.draft) else { return nil }
        return ticket
    }

    func activePlanEditorMatches(port: UUID, tab: UUID, editor: UUID, draft: UUID) -> Bool {
        tasks.documentEditingAvailable && navigation.selectedTab == .allItems && navigation.tabGeneration == tab &&
            tasks.documentPortGeneration == port && !hasPreview && search?.isPresented != true &&
            tasks.editorSelectionGeneration == editor && tasks.activeSharedDraft?.id == draft
    }

    func backToPlanBrowser(_ lane: CorePlanBrowseSession, id: UUID?, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard let ticket = currentPlanReturn(from: lane), id == nil || ticket.id == id else { throw CoreTaskFailure.invalidInput }
        lane.returnedFrom = nil
        if lane.tab == .today { tasks.todayPreviews.focused = lane.location.preview }
        navigation.selectedTab = lane.tab
        try lane.read(ticket.context, in: self, reload: true, preservingSelection: true, command: command)
        let key = switch lane.tab {
        case .today: "core.today.ready"
        case .gantt: "core.gantt.ready"
        default: "core.calendar.ready"
        }
        return .init(success: true, messageKey: key)
    }
}
