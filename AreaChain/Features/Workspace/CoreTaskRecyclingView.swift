import ApplicationCore
import SwiftUI

struct CoreTaskRecycleScopes: View {
    let session: CoreTaskSession

    var body: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Button("core.task.list.all") { session.invoke(.list) }
                .buttonStyle(DaybookButtonStyle(session.recycling.showingRecycled ? .quiet : .active, size: .compact))
                .accessibilityIdentifier("core.task.scope.active")
            Button("core.task.recycled-list") { session.invoke(.recycledList) }
                .buttonStyle(DaybookButtonStyle(session.recycling.showingRecycled ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("core.task.scope.recycled")
        }
    }
}

struct CoreTaskRecycledRows: View {
    let session: CoreTaskSession
    let navigation: WorkspaceNavigation?

    var body: some View {
        let ticket = CoreTaskRecycledRowsTicket(scope: session.recycling.scopeRevision, port: session.documentPortGeneration,
            tab: navigation?.tabGeneration)
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if session.recycling.items.isEmpty {
                DaybookEmptyState(title: "core.task.recycled.empty", compact: true, alignment: .leading)
            }
            ForEach(session.recycling.items, id: \.definition.reference.object) { item in
                HStack {
                    Text(verbatim: item.definition.title).font(DaybookType.body)
                    Spacer()
                    Button("core.task.inspect-recycled") { invoke(.inspectRecycled, item, ticket: ticket) }
                        .accessibilityIdentifier("core.task.inspect-recycled")
                    Button("core.task.restore") { invoke(.restore, item, ticket: ticket) }
                        .accessibilityIdentifier("core.task.restore")
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("core.task.recycled.item")
            }
            if session.recycling.next != nil {
                Button("core.task.recycled-more") {
                    guard isCurrent(ticket) else { return }
                    session.invoke(.recycledMore)
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }

    }

    private func isCurrent(_ ticket: CoreTaskRecycledRowsTicket) -> Bool {
        session.recycling.showingRecycled && session.recycling.scopeRevision == ticket.scope &&
            session.documentPortGeneration == ticket.port && navigation?.tabGeneration == ticket.tab
    }

    private func invoke(_ operation: CoreTaskOperation, _ item: TaskDefinitionPage.Candidate, ticket: CoreTaskRecycledRowsTicket) {
        guard isCurrent(ticket), session.recycling.items.contains(item) else { return }
        session.invoke(operation, input: .init(expectedDefinition: item.definition.reference))
    }
}

private struct CoreTaskRecycledRowsTicket {
    let scope: UUID
    let port: UUID
    let tab: UUID?
}

struct CoreTaskRetainedDrafts: View {
    let session: CoreTaskSession
    let workspace: CoreWorkspaceSession?

    var body: some View {
        ForEach(session.recycling.held.sorted(by: { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }), id: \.self) { object in
            if let draft = session.definitions.drafts[object] {
                let ticket = CoreTaskRetainedDraftTicket(id: draft.id, generation: draft.generation, port: session.documentPortGeneration)
                let tab = workspace?.navigation.tabGeneration
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text("core.task.recycled.heldDraft").font(DaybookType.body)
                    Text(verbatim: draft.title).font(DaybookType.body)
                    if let raw = draft.rejectedPlainText { Text(verbatim: raw).textSelection(.enabled) }
                    if let workspace {
                        CoreDocumentEditor(editor: draft.document, actions: workspace.documentActions(draft.document, save: {}, discard: {}),
                            readOnly: true, allowsLocationOpen: false, showsBlockControls: false)
                    }
                    Button("content.draft.discard") {
                        guard workspace?.navigation.tabGeneration == tab else { return }
                        session.invoke(.draftDiscard, input: .init(definitionDraft: object, retainedDraft: ticket))
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.task.held-draft.discard")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("core.task.held-draft")
            }
        }
    }
}
