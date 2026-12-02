import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreTaskReminderSubmission {
    let occurrence: OccurrenceRef
    let draft: UUID
    let generation: UUID
}

struct CoreTaskReminderPresentation {
    let title: String
    let plan: OccurrencePlan
    let lifecycleRevision: ObjectRevision?

    init(title: String, plan: OccurrencePlan, lifecycleRevision: ObjectRevision? = nil) {
        self.title = title
        self.plan = plan
        self.lifecycleRevision = lifecycleRevision
    }
}

@MainActor @Observable
final class CoreTaskReminderDraft {
    let id = UUID()
    private(set) var generation = UUID()
    var lifecycleHeld = false
    var text = "" { didSet { generation = UUID() } }
    @ObservationIgnored var presentation: CoreTaskReminderPresentation?
    var isDirty: Bool { !text.isEmpty }

    func conflicts(with current: CoreTaskReminderPresentation) -> Bool {
        lifecycleHeld || (isDirty && presentation.map { $0.lifecycleRevision != current.lifecycleRevision } == true)
    }

    func acknowledge(_ submitted: CoreTaskReminderSubmission) {
        if submitted.draft == id, submitted.generation == generation {
            text = ""
            lifecycleHeld = false
        }
    }
}

@MainActor struct CoreTaskReminderDiscardTicket {
    let reference: OccurrenceRef
    private let draft: UUID
    private let inputGeneration: UUID
    private let port: UUID
    private let navigation: WorkspaceNavigation?
    private let page: UUID?
    private let range: UUID?

    init(reference: OccurrenceRef, draft: CoreTaskReminderDraft, session: CoreTaskSession, navigation: WorkspaceNavigation? = nil,
         mustBeDetached: Bool = false) {
        self.reference = reference
        self.draft = draft.id; inputGeneration = draft.generation; port = session.documentPortGeneration
        self.navigation = navigation; page = navigation?.tabGeneration
        range = mustBeDetached ? session.recurrence.rangeGeneration : nil
    }

    func matches(_ entry: CoreTaskReminderDraft, in session: CoreTaskSession) -> Bool {
        entry.id == draft && entry.generation == inputGeneration && entry.isDirty &&
            session.documentPortGeneration == port && navigation?.tabGeneration == page &&
            (range.map { $0 == session.recurrence.rangeGeneration && session.detachedReminderDrafts.contains(reference) } ?? true)
    }
}

enum CoreTaskReminderChange {
    case add(generation: UUID)
    case remove(index: Int)
    case clear
}

@MainActor struct CoreTaskRangeTicket {
    let item: TaskRecurrencePlanItem
    private let range: UUID
    private let port: UUID
    private let navigation: WorkspaceNavigation?
    private let page: UUID?
    private let inRange: Bool
    private let filterGeneration: UUID
    private let filter: TaskListFilter
    private let evidence: TaskListFilterEvidence?

    init(_ item: TaskRecurrencePlanItem, in session: CoreTaskSession, navigation: WorkspaceNavigation?, inRange: Bool = true) {
        self.item = item
        range = session.recurrence.rangeGeneration
        port = session.documentPortGeneration
        self.navigation = navigation
        page = navigation?.tabGeneration
        self.inRange = inRange
        filterGeneration = session.taskFilters.generation
        filter = session.taskFilters.value(for: .allItems)
        evidence = session.taskFilterEvidence(from: .tab(.allItems))
    }

    func matches(in session: CoreTaskSession) -> Bool {
        guard session.documentEditingAvailable, session.documentPortGeneration == port, navigation?.tabGeneration == page,
              filterGeneration == session.taskFilters.generation, evidence == session.taskFilterEvidence(from: .tab(.allItems)) else { return false }
        if inRange { return session.recurrence.rangeGeneration == range && session.recurrence.item(item.reference) == item }
        guard session.recurrence.range == nil, case .recorded(let snapshot) = item else { return false }
        return session.visibleItems.contains(snapshot)
    }

    func qualify(_ input: inout CoreTaskActionInput, in session: CoreTaskSession) -> Bool {
        guard matches(in: session) else { return false }
        do {
            if !filter.isActive, session.usesTaskCatalog {
                guard let evidence, let reader = session.port as? any TaskMixedListPersistencePort else {
                    throw TaskPlanDayQueryError.staleCursor
                }
                try reader.verifyTaskListFilter(evidence)
            }
            input.filterSelection = try session.captureTaskListSelection(item.reference, evidence: evidence, filter: filter)
            return true
        }
        catch { session.reportFeedback("core.task.list.refreshNeeded"); return false }
    }
}

@MainActor enum CoreTaskReminderTicket {
    case detail(CoreTaskDetailTicket)
    case range(CoreTaskRangeTicket)

    var reference: OccurrenceRef {
        switch self {
        case .detail(let ticket): ticket.snapshot.occurrence.reference
        case .range(let ticket): ticket.item.reference
        }
    }

    var reminders: [Instant] {
        switch self {
        case .detail(let ticket): ticket.snapshot.occurrence.timing.reminders
        case .range(let ticket):
            if case .recorded(let value) = ticket.item { value.occurrence.timing.reminders } else { [] }
        }
    }

    var presentation: CoreTaskReminderPresentation {
        switch self {
        case .detail(let ticket): Self.presentation(ticket.snapshot)
        case .range(let ticket):
            Self.presentation(ticket.item)
        }
    }

    static func presentation(_ item: TaskRecurrencePlanItem) -> CoreTaskReminderPresentation {
        switch item {
        case .recorded(let snapshot): presentation(snapshot)
        case .derived(let definition, let selection):
            .init(title: definition.title, plan: selection.slot.plan, lifecycleRevision: selection.lifecycleRevision)
        }
    }

    private static func presentation(_ snapshot: TaskAggregateSnapshot) -> CoreTaskReminderPresentation {
        .init(title: snapshot.definition.title, plan: snapshot.occurrence.recurrence?.origin.plan ?? snapshot.occurrence.timing.plan,
            lifecycleRevision: snapshot.definition.lifecycle?.revision)
    }

    func input(in session: CoreTaskSession) -> CoreTaskActionInput? {
        guard !session.hasPendingWrite, !session.definitions.hasDirtyDraft(reference.task),
              session.reminderDrafts[reference]?.conflicts(with: presentation) != true else { return nil }
        switch self {
        case .detail(let ticket):
            guard let draft = ticket.currentDraft(in: session), draft.baseline.occurrence == ticket.snapshot.occurrence,
                  !draft.isDirty, draft.document.pending == nil else { return nil }
            return .init(target: reference, snapshot: ticket.snapshot)
        case .range(let ticket):
            guard ticket.matches(in: session) else { return nil }
            switch ticket.item {
            case .recorded(let snapshot): return .init(target: reference, snapshot: snapshot)
            case .derived(_, let selection): return .init(target: reference, recurrenceTarget: selection)
            }
        }
    }
}

extension CoreTaskSession {
    func reminderDraft(for reference: OccurrenceRef, showing source: CoreTaskReminderPresentation? = nil) -> CoreTaskReminderDraft {
        if let draft = reminderDrafts[reference] {
            if !draft.lifecycleHeld, !draft.isDirty || draft.presentation == nil { draft.presentation = source ?? draft.presentation }
            return draft
        }
        let draft = CoreTaskReminderDraft()
        draft.presentation = source
        reminderDrafts[reference] = draft
        return draft
    }

    func checkVisibleReminderLifecycles() {
        guard !hasPendingWrite, let range = recurrence.range else { return }
        for item in range.items + range.unresolved {
            if let draft = reminderDrafts[item.reference], draft.conflicts(with: CoreTaskReminderTicket.presentation(item)) {
                draft.lifecycleHeld = true
            }
        }
    }

    var detachedReminderDrafts: [OccurrenceRef] {
        let active = editing, range = recurrence.range
        let shown = Set(((range?.items ?? []) + (range?.unresolved ?? [])).map(\.reference))
        return reminderDrafts.keys.filter { reference in
            guard let draft = reminderDrafts[reference], draft.isDirty else { return false }
            return draft.lifecycleHeld || (active != reference && !shown.contains(reference))
        }
        .sorted { $0.occurrence.rawValue.uuidString < $1.occurrence.rawValue.uuidString }
    }

    func discardReminderDraft(_ ticket: CoreTaskReminderDiscardTicket) throws {
        guard let draft = reminderDrafts[ticket.reference], ticket.matches(draft, in: self) else { throw CoreTaskFailure.invalidInput }
        if hasPendingReminder, pendingRequest?.mutation.target == ticket.reference { throw CoreTaskFailure.unresolvedRequest }
        draft.text = ""
        draft.lifecycleHeld = false
        if editDrafts[ticket.reference] == nil { reminderDrafts.removeValue(forKey: ticket.reference) }
    }

    var hasPendingReminder: Bool {
        if case .reminders? = pendingRequest?.mutation { return true }
        return false
    }

    @discardableResult
    func changeReminders(_ change: CoreTaskReminderChange, from ticket: CoreTaskDetailTicket) -> Bool {
        changeReminders(change, from: .detail(ticket))
    }

    @discardableResult
    func changeReminders(_ change: CoreTaskReminderChange, from ticket: CoreTaskReminderTicket) -> Bool {
        guard var input = ticket.input(in: self) else { return false }
        if case .range(let source) = ticket, !source.qualify(&input, in: self) { return false }
        var reminders = ticket.reminders
        switch change {
        case .add(let generation):
            let reminderDraft = reminderDraft(for: ticket.reference)
            guard generation == reminderDraft.generation else { return false }
            guard let value = try? CoreTaskTimingInput.instant(reminderDraft.text) else {
                reportFeedback("core.task.reminders.invalid")
                return false
            }
            reminders.append(value)
            input.origin = .reminder(.init(occurrence: ticket.reference, draft: reminderDraft.id, generation: generation))
        case .remove(let index):
            guard reminders.indices.contains(index) else { return false }
            reminders.remove(at: index)
        case .clear:
            input.fields["clear"] = "true"
            return invoke(.reminders, input: input)
        }
        input.reminders = reminders
        return invoke(.reminders, input: input)
    }

    func handleEmptyDerivedReminderClear(_ input: CoreTaskActionInput) throws -> Bool {
        guard let selection = input.recurrenceTarget, input.fields["clear"] == "true", input.reminders == nil else { return false }
        try recurrence.check(selection)
        if let command = input.origin?.commandSubmission { commandBuffer.acknowledge(command) }
        reportFeedback("core.task.reminders.unchanged")
        return true
    }
}
