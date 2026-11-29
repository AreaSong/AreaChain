import Domain
import SwiftUI

struct CoreTaskPriorityControls: View {
    let session: CoreTaskSession
    let draft: CoreTaskEditDraft
    var navigation: WorkspaceNavigation?

    var body: some View {
        let ticket = CoreTaskDetailTicket(draft, in: session, navigation: navigation)
        let priority = ticket.snapshot.definition.priority
        HStack(spacing: DaybookSpacing.sm) {
            button("core.task.priority.important", selected: priority.isImportant,
                   candidate: .init(isImportant: !priority.isImportant, isUrgent: priority.isUrgent),
                   ticket: ticket)
            button("core.task.priority.urgent", selected: priority.isUrgent,
                   candidate: .init(isImportant: priority.isImportant, isUrgent: !priority.isUrgent),
                   ticket: ticket)
        }
        .disabled(session.hasPendingWrite || draft.isDirty || draft.document.pending != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.priority.controls")
    }

    private func button(_ key: String, selected: Bool, candidate: TaskPriority,
                        ticket: CoreTaskDetailTicket) -> some View {
        Button {
            session.changePriority(candidate, from: ticket)
        } label: {
            Label(LocalizedStringKey(key), systemImage: selected ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(DaybookButtonStyle(selected ? .active : .quiet, size: .compact))
        .accessibilityValue(Text(selected ? "core.task.priority.marked" : "core.task.priority.unmarked"))
        .accessibilityIdentifier(key)
    }
}
