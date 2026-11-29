import Domain
import SwiftUI

struct CoreTaskPriorityControls: View {
    let session: CoreTaskSession
    let shared: CoreTaskSharedDraft
    let execution: CoreTaskEditDraft?
    var navigation: WorkspaceNavigation?

    init(session: CoreTaskSession, draft: CoreTaskEditDraft, navigation: WorkspaceNavigation? = nil) {
        self.init(session: session, shared: draft.shared, execution: draft, navigation: navigation)
    }

    init(session: CoreTaskSession, shared: CoreTaskSharedDraft, execution: CoreTaskEditDraft?, navigation: WorkspaceNavigation?) {
        self.session = session; self.shared = shared; self.execution = execution; self.navigation = navigation
    }

    var body: some View {
        let ticket = CoreTaskSharedTicket(shared, in: session, navigation: navigation)
        let executionTicket = execution.map { CoreTaskDetailTicket($0, in: session, navigation: navigation) }
        let priority = ticket.content.definition.priority
        HStack(spacing: DaybookSpacing.sm) {
            button("core.task.priority.important", selected: priority.isImportant,
                   candidate: .init(isImportant: !priority.isImportant, isUrgent: priority.isUrgent),
                   ticket: ticket, execution: executionTicket)
            button("core.task.priority.urgent", selected: priority.isUrgent,
                   candidate: .init(isImportant: priority.isImportant, isUrgent: !priority.isUrgent),
                   ticket: ticket, execution: executionTicket)
        }
        .disabled(session.hasPendingWrite || shared.isDirty || shared.document.pending != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.priority.controls")
    }

    private func button(_ key: String, selected: Bool, candidate: TaskPriority,
                        ticket: CoreTaskSharedTicket, execution: CoreTaskDetailTicket?) -> some View {
        Button {
            guard ticket.matches(in: session) else { return }
            if let execution, ticket.content.definition.kind == .oneTime {
                session.changePriority(candidate, from: execution)
            } else {
                session.invoke(.priority, input: .init(fields: ["priority": candidate.rawValue], definitionContent: ticket.content))
            }
        } label: {
            Label(LocalizedStringKey(key), systemImage: selected ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(DaybookButtonStyle(selected ? .active : .quiet, size: .compact))
        .accessibilityValue(Text(selected ? "core.task.priority.marked" : "core.task.priority.unmarked"))
        .accessibilityIdentifier(key)
    }
}
