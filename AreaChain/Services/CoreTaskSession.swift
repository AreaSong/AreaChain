import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreTaskListScope: String, CaseIterable { case tasks, references }

/// 原生入口的唯一事项会话；仅在确定提交结果后刷新投影，不把异常当空列表。
@MainActor @Observable
final class CoreTaskSession {
    private var port: any TaskAggregatePersistencePort { didSet { documentPortGeneration = UUID() } }
    private(set) var documentPortGeneration = UUID()
    private var reconnect: (() throws -> any TaskAggregatePersistencePort)?
    let library: LibraryID
    private(set) var items: [TaskAggregateSnapshot] = []
    private(set) var next: OccurrenceRef?
    private var planDayList: (query: OccurrencePlanDay, items: [TaskAggregateSnapshot], next: TaskPlanDayListCursor?)?
    var planDayQuery: OccurrencePlanDay? { planDayList?.query }
    var listItems: [TaskAggregateSnapshot] { planDayList?.items ?? items }
    var listHasMore: Bool { planDayList.map { $0.next != nil } ?? (next != nil) }
    private(set) var pendingRequest: LocalTaskRequest?
    let taskParents: CoreTaskParentSession
    let recurrence: CoreTaskRecurrenceSession
    var hasPendingWrite: Bool { pendingRequest != nil || taskParents.pending != nil || recurrence.hasPending }
    var hasStandalonePendingWrite: Bool { hasPendingWrite && pipelineRequest == nil }
    private var pendingOrigin: CoreTaskDraftOrigin?
    private var pendingCommand: CoreCommandSubmission?
    private var pendingOccurrenceEffect: OccurrenceMutation?
    private var pipelineRequest: CommitRequestRef?
    private(set) var editDrafts: [OccurrenceRef: CoreTaskEditDraft] = [:]
    private(set) var editing: OccurrenceRef? { didSet { if editing != oldValue { editorSelectionGeneration = UUID() } } }
    private(set) var editorSelectionGeneration = UUID()
    private var feedback = (key: "core.tasks.ready", arguments: [String](), fromCommand: false)
    private(set) var messageKey: String {
        get { feedback.key }
        set { feedback = (newValue, [], false) }
    }
    var messageArguments: [String] { feedback.arguments }
    var createTitle = ""
    var createBody = ""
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
        registry.register(StandardActionCatalog.coreTaskActions(session: self))
    }

    var visibleItems: [TaskAggregateSnapshot] {
        guard !query.isEmpty else { return listItems }
        return listItems.filter { $0.definition.title.localizedStandardContains(query) }
    }

    var activeEditDraft: CoreTaskEditDraft? { editing.flatMap { editDrafts[$0] } }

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
        guard matches else { throw CoreTaskFailure.invalidInput }
        return snapshot
    }

    func beginEditing(_ item: TaskAggregateSnapshot) {
        let reference = item.occurrence.reference
        if let draft = editDrafts[reference] {
            if !draft.isDirty, draft.document.pending == nil, draft.baseline != item {
                editDrafts[reference] = CoreTaskEditDraft(item, reminderDraft: draft.reminderDraft)
            }
        } else { editDrafts[reference] = CoreTaskEditDraft(item) }
        editing = reference
        taskParents.refresh(reference.task, session: self)
    }

    func cancelEditing() {
        if pendingOrigin?.ownsDraft(editing) == true {
            messageKey = "core.tasks.uncertain"; return
        }
        if let editing { editDrafts.removeValue(forKey: editing) }
        editing = nil
        taskParents.clear()
    }

    @discardableResult func createFromDraft() -> Bool {
        invoke(.create, input: .init(fields: ["title": createTitle, "body": createBody],
            origin: .composer(title: createTitle, body: createBody)))
    }

    @discardableResult func save(_ draft: CoreTaskEditDraft, command: CoreCommandSubmission? = nil) -> Bool {
        guard !hasPendingWrite else { messageKey = "core.tasks.uncertain"; return false }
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
            case CoreTaskFailure.rejected, CoreTaskFailure.reportedFailure: break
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

    func execute(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws {
        switch operation {
        case .open:
            guard let item = input.snapshot else { throw CoreTaskFailure.invalidInput }
            let current: TaskAggregateSnapshot
            if case .command = input.origin { current = item }
            else { current = try readTarget(.occurrence(item.occurrence.reference)) }
            guard input.expectedDefinition.map({ $0 == current.definition.reference }) ?? true else { throw CoreTaskFailure.invalidInput }
            beginEditing(current); revealTasks?()
        case .draftSave:
            guard let ref = input.target, let draft = editDrafts[ref] else { throw CoreTaskFailure.invalidInput }
            let command: CoreCommandSubmission?
            if case .command(_, let submitted) = input.origin { command = submitted } else { command = nil }
            guard save(draft, command: command) else { throw CoreTaskFailure.reportedFailure }
        case .draftDiscard:
            guard let ref = input.target, editDrafts[ref] != nil else { throw CoreTaskFailure.invalidInput }
            if pendingOrigin?.ownsDraft(ref) == true { throw CoreTaskFailure.unresolvedRequest }
            editDrafts.removeValue(forKey: ref)
            if editing == ref {
                editing = nil
                taskParents.clear()
            }
        case .list:
            if CoreTaskRecurrenceInput.rangeKeys.contains(where: { input.fields[$0] != nil }) {
                try recurrence.list(CoreTaskRecurrenceInput.range(input.fields)); planDayList = nil; reportListRefresh()
            } else {
                try list(planDay: input.fields["plan-day"], zone: input.fields["zone"]); recurrence.clearRange()
            }
            revealTasks?()
        case .refresh: try refresh(scope: input.listScope)
        case .more: try loadMore(scope: input.listScope)
        case .reconnect:
            guard pipelineRequest == nil, !recurrence.hasPending, !hasPendingReminder, blocksReconnect?() != true else {
                throw CorePipelineFailure.sessionChanged
            }
            guard let reconnect else { throw CoreTaskFailure.invalidInput }
            let replacement = try reconnect()
            try taskParents.replacePort(from: replacement)
            port = replacement
            recurrence.replace(replacement)
            registry.register(StandardActionCatalog.coreTaskActions(session: self))
            try refresh()
        case .resolve:
            guard pipelineRequest == nil else { throw CoreTaskFailure.unresolvedRequest }
            if recurrence.hasPending { try recurrence.recover(retry: false, session: self) }
            else if taskParents.pending != nil { try taskParents.resolve(session: self) } else { try resolve() }
        case .retry:
            guard pipelineRequest == nil else { throw CoreTaskFailure.unresolvedRequest }
            if recurrence.hasPending { try recurrence.recover(retry: true, session: self); finishCommand(input.origin); return }
            if taskParents.pending != nil {
                try taskParents.retry(session: self); finishCommand(input.origin); return
            }
            guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
            try accept(port.commit(request), recovering: true)
        case .parent, .unparent:
            guard !hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
            guard let target = input.target, operation != .parent || input.parent != nil else { throw CoreTaskFailure.invalidInput }
            try taskParents.change(target.task, to: operation == .parent ? input.parent : nil, input: input, session: self)
        case .childrenMore:
            try taskParents.loadMore(session: self)
        case .repeatRule, .pauseRepeat, .resumeRepeat, .endRepeat:
            try recurrence.change(operation, input: input, session: self)
            return
        case .create, .edit, .schedule, .reminders, .priority, .complete, .reopen, .fixRepeat:
            try executeWrite(operation, input: input)
        }
        if ![.create, .edit, .schedule, .reminders, .priority, .complete, .reopen, .parent, .unparent, .fixRepeat].contains(operation) {
            finishCommand(input.origin)
        }
    }

    private func executeWrite(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws {
        guard !hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
        if operation == .create, input.fields["repeat"] != nil { try recurrence.create(input, session: self); return }
        if let selected = input.recurrenceTarget, selected != recurrence.selection(selected.reference) {
            throw TaskPlanDayQueryError.staleCursor
        }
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
        if blocksDirtyDraft(operation, input: input), let item,
           editDrafts.values.contains(where: {
               $0.baseline.definition.reference.object == item.definition.reference.object && ($0.isDirty || $0.document.pending != nil)
           }) {
            throw CoreContentFailure.dirtyDraft
        }
        _ = try write(operation, input: input, item: item)
    }

    private func write(_ operation: CoreTaskOperation, input: CoreTaskActionInput, item: TaskAggregateSnapshot?,
                       completion: CoreTaskPipelineCompletion? = nil) throws -> CoreTaskWriteConfirmation {
        let mutation = try CoreTaskRequests.mutation(operation, fields: input.fields, item: item, library: library,
            document: input.documentSubmission, completion: completion, reminders: input.reminders, recurrence: input.recurrenceTarget)
        let request = LocalTaskRequest(reference: completion?.request ?? .init(library: library, invocation: .fresh(), request: .fresh()),
            mutation: mutation)
        if case .reminders(let edit) = mutation, let item {
            pendingOccurrenceEffect = try item.occurrence.updatingReminders(edit.reminders, context: edit.context)
        } else if case .timing(let edit) = mutation, let item {
            pendingOccurrenceEffect = try item.occurrence.updatingTiming(edit.patch, context: edit.context)
        } else if case .state(let edit) = mutation, edit.completionTarget != nil, let item {
            pendingOccurrenceEffect = try item.occurrence.applying(edit.command, context: edit.context, fact: edit.fact)
        }
        pendingRequest = request; pendingOrigin = input.origin; pendingCommand = input.commandSubmission
        pipelineRequest = completion?.request
        return try accept(port.commit(request))
    }

    func completePipelineMatch(_ hit: ContentSearchHit, context: CorePipelineContext) throws -> CoreTaskWriteConfirmation {
        guard !hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
        guard hit.kind == .task, hit.object.object.library == library, let document = hit.documentVersion else {
            throw CorePipelineFailure.staleMatch
        }
        let item: TaskAggregateSnapshot
        do { item = try readTarget(.definition(hit.object.object)) }
        catch is TaskTargetLookupError { throw CorePipelineFailure.staleMatch }
        guard item.definition.reference == hit.object, item.document.version == document else { throw CorePipelineFailure.staleMatch }
        try Task.checkCancellation()
        let completion = CoreTaskPipelineCompletion(request: .init(library: library, invocation: context.id, request: .fresh()),
            time: context.time, target: .init(definition: hit.object.revision, document: document.contentRevision))
        do { return try write(.complete, input: .init(target: item.occurrence.reference), item: item, completion: completion) }
        catch {
            if pipelineRequest == completion.request { throw CorePipelineFailure.unknown(completion.request) }
            throw error
        }
    }

    func resumePipelineWrite(_ reference: CommitRequestRef, retry: Bool) throws -> CoreTaskWriteConfirmation? {
        guard pipelineRequest == reference, let request = pendingRequest, request.reference == reference else {
            throw CorePipelineFailure.unknown(reference)
        }
        do {
            if let outcome = try port.resolve(reference) { return try accept(outcome, recovering: true) }
            return retry ? try accept(port.commit(request), recovering: true) : nil
        } catch {
            if pipelineRequest == reference { throw CorePipelineFailure.unknown(reference) }
            throw error
        }
    }

    private func blocksDirtyDraft(_ operation: CoreTaskOperation, input: CoreTaskActionInput) -> Bool {
        if operation == .schedule || operation == .priority { return true }
        if operation == .reminders, case .command = input.origin { return true }
        if operation == .edit, case .command = input.origin { return true }
        return false
    }

    private func list(planDay: String?, zone: String?) throws {
        if let planDay, let zone {
            let query: OccurrencePlanDay
            do {
                query = try .init(day: CoreRecordDates.explicitDay(planDay, validation: .storedCivilDate), zone: PlanningTimeZone(zone))
            } catch { throw CoreTaskFailure.invalidPlanDay }
            try setPlanDayList(query)
        } else {
            guard planDay == nil, zone == nil else { throw CoreTaskFailure.invalidPlanDay }
            try refreshAll()
            planDayList = nil
        }
        reportListRefresh()
    }

    func refresh(scope: CoreTaskListScope = .tasks) throws {
        if scope == .tasks, let current = recurrence.range { try recurrence.list(current.query) }
        else if scope == .tasks, let query = planDayQuery { try setPlanDayList(query) }
        else { try refreshAll() }
        reportListRefresh()
    }

    private func refreshAll() throws {
        let page = try port.listTasks(limit: 100, after: nil)
        items = page.items; next = page.next
    }

    private func reportListRefresh() {
        messageKey = hasPendingWrite ? "core.tasks.uncertain" : "core.tasks.ready"
        taskParents.refresh(editing?.task, session: self)
    }

    private func setPlanDayList(_ query: OccurrencePlanDay) throws {
        let page = try CoreTaskPlanDayRead.read(query, library: library, port: port, after: nil)
        planDayList = (query, page.items, page.next)
    }

    func prepareToClose(durableImageCommand: CoreImageEditCloseProof? = nil, libraryCloseCommand: CoreCommandSubmission? = nil,
                        durablePipelineCommand: CoreCommandSubmission? = nil) -> Bool {
        guard !hasPendingWrite else { messageKey = "core.tasks.uncertain"; return false }
        let command = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittingClose = libraryCloseCommand.map { commandBuffer.matches($0) && OrdinaryLibraryOperation.isCloseCommand($0.source) } == true
        guard createTitle.isEmpty, createBody.isEmpty, !editDrafts.values.contains(where: { $0.isDirty || $0.reminderDraft.isDirty }),
              !command.hasPrefix("/") || command == "/" || submittingClose || durablePipelineCommand.map(commandBuffer.matches) == true ||
                durableImageCommand?.matches(commandBuffer, library: library) == true else {
            messageKey = "core.tasks.unsaved"; return false
        }
        return true
    }

    private func loadMore(scope: CoreTaskListScope) throws {
        if scope == .tasks, recurrence.range != nil { try recurrence.more(); reportListRefresh(); return }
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

    private func resolve() throws {
        guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
        guard let result = try port.resolve(request.reference) else { messageKey = "core.tasks.notRecorded"; return }
        try accept(result, recovering: true)
    }

    @discardableResult private func accept(_ outcome: CommitOutcome<TaskAggregateSnapshot>, recovering: Bool = false) throws -> CoreTaskWriteConfirmation {
        let output: TaskAggregateSnapshot
        let reference: CommitRequestRef
        let changed: Bool
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            output = receipt.output; reference = receipt.request; changed = true
        case .noChange(let receipt):
            output = receipt.output; reference = receipt.request; changed = false
        case .rejected:
            if case .editor(let reference, let id, _, let document) = pendingOrigin,
               let draft = editDrafts[reference], draft.id == id { draft.document.rejected(document) }
            clearPending(); messageKey = "core.tasks.conflict"
            throw CoreTaskFailure.rejected
        case .indeterminate:
            messageKey = "core.tasks.uncertain"; throw CoreTaskFailure.unresolvedRequest
        }
        guard let request = pendingRequest, reference == request.reference, output.occurrence.reference == request.mutation.target,
              acceptsOccurrenceReceipt(output.occurrence, changed: changed), acceptsTaskOutput(output, for: request.mutation, changed: changed) else {
            messageKey = "core.tasks.uncertain"; throw CoreTaskFailure.unresolvedRequest
        }
        // 恢复的回执可早于当前正文；它只能确认原操作，不能提供现时的表格顺序。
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
        pendingRequest = nil; pendingOrigin = nil; pendingCommand = nil; pendingOccurrenceEffect = nil; pipelineRequest = nil
    }

    private func finishDraft(after output: TaskAggregateSnapshot, deferEditorRefresh: Bool) throws {
        switch pendingOrigin {
        case .composer(let title, let body):
            if createTitle.utf8.elementsEqual(title.utf8), createBody.utf8.elementsEqual(body.utf8) {
                createTitle = ""; createBody = ""
            }
        case .editor(let reference, let id, let title, let document):
            guard let draft = editDrafts[reference], draft.id == id else { return }
            try draft.acknowledge(output, submission: document)
            if draft.title.utf8.elementsEqual(title.utf8) { draft.title = output.definition.title }
            if !draft.isDirty, !draft.reminderDraft.isDirty {
                editDrafts.removeValue(forKey: reference)
                if editing == reference { editing = nil }
            }
        case .reminder(let submitted):
            editDrafts[submitted.occurrence]?.reminderDraft.acknowledge(submitted)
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
        if let draft = editDrafts[reference], !draft.isDirty, draft.document.pending == nil, draft.baseline != output {
            editDrafts[reference] = CoreTaskEditDraft(output, reminderDraft: draft.reminderDraft)
        }
    }

    private func finishCommand(_ origin: CoreTaskDraftOrigin?) {
        if case .command(_, let submission) = origin, let submission { commandBuffer.acknowledge(submission) }
    }
}

enum CoreTaskFailure: Error {
    case invalidInput, invalidTiming, invalidReminders, invalidPlanDay, invalidRecurrence, unresolvedRequest, rejected, reportedFailure
}
