import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreTaskListScope: String, CaseIterable { case tasks, references }

/// 原生入口的唯一事项会话；仅在确定提交结果后刷新投影，不把异常当空列表。
@MainActor @Observable
final class CoreTaskSession {
    private(set) var port: any TaskAggregatePersistencePort { didSet { documentPortGeneration = UUID() } }
    private(set) var documentPortGeneration = UUID()
    private(set) var documentEditingAvailable = true
    var reconnect: (() throws -> any TaskAggregatePersistencePort)?
    @ObservationIgnored var onConfirmedContentChange: (() -> Void)?
    let library: LibraryID
    private(set) var items: [TaskAggregateSnapshot] = []
    private(set) var next: OccurrenceRef?
    var planDayList: (query: OccurrencePlanDay, items: [TaskAggregateSnapshot], next: TaskPlanDayListCursor?)?
    var planDayQuery: OccurrencePlanDay? { planDayList?.query }
    private(set) var pendingRequest: LocalTaskRequest?
    let taskParents: CoreTaskParentSession
    let recurrence: CoreTaskRecurrenceSession
    let calendar = CorePlanBrowseSession()
    let quadrant = CorePlanBrowseSession(tab: .quadrant)
    let today = CorePlanBrowseSession(tab: .today)
    let gantt = CorePlanBrowseSession(tab: .gantt)
    let attention = CoreTaskAttentionSession()
    let todayPreviews = CoreTodayPreviews()
    let taskFilters = CoreTaskFilters()
    let taskCatalog = CoreTaskCatalogSession()
    let planReads = CorePlanBrowseReadQueue()
    var quadrantDrag: CoreQuadrantDrag?
    let definitions: CoreTaskDefinitionsSession
    let recycling: CoreTaskRecyclingSession
    var hasPendingWrite: Bool { pendingRequest != nil || taskParents.pending != nil || recurrence.hasPending || definitions.hasPending || recycling.hasPending }
    var hasStandalonePendingWrite: Bool { hasPendingWrite && pipelineRequest == nil }
    private var pendingOrigin: CoreTaskDraftOrigin?
    private var pendingCommand: CoreCommandSubmission?
    private var pendingOccurrenceEffect: OccurrenceMutation?
    private var pendingEditorGeneration: CoreTaskDraftGeneration?
    private(set) var pipelineRequest: CommitRequestRef?
    var editDrafts: [OccurrenceRef: CoreTaskEditDraft] = [:]
    @ObservationIgnored var reminderDrafts: [OccurrenceRef: CoreTaskReminderDraft] = [:]
    var editing: OccurrenceRef? { didSet { if editing != oldValue { editorSelectionGeneration = UUID() } } }
    var definitionEditing: ObjectRef? { didSet { if definitionEditing != oldValue { editorSelectionGeneration = UUID() } } }
    private(set) var editorSelectionGeneration = UUID()
    private var feedback = (key: "core.tasks.ready", arguments: [String](), fromCommand: false)
    private(set) var messageKey: String {
        get { feedback.key }
        set { feedback = (newValue, [], false) }
    }
    var messageArguments: [String] { feedback.arguments }
    let createDraft = CoreTaskCreateDraft()
    var createTitle: String { get { createDraft.title } set { createDraft.title = newValue } }
    var createBody: String { get { createDraft.body } set { createDraft.body = newValue } }
    var query = ""
    let commandBuffer: CoreCommandBuffer
    var commandDraft: String { get { commandBuffer.text } set { commandBuffer.text = newValue } }
    @ObservationIgnored var revealTasks: (() -> Void)?
    @ObservationIgnored var commandRouter: ((String) -> Bool)?
    @ObservationIgnored var blocksReconnect: (() -> Bool)?
    let registry: ActionRegistry

    init(port: any TaskAggregatePersistencePort, library: LibraryID,
         reconnect: (() throws -> any TaskAggregatePersistencePort)? = nil, commandBuffer: CoreCommandBuffer? = nil,
         taskParentPort: (any TaskParentPersistencePort)? = nil, appHistory: ActionHistoryStore? = nil) {
        self.port = port; self.library = library; self.reconnect = reconnect
        self.commandBuffer = commandBuffer ?? CoreCommandBuffer()
        registry = ActionRegistry(historyStore: appHistory ?? .inMemory(), registerBuiltins: false)
        taskParents = .init(port: taskParentPort ?? (port as? any TaskParentPersistencePort))
        recurrence = .init(library: library, port: port)
        definitions = .init(port)
        recycling = .init(port)
        registry.register(StandardActionCatalog.coreTaskActions(session: self))
    }

    var activeEditDraft: CoreTaskEditDraft? {
        editing.flatMap { recycling.holds($0.task) ? nil : editDrafts[$0] }
    }
    var activeSharedDraft: CoreTaskSharedDraft? { definitionEditing.flatMap { recycling.holds($0) ? nil : definitions.drafts[$0] } ?? activeEditDraft?.shared }

    func retireDocumentEditing() {
        documentEditingAvailable = false
        documentPortGeneration = UUID()
        invalidatePlanBrowsers()
    }

    func installReplacementPort(_ replacement: any TaskAggregatePersistencePort) {
        port = replacement
        taskFilters.invalidateList()
        invalidatePlanBrowsers()
    }

    var activePlanBrowse: CorePlanBrowseSession? {
        switch calendar.navigation?.selectedTab {
        case .calendar: calendar
        case .quadrant: quadrant
        case .today: todayPreviews.focused == .yesterday ? todayPreviews.yesterday : today
        case .gantt: gantt
        default: nil
        }
    }

    func installReconnect(_ reconnect: @escaping () throws -> any TaskAggregatePersistencePort) { self.reconnect = reconnect }
    func reportFeedback(_ key: String) { messageKey = key }
    func reportFeedback(_ result: CoreCommandResult) { feedback = (result.messageKey, result.messageArguments, true) }

    func feedbackText(locale: Locale) -> String {
        if messageArguments.isEmpty { return L10n.string(String.LocalizationValue(messageKey), locale: locale) }
        return L10n.format(messageKey, locale: locale, arguments: messageArguments)
    }

    func commandFeedbackText(locale: Locale, alongside pageKey: String?) -> String? {
        guard feedback.fromCommand, messageKey != pageKey || !messageArguments.isEmpty else { return nil }
        return feedbackText(locale: locale)
    }

    func readTarget(_ lookup: TaskTargetLookup) throws -> TaskAggregateSnapshot {
        let snapshot = try port.readTarget(lookup)
        try LibraryScope(library: library).validate(snapshot.definition.reference.object)
        let matches: Bool
        switch lookup {
        case .occurrence(let reference): matches = snapshot.occurrence.reference == reference
        case .definition(let reference): matches = snapshot.definition.reference.object == reference
        case .name(let title): matches = snapshot.definition.title == title
        }
        guard matches, !snapshot.definition.isRecycled else { throw CoreTaskFailure.invalidInput }
        return snapshot
    }

    func beginEditing(_ item: TaskAggregateSnapshot) {
        let reference = item.occurrence.reference
        guard !recycling.holds(reference.task) else { return }
        let shared = definitions.draft(item.sharedDefinitionContent)
        if let draft = editDrafts[reference] {
            if !draft.isDirty, draft.document.pending == nil, draft.baseline != item {
                editDrafts[reference] = CoreTaskEditDraft(item, reminderDraft: draft.reminderDraft, shared: shared)
            }
        } else { editDrafts[reference] = CoreTaskEditDraft(item, reminderDraft: reminderDraft(for: reference), shared: shared) }
        definitionEditing = nil
        editing = reference
        taskParents.refresh(reference.task, session: self)
    }

    func beginDefinitionEditing(_ content: TaskDefinitionContent) {
        guard !recycling.holds(content.definition.reference.object) else { return }
        _ = definitions.draft(content)
        editing = nil
        definitionEditing = content.definition.reference.object
        taskParents.clear()
    }

    func discardDefinitionDraft(_ object: ObjectRef) {
        definitions.drafts[object]?.discardContent()
        if definitionEditing == object { definitionEditing = nil }
    }

    func cancelEditing() {
        guard !definitions.hasPending else { messageKey = "core.tasks.uncertain"; return }
        if let definitionEditing {
            discardDefinitionDraft(definitionEditing)
            return
        }
        if pendingOrigin?.ownsDraft(editing) == true {
            messageKey = "core.tasks.uncertain"; return
        }
        if let editing {
            do { try discardOccurrenceDraft(editing) }
            catch { messageKey = "core.tasks.uncertain"; return }
        }
        editing = nil
        taskParents.clear()
    }

    @discardableResult func save(_ draft: CoreTaskEditDraft, command: CoreCommandSubmission? = nil) -> Bool {
        guard !hasPendingWrite, !recycling.holds(draft.shared.object) else { messageKey = "core.tasks.uncertain"; return false }
        guard draft.rejectedPlainText == nil else { messageKey = "content.rich.required"; return false }
        do {
            let submission = try draft.document.prepareSubmission()
            let result = invoke(.edit, input: .init(fields: ["title": draft.title], target: draft.baseline.occurrence.reference,
                documentSubmission: submission, commandSubmission: command, origin: .editor(reference: draft.baseline.occurrence.reference,
                    id: draft.id, title: draft.title, document: submission)))
            if !result, pendingRequest == nil { draft.document.rejected(submission) }
            return result
        } catch { messageKey = "core.tasks.uncertain"; return false }
    }

    @discardableResult
    func invoke(_ operation: CoreTaskOperation, input: CoreTaskActionInput = .init()) -> Bool {
        do {
            guard let action = registry.action(for: ActionID(operation.rawValue)) as? CoreTaskAction else {
                throw CoreTaskFailure.invalidInput
            }
            try action.invoke(input)
            return true
        } catch {
            switch error {
            case CoreTaskFailure.rejected, CoreTaskFailure.reportedFailure, CoreCalendarPresentationError.staleSource: break
            case CoreTaskFailure.unresolvedRequest: messageKey = "core.tasks.uncertain"
            case CoreTaskFailure.invalidReminders: messageKey = "core.task.reminders.invalid"
            case CoreTaskFailure.invalidTiming: messageKey = "core.task.timing.invalid"
            case CoreTaskFailure.invalidRecurrence, is TaskRecurrenceValidation: messageKey = "core.task.recurrence.invalid"
            case CoreTaskFailure.invalidPlanDay: messageKey = "core.task.list.invalid"
            case let failure as CorePipelineFailure: messageKey = failure.messageKey
            case TaskPlanDayQueryError.staleCursor, TaskPlanDayQueryError.cursorMismatch: messageKey = "core.task.list.refreshNeeded"
            case CoreContentFailure.dirtyDraft: messageKey = "content.draft.commandBlocked"
            case CoreContentFailure.richBody, CoreRecordFailure.richBody: messageKey = "content.rich.required"
            case is CoreTaskFailure: messageKey = "core.tasks.invalid"
            default: messageKey = "core.tasks.failed"
            }
            return false
        }
    }

    @discardableResult
    func submitCommand() -> Bool {
        let source = commandDraft
        if let commandRouter { return commandRouter(source) }
        let submitted = commandBuffer.capture(source)
        do {
            switch try CommandParser.parse(source) {
            case .search(let query): self.query = query; return true
            case .help: messageKey = "core.tasks.help"; return true
            case .command(let pipeline):
                let bound = try CommandBinder.bind(pipeline, registrations: CoreTaskOperation.allCases.map(\.registration))
                guard bound.steps.count == 1, let step = bound.steps.first,
                      let operation = CoreTaskOperation(rawValue: step.registration.contract.id) else {
                    throw CoreTaskFailure.invalidInput
                }
                var prepared = try input(for: step)
                prepared.origin = .command(source: source, submission: submitted)
                return invoke(operation, input: prepared)
            }
        } catch CoreTaskFailure.invalidReminders { messageKey = "core.task.reminders.invalid"; return false }
        catch { messageKey = "core.tasks.invalid"; return false }
    }

    func discardOccurrenceDraft(_ ref: OccurrenceRef) throws {
        guard editDrafts[ref] != nil || reminderDrafts[ref]?.isDirty == true else { throw CoreTaskFailure.invalidInput }
        if pendingOrigin?.ownsDraft(ref) == true || (hasPendingReminder && pendingRequest?.mutation.target == ref) {
            throw CoreTaskFailure.unresolvedRequest
        }
        reminderDrafts.removeValue(forKey: ref)
        guard editDrafts.removeValue(forKey: ref) != nil else { return }
        discardDefinitionDraft(ref.task)
        if editing == ref { editing = nil; taskParents.clear() }
    }

    func executeWrite(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws {
        guard !hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
        if input.definitionContent != nil {
            guard input.filterSelection == nil, operation == .edit || operation == .priority else { throw CoreTaskFailure.invalidInput }
            try definitions.write(input, session: self); return
        }
        if operation == .create, input.fields["repeat"] != nil { try recurrence.create(input, session: self); return }
        if let selected = input.recurrenceTarget, input.target != selected.reference ||
           input.filterSelection == nil && selected != recurrenceSelection(selected.reference) {
            throw TaskPlanDayQueryError.staleCursor
        }
        if try handleDerivedReadOnly(operation, input: input) { return }
        var item = input.snapshot
        if let item, item.occurrence.reference != input.target { throw CoreTaskFailure.invalidInput }
        if case .editor(let reference, let id, _, _) = input.origin {
            guard let draft = editDrafts[reference], draft.id == id, reference == input.target else {
                throw CoreTaskFailure.invalidInput
            }
            item = draft.baseline
        } else if item == nil, input.recurrenceTarget == nil, let reference = input.target {
            item = try readTarget(.occurrence(reference))
        }
        if blocksDirtyDraft(operation, input: input),
           let object = item?.definition.reference.object ?? input.recurrenceTarget?.reference.task, definitions.hasDirtyDraft(object) {
            throw CoreContentFailure.dirtyDraft
        }
        _ = try write(operation, input: input, item: item)
    }

    func write(_ operation: CoreTaskOperation, input: CoreTaskActionInput, item: TaskAggregateSnapshot?,
                       completion: CoreTaskPipelineCompletion? = nil) throws -> CoreTaskWriteConfirmation {
        guard input.filterSelection == nil || (completion == nil && taskFiltersAvailable) else { throw CoreTaskFailure.invalidInput }
        let mutation = try CoreTaskRequests.mutation(operation, fields: input.fields, item: item, library: library,
            document: input.documentSubmission, completion: completion, reminders: input.reminders, recurrence: input.recurrenceTarget)
        let request = LocalTaskRequest(reference: completion?.request ?? .init(library: library, invocation: .fresh(), request: .fresh()),
            mutation: mutation, lifecycleRevision: item?.definition.lifecycle?.revision)
        if case .reminders(let edit) = mutation, let item {
            pendingOccurrenceEffect = try item.occurrence.updatingReminders(edit.reminders, context: edit.context)
        } else if case .timing(let edit) = mutation, let item {
            pendingOccurrenceEffect = try item.occurrence.updatingTiming(edit.patch, context: edit.context)
        } else if case .state(let edit) = mutation, let item {
            pendingOccurrenceEffect = try item.occurrence.applying(edit.command, context: edit.context, fact: edit.fact)
        }
        taskFilters.pendingSelection = input.filterSelection
        pendingRequest = request; pendingOrigin = input.origin; pendingCommand = input.commandSubmission
        if case .editor(let ref, _, _, _) = input.origin {
            pendingEditorGeneration = editDrafts[ref]?.shared.generation
        }
        pipelineRequest = completion?.request
        return try accept(commitPending(request))
    }

    private func blocksDirtyDraft(_ operation: CoreTaskOperation, input: CoreTaskActionInput) -> Bool {
        if operation == .schedule || operation == .priority { return true }
        if operation == .reminders, case .command = input.origin { return true }
        if operation == .edit, case .command = input.origin { return true }
        return false
    }

    func list(planDay: String?, zone: String?) throws {
        if let planDay, let zone {
            let query: OccurrencePlanDay
            do {
                query = try .init(day: CoreRecordDates.explicitDay(planDay, validation: .storedCivilDate), zone: PlanningTimeZone(zone))
            } catch { throw CoreTaskFailure.invalidPlanDay }
            try setPlanDayList(query)
        } else {
            guard planDay == nil, zone == nil else { throw CoreTaskFailure.invalidPlanDay }
            planDayList = nil
            if taskCatalogAvailable { taskCatalog.invalidate(in: self) }
            else if listIsFiltered { try readFilteredList(day: nil) } else { try refreshAll() }
        }
        reportListRefresh()
    }

    func refresh(scope: CoreTaskListScope = .tasks) throws {
        if scope == .references, definitions.isAvailable { try definitions.load(more: false, library: library) }
        if scope == .tasks, let current = recurrence.range { try recurrence.list(current.query, filter: taskFilters.value(for: .allItems)) }
        else if scope == .tasks, let query = planDayQuery { try setPlanDayList(query) }
        else if scope == .tasks, usesTaskCatalog { try readTaskCatalog() }
        else if scope == .tasks, listIsFiltered { try readFilteredList(day: nil) }
        else { try refreshAll() }
        reportListRefresh()
        if scope == .tasks { refreshSelectedTaskLifecycle() }
    }

    func refreshAll() throws {
        let page = try port.listTasks(limit: 100, after: nil)
        items = page.items; next = page.next
    }

    func reportListRefresh() {
        checkVisibleReminderLifecycles()
        messageKey = hasPendingWrite ? "core.tasks.uncertain" : "core.tasks.ready"
        taskParents.refresh(editing?.task, session: self)
    }

    private func setPlanDayList(_ query: OccurrencePlanDay) throws {
        if listIsFiltered {
            try readFilteredList(day: query)
            planDayList = (query, [], nil)
            return
        }
        let page = try CoreTaskPlanDayRead.read(query, library: library, port: port, after: nil)
        planDayList = (query, page.items, page.next)
    }

    func loadMore(scope: CoreTaskListScope) throws {
        if scope == .references, definitions.isAvailable { try definitions.load(more: true, library: library); return }
        if scope == .tasks, let range = recurrence.range {
            guard range.filter == taskFilters.value(for: .allItems) else { throw TaskPlanDayQueryError.staleCursor }
            try recurrence.more(); reportListRefresh(); return
        }
        if scope == .tasks, usesTaskCatalog { try readTaskCatalog(extending: true); return }
        if scope == .tasks, listIsFiltered { try readFilteredList(day: planDayQuery, extending: true); reportListRefresh(); return }
        if scope == .tasks, let current = planDayList {
            guard let after = current.next else { return }
            let page = try CoreTaskPlanDayRead.read(current.query, library: library, port: port, after: after)
            planDayList = (current.query, current.items + page.items, page.next)
            messageKey = hasPendingWrite ? "core.tasks.uncertain" : "core.tasks.ready"
            return
        }
        guard let next else { return }
        let page = try port.listTasks(limit: 100, after: next)
        let existing = Set(items.map { $0.occurrence.reference })
        items += page.items.filter { !existing.contains($0.occurrence.reference) }
        self.next = page.next
    }

    func resolve() throws {
        guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
        guard let result = try port.resolve(request.reference) else { messageKey = "core.tasks.notRecorded"; return }
        try accept(result, recovering: true)
    }

    @discardableResult func accept(_ outcome: CommitOutcome<TaskAggregateSnapshot>, recovering: Bool = false) throws -> CoreTaskWriteConfirmation {
        let output: TaskAggregateSnapshot
        let reference: CommitRequestRef
        let changed: Bool
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            output = receipt.output; reference = receipt.request; changed = true
        case .noChange(let receipt):
            output = receipt.output; reference = receipt.request; changed = false
        case .rejected:
            if let request = pendingRequest, !request.mutation.isTaskCreation, recycling.isAvailable {
                _ = refreshLifecycleAfterReceipt(request.mutation.target.task,
                    witness: request.frozenLifecycleRevision)
            }
            if case .editor(let reference, let id, _, let document) = pendingOrigin,
               let draft = editDrafts[reference], draft.id == id { draft.document.rejected(document) }
            clearPending(); messageKey = "core.tasks.conflict"
            throw CoreTaskFailure.rejected
        case .indeterminate:
            messageKey = "core.tasks.uncertain"; throw CoreTaskFailure.unresolvedRequest
        }
        guard let request = pendingRequest, reference == request.reference, output.occurrence.reference == request.mutation.target,
              !output.definition.isRecycled,
              output.definition.lifecycle?.revision == request.frozenLifecycleRevision,
              acceptsOccurrenceReceipt(output.occurrence, changed: changed), acceptsTaskOutput(output, for: request.mutation, changed: changed) else {
            messageKey = "core.tasks.uncertain"; throw CoreTaskFailure.unresolvedRequest
        }
        if changed { onConfirmedContentChange?() }
        // 恢复的回执可早于当前正文；它只能确认原操作，不能提供现时的表格顺序。
        if recycling.isAvailable, !request.mutation.isTaskCreation,
           refreshLifecycleAfterReceipt(output.definition.reference.object, witness: output.definition.lifecycle?.revision) == nil {
            if case .editor(let ref, let id, _, let submitted) = pendingOrigin,
               let draft = editDrafts[ref], draft.id == id, let pendingEditorGeneration {
                finishUnusableDraft(draft.shared, submission: submitted, generation: pendingEditorGeneration)
            }
            if case .reminder(let submitted) = pendingOrigin { reminderDrafts[submitted.occurrence]?.acknowledge(submitted) }
            finishCommand(pendingOrigin)
            if let pendingCommand { commandBuffer.acknowledge(pendingCommand) }
            clearPending()
            try? refresh()
            messageKey = "core.tasks.savedRefreshFailed"
            return .init(outcome: outcome, refreshed: false)
        }
        let refreshCurrent = recovering || pendingOccurrenceEffect != nil || request.mutation.changesPriority
        try finishDraft(after: output, deferEditorRefresh: refreshCurrent)
        clearPending()
        // 刷新失败仍明确保留提交成功的事实，不把重试变成第二次业务操作。
        var refreshed = true
        do { try refresh() } catch { refreshed = false }
        do {
            if request.mutation.changesPriority { try refreshDefinitionDrafts(output.occurrence.reference.task) }
            else if refreshCurrent { try refreshCleanDraft(output.occurrence.reference) }
        } catch { refreshed = false }
        messageKey = request.mutation.savingMessage(refreshed: refreshed, changed: changed)
        return .init(outcome: outcome, refreshed: refreshed)
    }

    private func acceptsOccurrenceReceipt(_ output: TaskOccurrence, changed: Bool) -> Bool {
        guard let pendingOccurrenceEffect else { return true }
        let effect: OccurrenceMutation = changed ? .changed(output) : .noChange(output)
        return effect == pendingOccurrenceEffect
    }

    private func clearPending() {
        taskFilters.pendingSelection = nil
        pendingEditorGeneration = nil
        pendingRequest = nil; pendingOrigin = nil; pendingCommand = nil; pendingOccurrenceEffect = nil; pipelineRequest = nil
    }

    private func finishDraft(after output: TaskAggregateSnapshot, deferEditorRefresh: Bool) throws {
        switch pendingOrigin {
        case .composer(let submitted):
            createDraft.acknowledge(submitted)
        case .editor(let reference, let id, let title, let document):
            guard let draft = editDrafts[reference], draft.id == id else { return }
            try draft.acknowledge(output, submission: document)
            if draft.title.utf8.elementsEqual(title.utf8) { draft.title = output.definition.title }
            if !draft.isDirty, !draft.reminderDraft.isDirty {
                editDrafts.removeValue(forKey: reference)
                if editing == reference { editing = nil }
            }
        case .reminder(let submitted):
            reminderDrafts[submitted.occurrence]?.acknowledge(submitted)
        case .command:
            if !deferEditorRefresh { synchronizeCleanDraft(output) }
            finishCommand(pendingOrigin)
        case nil: break
        }
        if let pendingCommand { commandBuffer.acknowledge(pendingCommand) }
    }

    func refreshCleanDraft(_ reference: OccurrenceRef) throws {
        guard let draft = editDrafts[reference], !draft.isDirty, draft.document.pending == nil else { return }
        synchronizeCleanDraft(try readTarget(.occurrence(reference)))
    }

    func synchronizeCleanDraft(_ output: TaskAggregateSnapshot) {
        let reference = output.occurrence.reference
        guard !recycling.holds(reference.task) else { return }
        definitions.drafts[reference.task]?.refresh(output.sharedDefinitionContent)
        if let draft = editDrafts[reference], !draft.isDirty, draft.document.pending == nil, draft.baseline != output {
            editDrafts[reference] = CoreTaskEditDraft(output, reminderDraft: draft.reminderDraft, shared: draft.shared)
        }
    }

    func finishCommand(_ origin: CoreTaskDraftOrigin?) {
        if case .command(_, let submission) = origin, let submission { commandBuffer.acknowledge(submission) }
    }
}

enum CoreTaskFailure: Error {
    case invalidInput, invalidTiming, invalidReminders, invalidPlanDay, invalidRecurrence, unresolvedRequest, rejected, reportedFailure
}
