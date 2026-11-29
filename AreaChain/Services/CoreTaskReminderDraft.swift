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

@MainActor @Observable
final class CoreTaskReminderDraft {
    let id = UUID()
    private(set) var generation = UUID()
    var text = "" { didSet { generation = UUID() } }
    var isDirty: Bool { !text.isEmpty }

    func acknowledge(_ submitted: CoreTaskReminderSubmission) {
        if submitted.draft == id, submitted.generation == generation { text = "" }
    }
}

struct CoreTaskReminderTicket {
    let snapshot: TaskAggregateSnapshot
    let draft: UUID
    let selection: UUID
    let port: UUID
    let navigation: WorkspaceNavigation?
    let page: UUID?

    @MainActor init(_ draft: CoreTaskEditDraft, in session: CoreTaskSession, navigation: WorkspaceNavigation? = nil) {
        snapshot = draft.baseline
        self.draft = draft.id
        selection = session.editorSelectionGeneration
        port = session.documentPortGeneration
        self.navigation = navigation
        page = navigation?.tabGeneration
    }
}

enum CoreTaskReminderChange {
    case add(generation: UUID)
    case remove(index: Int)
    case clear
}

extension CoreTaskSession {
    var hasPendingReminder: Bool {
        if case .reminders? = pendingRequest?.mutation { return true }
        return false
    }

    @discardableResult
    func changeReminders(_ change: CoreTaskReminderChange, from ticket: CoreTaskReminderTicket) -> Bool {
        guard let draft = activeEditDraft, draft.id == ticket.draft, editorSelectionGeneration == ticket.selection,
              documentPortGeneration == ticket.port, ticket.navigation?.tabGeneration == ticket.page,
              draft.baseline.occurrence == ticket.snapshot.occurrence,
              !draft.isDirty, draft.document.pending == nil else { return false }
        let occurrence = ticket.snapshot.occurrence
        var input = CoreTaskActionInput(target: occurrence.reference, snapshot: ticket.snapshot)
        var reminders = occurrence.timing.reminders
        switch change {
        case .add(let generation):
            let reminderDraft = draft.reminderDraft
            guard generation == reminderDraft.generation else { return false }
            guard let value = try? CoreTaskTimingInput.instant(reminderDraft.text) else {
                reportFeedback("core.task.reminders.invalid")
                return false
            }
            reminders.append(value)
            input.origin = .reminder(.init(occurrence: occurrence.reference, draft: reminderDraft.id, generation: generation))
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
}
