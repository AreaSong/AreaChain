import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CorePlanCalendarSession {
    struct Context: Equatable {
        let day: CivilDate
        let zone: PlanningTimeZone
        let span: CalendarSpan
        let firstWeekday: Int

        var dates: CivilDateInterval {
            get throws {
                switch span {
                case .month: try CivilCalendarGrid.month(containing: day)
                case .week: try CivilCalendarGrid.week(containing: day, firstWeekday: firstWeekday)
                }
            }
        }

        func changing(day: CivilDate? = nil, zone: PlanningTimeZone? = nil, span: CalendarSpan? = nil) -> Self {
            .init(day: day ?? self.day, zone: zone ?? self.zone, span: span ?? self.span, firstWeekday: firstWeekday)
        }
    }

    private(set) var context: Context?
    private(set) var today: CivilDate?
    private(set) var range: CoreTaskPlanRange?
    private(set) var generation = UUID()
    private(set) var occurrence: OccurrenceRef?
    private(set) var listFocused = false
    private(set) var messageKey: String?
    private(set) var work: Task<Void, Never>?
    var returnedFrom: CoreCalendarReturn?
    @ObservationIgnored var clock: () -> Date = Date.init
    @ObservationIgnored weak var workspace: CoreWorkspaceSession?
    var navigation: WorkspaceNavigation? { workspace?.navigation }
    private var reading = UUID()
    private var activeRead: UUID?
    private var pendingRead: ReadIntent?
    private var windows: [CivilDate: OccurrencePlanRange] = [:]
    private var windowScope: OccurrencePlanRange?

    var isCurrentPage: Bool { navigation?.selectedTab == .calendar && workspace?.hasPreview == false && workspace?.search?.isPresented != true }
    var canExtend: Bool { range?.next != nil && work == nil && messageKey == nil }
    var isComplete: Bool { range != nil && range?.next == nil && work == nil && messageKey == nil }
    var hasCurrentRead: Bool { activeRead == reading || pendingRead?.job == reading }

    private struct ReadIntent {
        let job: UUID
        let source: CoreCalendarSource
        let buffer: CoreCommandBuffer
        let submitted: CoreCommandSubmission
        let command: CoreCommandSubmission?
        let port: any TaskRecurrencePersistencePort
        let library: LibraryID
        let query: OccurrencePlanRange
        let previous: CoreTaskPlanRange?
    }

    func initial(locale: Locale, systemZone: TimeZone = .autoupdatingCurrent) throws -> Context {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let zone = try context?.zone ?? PlanningTimeZone(systemZone.identifier)
        let day = try today(in: zone)
        return .init(day: context?.day ?? day, zone: zone, span: context?.span ?? .month, firstWeekday: calendar.firstWeekday)
    }

    func today(in zone: PlanningTimeZone) throws -> CivilDate {
        guard let timeZone = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let date = calendar.dateComponents([.year, .month, .day], from: clock())
        guard let year = date.year, let month = date.month, let day = date.day else { throw DomainValidation.invalidDate }
        return try .init(year: year, month: month, day: day)
    }

    func refreshToday() {
        if let context, let newDay = try? today(in: context.zone), today != newDay { today = newDay }
    }

    func dayRows() -> (scheduled: [TaskRecurrencePlanItem], unresolved: [TaskRecurrencePlanItem]) {
        guard let context, let range, messageKey == nil, let day = windows[context.day] else {
            return ([], [])
        }
        return (range.items.filter { day.contains($0.plan) }, range.unresolved.filter { day.includesUnresolved($0.plan) })
    }

    var rows: [TaskRecurrencePlanItem] { let day = dayRows(); return day.scheduled + day.unresolved }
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

    func moveListFocus(_ offset: Int) {
        let rows = self.rows
        guard let occurrence, let index = rows.firstIndex(where: { $0.reference == occurrence }),
              rows.indices.contains(index + offset) else { return }
        selectOccurrence(rows[index + offset].reference)
    }

    func invalidate() {
        pendingRead = nil; reading = UUID()
        range = nil; generation = UUID(); messageKey = nil
    }

    func read(_ requested: Context, in workspace: CoreWorkspaceSession, reload: Bool,
              extending: Bool = false, preservingSelection: Bool = false, command: CoreCommandSubmission? = nil) throws {
        let tasks = workspace.tasks, nav = workspace.navigation
        guard navigation === nav, tasks.documentEditingAvailable, let port = tasks.port as? any TaskRecurrencePersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        let query = try OccurrencePlanRange(dates: requested.dates, zone: requested.zone)
        if windowScope != query {
            windows = try dayWindows(query)
            windowScope = query
        }
        let previous = extending ? range : nil
        if extending, !canExtend || previous?.query != query { throw TaskPlanDayQueryError.staleCursor }
        if !preservingSelection, context?.day != requested.day || context?.zone != requested.zone {
            occurrence = nil; listFocused = false
        }
        if context != requested { generation = UUID() }
        context = requested; today = try today(in: requested.zone)
        if !reload, !extending, work == nil, range?.query == query, messageKey == nil {
            if let command { tasks.commandBuffer.acknowledge(command) }
            return
        }
        if !extending { invalidate() }
        let job = UUID()
        let buffer = tasks.commandBuffer, submitted = command ?? buffer.capture(buffer.text)
        reading = job; messageKey = nil
        pendingRead = .init(job: job, source: workspace.calendarSource, buffer: buffer, submitted: submitted,
            command: command, port: port, library: tasks.library, query: query, previous: previous)
        if work == nil { work = Task { [weak self] in await self?.drainReads() } }
    }

    private func drainReads() async {
        defer { activeRead = nil; work = nil }
        while let request = pendingRead {
            pendingRead = nil
            guard accepts(request) else { continue }
            activeRead = request.job
            let query = request.query, library = request.library, port = request.port, previous = request.previous
            // 每个工作台只保留一个无法抢占的存储读取和一个最新待用请求。
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try CoreTaskPlanRangeRead.read(query, library: library, port: port, continuing: previous) }
            }.value
            guard accepts(request) else { continue }
            switch outcome {
            case .success(let page):
                range = page
                if occurrence.flatMap(item) == nil, page.next == nil { occurrence = nil }
                if let command = request.command { request.buffer.acknowledge(command) }
            case .failure(TaskPlanDayQueryError.staleCursor), .failure(TaskPlanDayQueryError.cursorMismatch):
                messageKey = "core.task.list.refreshNeeded"
            case .failure(TaskRecurrenceValidation.invalidClock): messageKey = "core.calendar.unavailableTiming"
            case .failure: messageKey = "core.calendar.readFailed"
            }
        }
    }

    private func accepts(_ request: ReadIntent) -> Bool {
        guard request.job == reading, let workspace, isCurrentPage else { return false }
        return request.source == workspace.calendarSource && workspace.tasks.documentEditingAvailable &&
            workspace.tasks.commandBuffer === request.buffer && request.buffer.matches(request.submitted)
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

    private static func isOpen(_ row: TaskRecurrencePlanItem) -> Bool {
        if case .recorded(let snapshot) = row {
            return snapshot.occurrence.state == .pending || snapshot.occurrence.state == .inProgress
        }
        return true
    }
}

struct CoreCalendarReturn: Equatable {
    let id = UUID()
    let context: CorePlanCalendarSession.Context
    let occurrence: OccurrenceRef
    let port: UUID
    let tab: UUID
    let editor: UUID
    let draft: UUID
}

extension CorePlanCalendarSession {
    func taskCommandItem(_ word: CommandWord, library: LibraryID) throws -> TaskRecurrencePlanItem? {
        guard navigation?.selectedTab == .calendar else { return nil }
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

    func refreshCalendarAfterChange() {
        let calendar = tasks.calendar
        calendar.invalidate()
        guard calendar.isCurrentPage, let context = calendar.context else { return }
        let generation = calendar.generation, tab = navigation.tabGeneration, port = tasks.documentPortGeneration
        Task { [weak self] in
            guard let self, self.tasks.calendar.isCurrentPage, self.tasks.calendar.generation == generation,
                  self.navigation.tabGeneration == tab, self.tasks.documentPortGeneration == port else { return }
            try? self.tasks.calendar.read(context, in: self, reload: true, preservingSelection: true)
        }
    }

    func openCalendarItem(_ item: TaskRecurrencePlanItem, command: CoreCommandSubmission?) throws {
        let calendar = tasks.calendar
        guard let context = calendar.context, calendar.item(item.reference) == item else { throw CoreTaskFailure.invalidInput }
        let source = calendarSource, buffer = tasks.commandBuffer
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
        guard source == calendarSource, calendar.isCurrentPage, buffer.matches(submitted) else {
            throw CoreCalendarPresentationError.staleSource
        }
        calendar.selectOccurrence(item.reference)
        let selectedSource = calendarSource
        input.beforeLifecycleAction = { [weak self] in
            if case .derived(_, let selection) = item { try self?.tasks.recurrence.check(selection) }
            guard let self, self.calendarSource == selectedSource, calendar.isCurrentPage, buffer.matches(submitted),
                  calendar.item(item.reference) == item else { throw CoreCalendarPresentationError.staleSource }
        }
        guard tasks.invoke(.open, input: input), let draft = tasks.activeSharedDraft else { throw CoreTaskFailure.reportedFailure }
        calendar.returnedFrom = .init(context: context, occurrence: item.reference, port: tasks.documentPortGeneration,
            tab: navigation.tabGeneration, editor: tasks.editorSelectionGeneration, draft: draft.id)
    }

    var currentCalendarReturn: CoreCalendarReturn? {
        guard let ticket = tasks.calendar.returnedFrom, tasks.documentEditingAvailable, navigation.selectedTab == .allItems,
              navigation.tabGeneration == ticket.tab, tasks.documentPortGeneration == ticket.port, !hasPreview, search?.isPresented != true,
              tasks.editorSelectionGeneration == ticket.editor, tasks.activeSharedDraft?.id == ticket.draft else { return nil }
        return ticket
    }

    func backToCalendar(_ id: UUID?, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard let ticket = currentCalendarReturn, id == nil || ticket.id == id else { throw CoreTaskFailure.invalidInput }
        let calendar = tasks.calendar
        calendar.returnedFrom = nil
        navigation.selectedTab = .calendar
        try calendar.read(ticket.context, in: self, reload: true, preservingSelection: true, command: command)
        return .init(success: true, messageKey: "core.calendar.ready")
    }
}
