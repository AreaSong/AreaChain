import Domain
import SwiftUI

struct CoreTaskParentDetails: View {
    let session: CoreTaskSession

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if let relations = session.taskParents.relations {
                let ticket = session.taskParents.ticket(for: relations.assignment, session: session)
                HStack(spacing: DaybookSpacing.sm) {
                    Text("core.task.parent.label")
                    if let parent = relations.parent { related(parent, from: ticket) }
                    else if relations.hasRecycledParent { Text("core.task.parent.recycled") }
                    else { Text("core.task.parent.none") }
                }
                if !relations.children.isEmpty {
                    Text("core.task.parent.children")
                    ForEach(relations.children, id: \.reference.object) { related($0, from: ticket) }
                    if relations.next != nil {
                        Button("core.task.children-more") {
                            guard session.taskParents.matches(ticket, session: session) else { return }
                            session.invoke(.childrenMore)
                        }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                }
                groupButton
            } else {
                Text("core.task.parent.readFailed")
            }
        }
        .font(DaybookType.caption)
        .foregroundStyle(DaybookPalette.text.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.parent.details")
    }

    @ViewBuilder private var groupButton: some View {
        if let draft = session.activeEditDraft, draft.baseline.definition.kind == .oneTime,
           let action = session.registry.action(for: CoreTaskGroupAction.actionID) as? CoreTaskGroupAction {
            let snapshot = draft.baseline
            let editor = session.editorSelectionGeneration
            let port = session.documentPortGeneration
            Button("core.task.complete-group") {
                _ = action.invoke(.init(beforeLifecycleAction: {
                    guard session.editorSelectionGeneration == editor, session.documentPortGeneration == port,
                          session.activeEditDraft?.baseline == snapshot else { throw CoreTaskFailure.invalidInput }
                }, target: snapshot.occurrence.reference, snapshot: snapshot))
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .disabled(session.hasPendingWrite || session.taskGroup.isBusy)
            .accessibilityIdentifier("core.task.complete-group")
        }
    }

    private func related(_ definition: TaskDefinition, from ticket: CoreTaskParentSession.RelationshipTicket) -> some View {
        Button {
            session.taskParents.open(definition.reference.object, from: ticket, session: session)
        } label: {
            Text(verbatim: definition.title).lineLimit(1)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier("core.task.parent.open." + definition.reference.object.object.rawValue.uuidString)
    }
}
