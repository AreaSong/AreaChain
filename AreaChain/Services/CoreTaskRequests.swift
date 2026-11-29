import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 同一请求工厂供按钮和声明绑定后的命令调用；不复制领域状态转换或正文编辑规则。
enum CoreTaskRequests {
    static func mutation(_ operation: CoreTaskOperation, fields: [String: String], item: TaskAggregateSnapshot?, library: LibraryID,
                         document: CoreDocumentSubmission? = nil, completion: CoreTaskPipelineCompletion? = nil,
                         reminders: [Instant]? = nil, recurrence: TaskRecurrenceSelection? = nil) throws -> LocalTaskMutation {
        if operation == .create { return .create(try create(fields, library: library, reminders: reminders ?? [])) }
        if let recurrence {
            guard item == nil, completion == nil else { throw CoreTaskFailure.invalidRecurrence }
            let context = OccurrenceEditContext(expectedRevision: .fresh(), newRevision: .fresh())
            if operation == .reminders {
                guard fields["clear"] == nil, let reminders, !reminders.isEmpty else { throw CoreTaskFailure.invalidReminders }
                return .reminders(.init(reference: recurrence.reference, context: context, reminders: reminders, recurrenceTarget: recurrence))
            }
            if operation == .schedule || operation == .fixRepeat {
                let patch = operation == .schedule ? try CoreTaskTimingInput.patch(fields) : OccurrenceTimingPatch()
                return .timing(.init(reference: recurrence.reference, patch: patch, context: context,
                    recurrenceTarget: recurrence, fixesRecurrence: operation == .fixRepeat))
            }
            guard let command = operation.occurrenceCommand, command != .reopen else { throw CoreTaskFailure.invalidRecurrence }
            let now = try Instant(Date())
            return .state(.init(reference: recurrence.reference, command: command,
                context: context,
                fact: .init(occurredAt: .known(now), recordedAt: now, source: .user), recurrenceTarget: recurrence))
        }
        guard let item else { throw CoreTaskFailure.invalidInput }
        if operation == .edit { return .edit(try edit(fields, item: item, document: document)) }
        if operation == .priority {
            guard let raw = fields["priority"], let priority = TaskPriority(rawValue: raw) else { throw CoreTaskFailure.invalidInput }
            return .priority(.init(reference: item.occurrence.reference, expectedDefinition: item.definition.reference.revision,
                newDefinition: .fresh(), priority: priority))
        }
        if operation == .reminders {
            let clearing = fields["clear"] == "true"
            guard clearing != (reminders != nil) else { throw CoreTaskFailure.invalidReminders }
            return .reminders(.init(reference: item.occurrence.reference,
                context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()), reminders: reminders ?? []))
        }
        if operation == .schedule {
            let patch = try CoreTaskTimingInput.patch(fields)
            guard patch != OccurrenceTimingPatch() else { throw CoreTaskFailure.invalidTiming }
            return .timing(.init(reference: item.occurrence.reference, patch: patch,
                context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh())))
        }
        guard let command = operation.occurrenceCommand else { throw CoreTaskFailure.invalidInput }
        let now = try completion?.time ?? Instant(Date())
        return .state(.init(reference: item.occurrence.reference, command: command,
            context: .init(expectedRevision: item.occurrence.revision, newRevision: .fresh()),
            fact: .init(occurredAt: .known(now), recordedAt: now, source: .user), completionTarget: completion?.target))
    }

    private static func create(_ fields: [String: String], library: LibraryID, reminders: [Instant]) throws -> TaskAggregateSnapshot {
        guard !fields.keys.contains(where: { $0.hasPrefix("repeat") }) else { throw CoreTaskFailure.invalidRecurrence }
        let (definition, document) = try draftDefinition(fields, library: library, kind: .oneTime)
        let timing = try CoreTaskTimingInput.patch(fields).applying(to: OccurrenceTiming(reminders: reminders))
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: timing)
        return try .init(definition: definition, occurrence: occurrence, document: document)
    }

    static func draftDefinition(_ fields: [String: String], library: LibraryID, kind: TaskDefinition.Kind) throws -> (TaskDefinition, ContentDocument) {
        guard let title = fields["title"] else { throw CoreTaskFailure.invalidInput }
        let object = ObjectRef(library: library, object: .fresh())
        guard let priority = TaskPriority(rawValue: fields["priority"] ?? TaskPriority.unmarked.rawValue) else {
            throw CoreTaskFailure.invalidInput
        }
        let skips = fields["allow-skip"] ?? "false"
        guard skips == "true" || skips == "false" else { throw CoreTaskFailure.invalidInput }
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: title, kind: kind,
            allowsSkipping: skips == "true", priority: priority)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try ContentBlock(id: .fresh(), content: .paragraph(fields["body"] ?? ""))])
        return (definition, document)
    }

    private static func edit(_ fields: [String: String], item: TaskAggregateSnapshot,
                             document: CoreDocumentSubmission?) throws -> TaskAggregateEdit {
        guard let title = fields["title"] else { throw CoreTaskFailure.invalidInput }
        let edits: [DocumentEdit]
        let context: DocumentEditContext
        if let document {
            guard document.baseline == item.document else { throw CoreTaskFailure.invalidInput }
            edits = document.edits; context = document.context
        } else {
            edits = try fields["body"].map { try CorePlainTextDocumentInput.edits($0, in: item.document) } ?? []
            context = .init(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh())
        }
        return .init(reference: item.occurrence.reference, title: title,
            expectedDefinition: item.definition.reference.revision, newDefinition: .fresh(),
            documentContext: context,
            documentEdits: edits)
    }
}

extension LocalTaskMutation {
    func savingMessage(refreshed: Bool, changed: Bool) -> String {
        switch self {
        case .reminders:
            if !changed { return "core.task.reminders.unchanged" }
        case .create(let task) where !task.occurrence.timing.reminders.isEmpty: break
        default: return refreshed ? "core.tasks.saved" : "core.tasks.savedRefreshFailed"
        }
        return refreshed ? "core.task.reminders.saved" : "core.task.reminders.savedRefreshFailed"
    }

    var changesPriority: Bool { if case .priority = self { return true }; return false }
}

extension CoreTaskSession {
    @discardableResult
    func changePriority(_ priority: TaskPriority, from ticket: CoreTaskDetailTicket) -> Bool {
        let baseline = ticket.snapshot
        guard let draft = ticket.currentDraft(in: self),
              draft.baseline.definition.reference == baseline.definition.reference else { return false }
        return invoke(.priority, input: .init(fields: ["priority": priority.rawValue],
            target: baseline.occurrence.reference, snapshot: baseline))
    }

    func acceptsTaskOutput(_ output: TaskAggregateSnapshot, for mutation: LocalTaskMutation, changed: Bool) -> Bool {
        switch mutation {
        case .create(let original): return changed && output == original
        case .priority(let edit):
            return output.definition.priority == edit.priority &&
                output.definition.reference.revision == (changed ? edit.newDefinition : edit.expectedDefinition)
        case .state(let edit):
            if let recurrence = edit.recurrenceTarget {
                let occurrence = output.occurrence
                let resultingState = try? edit.command.resultingState(from: .pending, allowsSkipping: occurrence.allowsSkipping)
                return changed && recurrence.matchesOrigin(of: occurrence) && occurrence.state == resultingState
                    && occurrence.state != .pending && occurrence.revision == edit.context.newRevision && occurrence.facts.count == 1
                    && occurrence.facts.first?.command == edit.command && occurrence.facts.first?.time == edit.fact
                    && output.occurrence.timing == .init(plan: recurrence.slot.plan)
                    && output.occurrence.recurrence?.manuallyAdjusted == false && output.occurrence.recurrence?.explicitlyFixed == false
            }
            guard let target = edit.completionTarget else { return true }
            return output.definition.reference.revision == target.definition && output.document.revision == target.document &&
                output.occurrence.state == .completed
        case .timing(let edit) where edit.recurrenceTarget != nil:
            guard let selected = edit.recurrenceTarget else { return false }
            return changed && output.occurrence.state == .pending && output.occurrence.facts.isEmpty
                && selected.matchesOrigin(of: output.occurrence) && output.occurrence.revision == edit.context.newRevision
                && output.occurrence.recurrence?.explicitlyFixed == edit.fixesRecurrence
                && output.occurrence.recurrence?.manuallyAdjusted == !edit.fixesRecurrence
                && output.occurrence.timing == edit.patch.applying(to: .init(plan: selected.slot.plan))
        case .reminders(let edit) where edit.recurrenceTarget != nil:
            guard let selected = edit.recurrenceTarget else { return false }
            return changed && output.occurrence.state == .pending && output.occurrence.facts.isEmpty
                && selected.matchesOrigin(of: output.occurrence) && output.occurrence.revision == edit.context.newRevision
                && output.occurrence.recurrence?.manuallyAdjusted == true && output.occurrence.recurrence?.explicitlyFixed == false
                && output.occurrence.timing == .init(plan: selected.slot.plan, reminders: edit.reminders)
        default: return true
        }
    }

    func allowsPriorityHistory(_ object: ObjectRef) -> Bool {
        !hasPendingWrite && !definitions.hasDirtyDraft(object)
    }

    func handleDerivedReadOnly(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws -> Bool {
        if operation == .reminders { return try handleEmptyDerivedReminderClear(input) }
        guard operation == .reopen, let selection = input.recurrenceTarget else { return false }
        try recurrence.check(selection)
        if let command = input.origin?.commandSubmission { commandBuffer.acknowledge(command) }
        reportFeedback("core.task.reopen.alreadyPending")
        return true
    }

}

extension TaskPriority {
    var labelKey: String {
        switch self {
        case .importantAndUrgent: "quadrant.iu"
        case .important: "quadrant.i"
        case .urgent: "quadrant.u"
        case .unmarked: "quadrant.rest"
        }
    }
}

extension CoreTaskSession {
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
}
