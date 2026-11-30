import Domain
import SwiftUI

struct CoreTaskParentDetails: View {
    let session: CoreTaskSession

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if let relations = session.taskParents.relations {
                HStack(spacing: DaybookSpacing.sm) {
                    Text("core.task.parent.label")
                    if let parent = relations.parent { related(parent) }
                    else if relations.hasRecycledParent { Text("core.task.parent.recycled") }
                    else { Text("core.task.parent.none") }
                }
                if !relations.children.isEmpty {
                    Text("core.task.parent.children")
                    ForEach(relations.children, id: \.reference.object) { related($0) }
                    if relations.next != nil {
                        Button("core.task.children-more") { session.invoke(.childrenMore) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                }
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

    private func related(_ definition: TaskDefinition) -> some View {
        Button {
            session.taskParents.open(definition.reference.object, session: session)
        } label: {
            Text(verbatim: definition.title).lineLimit(1)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier("core.task.parent.open." + definition.reference.object.object.rawValue.uuidString)
    }
}
