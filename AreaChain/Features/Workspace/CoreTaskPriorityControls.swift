import ApplicationCore
import Domain
import SwiftUI

struct CoreTaskPriorityControls: View {
    let session: CoreTaskSession
    let draft: CoreTaskEditDraft

    var body: some View {
        let baseline = draft.baseline
        let priority = baseline.definition.priority
        let id = draft.id
        HStack(spacing: DaybookSpacing.sm) {
            button("core.task.priority.important", selected: priority.isImportant,
                   candidate: .init(isImportant: !priority.isImportant, isUrgent: priority.isUrgent),
                   baseline: baseline, id: id)
            button("core.task.priority.urgent", selected: priority.isUrgent,
                   candidate: .init(isImportant: priority.isImportant, isUrgent: !priority.isUrgent),
                   baseline: baseline, id: id)
        }
        .disabled(session.hasPendingWrite || draft.isDirty || draft.document.pending != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.priority.controls")
    }

    private func button(_ key: String, selected: Bool, candidate: TaskPriority,
                        baseline: TaskAggregateSnapshot, id: UUID) -> some View {
        Button {
            guard let active = session.activeEditDraft, active.id == id, active.baseline.definition.reference == baseline.definition.reference else {
                return
            }
            session.invoke(.priority, input: .init(fields: ["priority": candidate.rawValue],
                target: baseline.occurrence.reference, snapshot: baseline))
        } label: {
            Label(LocalizedStringKey(key), systemImage: selected ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(DaybookButtonStyle(selected ? .active : .quiet, size: .compact))
        .accessibilityValue(Text(selected ? "core.task.priority.marked" : "core.task.priority.unmarked"))
        .accessibilityIdentifier(key)
    }
}
