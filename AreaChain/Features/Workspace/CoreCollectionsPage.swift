import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

/// 手动集合在原工作台只保留这一页；成员沿原对象编辑和预览，不生成另一份正文。
struct CoreCollectionsPage: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var collections: CoreCollectionsSession
    @Environment(\.locale) private var locale
    @State private var creatorFocused = false
    private var busy: Bool { collections.work != nil }
    static var unavailable: some View {
        DaybookPage(title: "collections.title", systemImage: "folder") {
            Text("collections.unavailable").font(DaybookType.body)
        }
    }
    var body: some View {
        DaybookPage(title: "collections.title", systemImage: "folder", minWidth: 480, minHeight: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    Text("collections.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    Text(LocalizedStringKey(collections.messageKey)).font(DaybookType.caption).accessibilityIdentifier("collections.feedback")
                    CoreCommandFeedbackText(session: workspace.tasks, alongside: collections.messageKey)
                    if let parents = collections.parents, parents.messageKey != "collections.parent.ready",
                       parents.messageKey != collections.messageKey,
                       !(parents.pendingReference != nil && parents.messageKey == "collections.parent.uncertain") {
                        Text(LocalizedStringKey(parents.messageKey)).font(DaybookType.caption)
                            .accessibilityIdentifier("collections.parent.feedback")
                    }
                    if let parents = collections.parents, let reference = parents.pendingReference {
                        CoreCollectionParentPending(workspace: workspace, reference: reference, busy: parents.work != nil)
                    }
                    if let tombstone = collections.inspectedTombstone, collections.inspectionTab == workspace.navigation.tabGeneration {
                        inspection(tombstone)
                    } else {
                        DaybookSectionHeader(title: "collections.new", icon: "plus")
                        DaybookInputShell(kind: .editor, focused: creatorFocused, leading: { EmptyView() }, field: {
                            DaybookTextField(text: Binding(get: { collections.creator.title }, set: { collections.creator.title = $0 }),
                                placeholder: L10n.string("collections.name", locale: locale),
                                focus: $creatorFocused, onSubmit: {}, allowsShiftNewline: false).accessibilityIdentifier("collections.creator.title")
                        }, trailing: { EmptyView() })
                        if collections.supportsSmartCollections {
                            DaybookPicker("collections.kind", selection: Binding<CollectionKind>(
                                get: { collections.creator.query == nil ? .manual : .smart },
                                set: { kind in
                                    collections.creator.query = kind == .smart
                                        ? .init(library: workspace.library, text: "", localeIdentifier: workspace.searchLocaleIdentifier,
                                            types: CollectionSnapshot.smartTypes)
                                        : nil
                                }
                            ), options: [.init(.manual, "collections.kind.manual"), .init(.smart, "collections.kind.smart")])
                            .accessibilityIdentifier("collection.creator.kind").disabled(busy)
                            if collections.creator.query != nil {
                                CoreSmartCollectionFields(workspace: workspace,
                                    query: Binding(get: { collections.creator.query }, set: { collections.creator.query = $0 }),
                                    identifier: "collection.creator.query")
                            }
                        }
                        HStack {
                            button(collections.creator.query == nil ? .create : .createSmart,
                                input: .init(title: collections.creator.title, creator: true, query: collections.creator.query)).disabled(busy)
                            button(.discard, input: .init(target: .reference(collections.creator.object))).disabled(busy)
                        }
                        if let draft = collections.activeDraft {
                            CoreCollectionEditor(workspace: workspace, collections: collections, draft: draft)
                            workspace.tagControls(for: draft.baseline.reference.object, kind: .collection)
                        }
                        ForEach(collections.recycledDrafts, id: \.id) { draft in
                            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                                Text("collections.recycled.draft").font(DaybookType.caption)
                                Text(verbatim: draft.title).textSelection(.enabled)
                                button(.discard, input: .init(target: .reference(draft.baseline.reference.object)))
                            }.disabled(busy || collections.pending[draft.baseline.reference.object] != nil)
                        }
                        ForEach(collections.pendingReferences, id: \.self) { ref in
                            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                                Text("collections.uncertain").font(DaybookType.caption)
                                Text(ref.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                                Text(ref.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                                HStack { button(.resolve, input: .init(request: ref)); button(.retry, input: .init(request: ref)) }.disabled(busy)
                            }
                        }
                        if let parents = collections.parents, let owner = parents.historyOwner,
                           owner != collections.editing, let history = parents.history {
                            if let title = parents.historyTitle { Text(verbatim: title).font(DaybookType.body) }
                            CoreCollectionParentHistoryRows(workspace: workspace, owner: owner, history: history, parents: parents,
                                busy: busy || parents.work != nil)
                        }
                        DaybookDivider()
                        listControls
                        if collections.displayedItems.isEmpty {
                            DaybookEmptyState(title: collections.listMode == .active ? "collections.active.empty" : "collections.recycled.empty",
                                compact: true, alignment: .leading)
                        }
                        ForEach(collections.displayedItems, id: \.reference.object) { value in
                            collectionRow(value)
                        }
                        if collections.displayedNext != nil { button(.more).disabled(busy) }
                    }
                }.padding(DaybookSpacing.md)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("collections.page")
            .task(id: workspace.navigation.tabGeneration) {
                if collections.activeDraft?.baseline.query != nil, collections.work == nil {
                    workspace.smartCollectionSourceChanged()
                }
            }
            .onChange(of: collections.listMode) { _, mode in
                if mode == .active, collections.activeDraft?.baseline.kind == .smart, collections.smartSearch == nil {
                    workspace.smartCollectionSourceChanged()
                }
            }
    }

    private func inspection(_ value: CollectionSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "core.trash.inspect", icon: "folder")
            Text(verbatim: value.title).textSelection(.enabled)
            if value.kind == .smart { CoreSmartCollectionQuerySummary(workspace: workspace, value: value) }
            ForEach(value.members, id: \.id) { member in
                Text(verbatim: workspace.cachedReferenceDisplayTitle(member.target.object) ?? member.target.object.object.rawValue.uuidString)
                    .font(DaybookType.body)
            }
            if let parents = collections.parents {
                Button("collections.parent.action.parent-history") {
                    workspace.invokeCollectionParent(.history, input: .init(owner: .reference(value.reference.object)))
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .disabled(parents.work != nil)
                if parents.historyOwner == value.reference.object, let history = parents.history {
                    CoreCollectionParentHistoryRows(workspace: workspace, owner: value.reference.object, history: history, parents: parents,
                        busy: parents.work != nil)
                }
            }
        }
        .task(id: value.reference) { workspace.refreshCollectionTitles(value) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collections.recycled.inspection")
    }

    private var listControls: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Button("collections.active") { workspace.invokeCollection(.list, input: .init(mode: .active)) }
                .buttonStyle(DaybookButtonStyle(collections.listMode == .active ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("collections.mode.active")
                .accessibilityAddTraits(collections.listMode == .active ? [.isSelected] : [])
            Button("collections.recycled") { workspace.invokeCollection(.list, input: .init(mode: .recycled)) }
                .buttonStyle(DaybookButtonStyle(collections.listMode == .recycled ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("collections.mode.recycled")
                .accessibilityAddTraits(collections.listMode == .recycled ? [.isSelected] : [])
            Spacer()
            button(.list)
        }.disabled(busy)
    }

    @ViewBuilder private func collectionRow(_ value: CollectionSnapshot) -> some View {
        let target = CollectionTargetLookup.reference(value.reference.object)
        if value.isDeleted {
            HStack {
                Text(value.title)
                Spacer()
                badge(value)
                if let parents = collections.parents {
                    Button("collections.parent.action.parent-history") {
                        workspace.invokeCollectionParent(.history, input: .init(owner: target))
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy || parents.work != nil)
                        .accessibilityIdentifier("collection.parent-history.recycled")
                }
                button(.restore, input: .init(target: target, expectedRevision: value.reference.revision))
                    .disabled(busy || collections.pending[value.reference.object] != nil || collections.drafts[value.reference.object]?.isDirty == true)
            }
        } else {
            Button { workspace.invokeCollection(.open, input: .init(target: target)) } label: {
                HStack { Text(value.title); Spacer(); badge(value) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
        }
    }

    private func badge(_ value: CollectionSnapshot) -> some View {
        Group {
            if value.kind == .smart { Text("collections.kind.smart") }
            else { Text("\(value.members.count)") }
        }.font(DaybookType.caption)
    }

    private func button(_ operation: CoreCollectionOperation, input: CoreCollectionActionInput = .init()) -> some View {
        Button(LocalizedStringKey("collections.action." + operation.rawValue)) { workspace.invokeCollection(operation, input: input) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(operation.id)
    }
}
private struct CoreCollectionEditor: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var collections: CoreCollectionsSession
    @Bindable var draft: CoreCollectionEditDraft
    @Environment(\.locale) private var locale
    @State private var titleFocused = false
    @State private var memberFocused = false
    @State private var versionFocused = false
    private var busy: Bool { collections.work != nil || collections.pending[draft.baseline.reference.object] != nil }
    private var target: CollectionTargetLookup { .reference(draft.baseline.reference.object) }
    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookDivider()
            Text("collections.editing").font(DaybookType.title)
            field($draft.title, key: "collections.name", id: "collections.editor.title", focus: $titleFocused)
            if draft.baseline.kind == .smart {
                CoreSmartCollectionFields(workspace: workspace, query: $draft.query, identifier: "collection.editor.query").disabled(busy)
            }
            HStack { button(.save, input: .init(target: target)); button(.discard, input: .init(target: target)) }.disabled(busy)
            if draft.isDirty { Text("collections.dirty").font(DaybookType.caption) }
            if let parents = collections.parents { CoreCollectionParentDetails(workspace: workspace, collections: collections, parents: parents, draft: draft) }
            if draft.baseline.kind == .manual { manualMembers }
            else if let selected = collections.smartSearch, selected.snapshot.reference.object == draft.baseline.reference.object,
                    collections.listMode == .active {
                CoreSmartCollectionResults(workspace: workspace, selected: selected)
            }
            button(.delete, input: .init(target: target)).disabled(busy || draft.isDirty)
        }.task(id: draft.baseline.reference) { workspace.refreshCollectionTitles(draft.baseline) }
            .accessibilityElement(children: .contain).accessibilityIdentifier("collections.editor")
    }

    @ViewBuilder private var manualMembers: some View {
            Picker("collections.member.kind", selection: $collections.memberKind) {
                Text("collections.kind.task").tag("task"); Text("collections.kind.record").tag("record")
                Text("collections.kind.resource").tag("resource")
                if workspace.bookmarks != nil { Text("bookmarks.title").tag("bookmark") }
            }.pickerStyle(.segmented).disabled(busy).accessibilityIdentifier("collections.member.kind")
            field($collections.memberName, key: "collections.member.name", id: "collections.member.name", focus: $memberFocused)
            if collections.memberKind == "resource" {
                field($collections.memberVersion, key: "collections.member.version", id: "collections.member.version", focus: $versionFocused)
                Text("collections.resource.scope").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
            Button("collections.action.add") {
                do {
                    let member = try workspace.collectionMember(kind: collections.memberKind, name: collections.memberName,
                        version: collections.memberKind == "resource" && !collections.memberVersion.isEmpty ? collections.memberVersion : nil)
                    workspace.invokeCollection(.add, input: .init(target: target, memberTarget: member))
                } catch { workspace.tasks.reportFeedback("collections.failed") }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy || draft.isDirty)
                .accessibilityIdentifier("collection.add")
            ForEach(Array(draft.baseline.members.enumerated()), id: \.element.id) { index, member in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    HStack {
                        Image(systemName: memberIcon(member.target))
                        Text("\(index + 1). \(workspace.cachedReferenceDisplayTitle(member.target.object) ?? member.target.object.object.rawValue.uuidString)")
                            .font(DaybookType.body)
                    }
                    if case .resource(let ref) = member.target {
                        switch ref {
                        case .current: Text("collections.resource.current").font(DaybookType.caption)
                        case .fixed(let version):
                            Text("collections.resource.fixed").font(DaybookType.caption)
                            Text(version.contentRevision.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { actions(member, index: index) }
                        VStack(alignment: .leading) { actions(member, index: index) }
                    }.disabled(busy || draft.isDirty)
                }.accessibilityElement(children: .contain).accessibilityIdentifier("collection.member." + member.id.rawValue.uuidString)
            }
    }
    private func memberIcon(_ target: CollectionMemberTarget) -> String {
        switch target {
        case .task: "list.bullet"
        case .record: "note.text"
        case .resource: "doc"
        case .bookmark: "bookmark"
        }
    }
    @ViewBuilder private func actions(_ member: CollectionMember, index: Int) -> some View {
        button(.openMember, input: .init(target: target, member: member.id))
        Button("collections.up") { workspace.invokeCollection(.move, input: .init(target: target, member: member.id, position: index)) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(index == 0)
        Button("collections.down") { workspace.invokeCollection(.move, input: .init(target: target, member: member.id, position: index + 2)) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(index + 1 == draft.baseline.members.count)
        button(.remove, input: .init(target: target, member: member.id))
    }
    private func button(_ operation: CoreCollectionOperation, input: CoreCollectionActionInput) -> some View {
        Button(LocalizedStringKey("collections.action." + operation.rawValue)) { workspace.invokeCollection(operation, input: input) }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier(operation.id)
    }
    private func field(_ text: Binding<String>, key: String.LocalizationValue, id: String, focus: Binding<Bool>) -> some View {
        DaybookInputShell(kind: .editor, focused: focus.wrappedValue, leading: { EmptyView() }, field: {
            DaybookTextField(text: text, placeholder: L10n.string(key, locale: locale), focus: focus, onSubmit: {}, allowsShiftNewline: false)
                .accessibilityIdentifier(id)
        }, trailing: { EmptyView() })
    }
}
