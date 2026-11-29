import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreCollectionParentDetails: View {
    let workspace: CoreWorkspaceSession
    let collections: CoreCollectionsSession
    @Bindable var parents: CoreCollectionParents
    let draft: CoreCollectionEditDraft
    @Environment(\.locale) private var locale
    @State private var parentFocused = false

    private var object: ObjectRef { draft.baseline.reference.object }
    private var canAct: Bool { parents.work == nil && collections.work == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "collections.parent.title", icon: "folder")
            if let relations = parents.relations, relations.assignment.child == object {
                let scope = CoreCollectionParentObservation(child: relations.owner.reference, graph: relations.assignment.revision, draft: draft.id)
                parentHeading(relations, scope: scope)
                parentField(scope)
                children(relations, scope: scope)
            }
            HStack {
                button(.hierarchy)
                button(.history)
            }
            if parents.historyOwner == object, let history = parents.history {
                CoreCollectionParentHistoryRows(workspace: workspace, owner: object, history: history, parents: parents, busy: !canAct)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collections.parent.details")
    }

    private func parentHeading(_ relations: CollectionParentRelations, scope: CoreCollectionParentObservation) -> some View {
        HStack(spacing: DaybookSpacing.sm) {
            Text("collections.parent.label").font(DaybookType.caption)
            if let parent = relations.parent {
                if parent.isDeleted {
                    VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                        Text(verbatim: parent.title)
                        Text("collections.parent.recycled").font(DaybookType.caption)
                    }.accessibilityIdentifier("collections.parent.recycled")
                } else {
                    Button {
                        invoke(.openParent, seen: scope, destination: parent.reference)
                    } label: {
                        Text(verbatim: parent.title).lineLimit(2)
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .disabled(!canAct)
                    .accessibilityIdentifier("collection.open-parent")
                }
                Spacer(minLength: DaybookSpacing.xs)
                button(.detach, seen: scope).disabled(parents.pendingReference != nil)
            } else { Text("collections.parent.none").font(DaybookType.caption) }
        }
    }

    private func parentField(_ scope: CoreCollectionParentObservation) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { field(scope); button(.reparent, target: .name(parents.parentName), seen: scope).disabled(!canSet) }
            VStack(alignment: .leading) { field(scope); button(.reparent, target: .name(parents.parentName), seen: scope).disabled(!canSet) }
        }
    }

    private var canSet: Bool {
        canAct && parents.pendingReference == nil && !parents.parentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func field(_ scope: CoreCollectionParentObservation) -> some View {
        DaybookInputShell(kind: .editor, focused: parentFocused, leading: { EmptyView() }, field: {
            DaybookTextField(text: $parents.parentName, placeholder: L10n.string("collections.parent.name", locale: locale),
                focus: $parentFocused, onSubmit: {
                    if canSet { invoke(.reparent, target: .name(parents.parentName), seen: scope) }
                }, allowsShiftNewline: false)
                .accessibilityIdentifier("collections.parent.name")
        }, trailing: { EmptyView() })
    }

    private func children(_ relations: CollectionParentRelations, scope: CoreCollectionParentObservation) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            DaybookSectionHeader(title: "collections.parent.children", icon: "folder", count: relations.children.count)
            if relations.children.isEmpty {
                Text("collections.parent.children.empty").font(DaybookType.caption)
            }
            ForEach(relations.children, id: \.reference.object) { child in
                Button {
                    invoke(.openChild, target: .reference(child.reference.object), seen: scope, destination: child.reference)
                } label: {
                    Text(verbatim: child.title).lineLimit(2)
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .disabled(!canAct)
                .accessibilityIdentifier("collection.open-child." + child.reference.object.object.rawValue.uuidString)
            }
            if let cursor = relations.next {
                Button("collections.parent.action.children-more") {
                    workspace.invokeCollectionParent(.more, input: .init(owner: .reference(object), seen: scope, childCursor: cursor))
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(!canAct)
                    .accessibilityIdentifier("collection.children-more")
            }
        }
    }

    private func button(_ operation: CoreCollectionParentOperation, target: CollectionTargetLookup? = nil,
                        seen: CoreCollectionParentObservation? = nil) -> some View {
        Button(LocalizedStringKey(operation.titleKey)) { invoke(operation, target: target, seen: seen) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityIdentifier(operation.id)
            .disabled(!canAct)
    }

    private func invoke(_ operation: CoreCollectionParentOperation, target: CollectionTargetLookup? = nil,
                        seen: CoreCollectionParentObservation? = nil, destination: ObjectRevisionRef? = nil) {
        workspace.invokeCollectionParent(operation, input: .init(owner: .reference(object), target: target, seen: seen, destination: destination))
    }
}

struct CoreCollectionParentHistoryRows: View {
    let workspace: CoreWorkspaceSession
    let owner: ObjectRef
    let history: CollectionParentHistoryPage
    let parents: CoreCollectionParents
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if history.entries.isEmpty { Text("collections.parent.historyEmpty").font(DaybookType.caption) }
            ForEach(history.entries, id: \.request) { entry in
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    let key = entry.assignment.parent == nil ? "collections.parent.historyDetached" : "collections.parent.historyAssigned"
                    Text(LocalizedStringKey(key)).font(DaybookType.caption)
                    Text(verbatim: entry.request.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    Text(verbatim: entry.request.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                    Button("collections.parent.action.parent-resolve") {
                        workspace.invokeCollectionParent(.resolve, input: .init(request: entry.request))
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .disabled(busy || parents.pendingReference != nil)
                    .accessibilityIdentifier("collection.parent-resolve.history")
                }
            }
            if let next = history.next {
                Button("collections.parent.action.parent-history-more") {
                    workspace.invokeCollectionParent(.historyMore, input: .init(owner: .reference(owner), historyCursor: next))
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
                    .accessibilityIdentifier("collection.parent-history-more")
            }
        }
    }
}

struct CoreCollectionParentPending: View {
    let workspace: CoreWorkspaceSession
    let reference: CommitRequestRef
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("collections.parent.uncertain").font(DaybookType.caption)
            Text(verbatim: reference.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(verbatim: reference.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            HStack {
                Button("collections.parent.action.parent-resolve") {
                    workspace.invokeCollectionParent(.resolve, input: .init(request: reference))
                }.accessibilityIdentifier("collection.parent-resolve")
                Button("collections.parent.action.parent-retry") {
                    workspace.invokeCollectionParent(.retry, input: .init(request: reference))
                }.accessibilityIdentifier("collection.parent-retry")
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
        }
    }
}
