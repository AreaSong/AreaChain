import ApplicationCore
import CoreContracts
import SwiftUI

/// 唯一资源页复用真实资源会话；资源只编辑元数据和字节来源，不伪造正文。
struct CoreResourcesPage: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    @State private var nameFocused = false
    @State private var notesFocused = false
    @State private var autocomplete = SyntaxAutocompleteState()

    private var resources: CoreResourceSession { workspace.resources! }
    private var object: ObjectRef? { resources.editing }
    private var busy: Bool { workspace.resourceWork != nil }
    private var name: Binding<String> {
        if let draft = resources.activeDraft { return .init(get: { draft.name }, set: { draft.name = $0 }) }
        let draft = resources.creator; return .init(get: { draft.name }, set: { draft.name = $0 })
    }
    private var notes: Binding<String> {
        if let draft = resources.activeDraft { return .init(get: { draft.notes }, set: { draft.notes = $0 }) }
        let draft = resources.creator; return .init(get: { draft.notes }, set: { draft.notes = $0 })
    }
    private var sourceName: String? { resources.activeDraft?.source?.filename ?? (object == nil ? resources.creator.source?.filename : nil) }

    var body: some View {
        DaybookPage(title: "resources.title", systemImage: "doc", minWidth: 480, minHeight: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    if resources.supportsRecycling { scopeControls }
                    if !resources.showsRecycled, resources.activeDraft != nil || (workspace.resourceSourceReader != nil && !resources.creatorIsHeld) { editor }
                    retainedDrafts
                    Text(verbatim: workspace.tasks.feedbackText(locale: locale)).font(DaybookType.caption)
                        .foregroundStyle(DaybookPalette.text.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("resources.feedback")
                    if let capture = workspace.capture { CoreCapturePanel(workspace: workspace, capture: capture) }
                    pending
                    DaybookDivider()
                    list
                }
            }
        }
        .workspaceHeader(actions: headerActions)
        .accessibilityIdentifier("resources.page")
    }

    private var scopeControls: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Button("resources.action.list-active") { workspace.invokeResource(.listActive) }
                .buttonStyle(DaybookButtonStyle(resources.showsRecycled ? .quiet : .active, size: .compact))
                .accessibilityIdentifier("resources.mode.active")
            Button("resources.action.list-recycled") { workspace.invokeResource(.listRecycled) }
                .buttonStyle(DaybookButtonStyle(resources.showsRecycled ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("resources.mode.recycled")
        }
    }

    @ViewBuilder private var retainedDrafts: some View {
        if resources.creatorIsHeld {
            let draft = resources.creator
            let ticket = draft.generation
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Text("resources.draft.retained").font(DaybookType.caption)
                Text(verbatim: draft.name).textSelection(.enabled)
                Text(verbatim: draft.notes).textSelection(.enabled)
                if let source = draft.source { Text(verbatim: source.filename).textSelection(.enabled) }
                Button("content.draft.discard") { workspace.invokeResource(.draftDiscard, input: .init(draftGeneration: ticket)) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
        ForEach(resources.heldDrafts.sorted { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }, id: \.self) { object in
            if let draft = resources.drafts[object] {
                let ticket = draft.generation
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text("resources.draft.retained").font(DaybookType.caption)
                    Text(verbatim: draft.name).textSelection(.enabled)
                    Text(verbatim: draft.notes).textSelection(.enabled)
                    if let source = draft.source { Text(verbatim: source.filename).textSelection(.enabled) }
                    Button("content.draft.discard") {
                        workspace.invokeResource(.draftDiscard, input: .init(target: object, draftGeneration: ticket))
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
            }
        }
    }

    private var headerActions: [WorkspaceHeaderAction] {
        var actions: [WorkspaceHeaderAction] = [
            .init(id: "resource.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise", perform: { workspace.invokeResource(.refresh) })
        ]
        if workspace.resourceSourceReader != nil {
            actions.append(.init(id: "resource.draft-new", title: "resources.new", systemImage: "plus",
                perform: { workspace.invokeResource(.draftNew) }))
        }
        return actions
    }

    @ViewBuilder private var editor: some View {
        Text(object == nil ? "resources.new" : "resources.editing").font(DaybookType.title)
        nameInput
        notesInput
        if workspace.resourceSourceReader != nil {
            HStack(spacing: DaybookSpacing.sm) {
                Button("resources.action.source") { workspace.invokeResource(.source, input: .init(target: object)) }
                if let sourceName { Text(sourceName).font(DaybookType.caption).textSelection(.enabled) }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        }
        if let saved = resources.activeDraft?.baseline {
            metadata(saved)
            workspace.tagControls(for: saved.metadata.reference.object, kind: .resource)
        }
        HStack(spacing: DaybookSpacing.sm) {
            Button("core.tasks.save", action: save).accessibilityIdentifier("resources.save")
            Button("content.draft.discard") { workspace.invokeResource(.draftDiscard, input: .init(target: object)) }
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
    }

    private var nameInput: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text("resources.name").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            DaybookInputShell(kind: .editor, focused: nameFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: name, placeholder: L10n.string("resources.name", locale: locale), focus: $nameFocused,
                    onSubmit: save, allowsShiftNewline: false).accessibilityLabel(Text("resources.name")).accessibilityIdentifier("resources.name")
            }, trailing: { EmptyView() })
        }
    }
    private var notesInput: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text("resources.notes").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            DaybookInputShell(kind: .editor, focused: notesFocused, leading: { EmptyView() }, field: {
                DaybookTextEditor(text: notes, focused: $notesFocused, placeholder: L10n.string("resources.notes", locale: locale),
                    autocomplete: autocomplete, availableTags: [], highlightsSyntax: false, onSubmit: save)
                    .accessibilityLabel(Text("resources.notes")).accessibilityIdentifier("resources.notes")
            }, trailing: { EmptyView() })
        }
    }
    private func save() { workspace.invokeResource(.draftSave, input: .init(target: object)) }
    private func metadata(_ value: ResourceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(value.content.filename).textSelection(.enabled)
            Text(ByteCountFormatter.string(fromByteCount: Int64(value.content.byteCount), countStyle: .file))
            Text(value.content.mediaType).textSelection(.enabled)
        }.font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
    }
    @ViewBuilder private var pending: some View {
        if resources.hasPendingRequests {
            DaybookSectionHeader(title: "records.pending", icon: "clock", count: resources.pendingReferences.count)
            ForEach(resources.pendingReferences, id: \.self) { target in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(resources.pendingMetadata(target)?.name ?? "↗")
                    HStack {
                        Button("core.task.resolve") { workspace.invokeResource(.resolve, input: .init(target: target)) }
                        Button("core.task.retry") { workspace.invokeResource(.retry, input: .init(target: target)) }
                        if resources.canAbandonPending(target) {
                            Button("resources.action.abandon") { workspace.invokeResource(.abandon, input: .init(target: target)) }
                        }
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
                }
            }
        }
    }
    private var list: some View {
        let images = workspace.resourceListImageGallery()
        let items = resources.showsRecycled ? resources.recycledItems : resources.items
        return LazyVStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "resources.list", icon: "doc", count: items.count)
            if items.isEmpty { DaybookEmptyState(title: "resources.empty", compact: true, alignment: .leading) }
            ForEach(items, id: \.metadata.reference.object) { item in
                resourceRow(item, images: images)
            }
            if (resources.showsRecycled ? resources.recycledNext : resources.next) != nil {
                Button("core.task.more") { workspace.invokeResource(resources.showsRecycled ? .recycledMore : .more) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
    }

    private func resourceRow(_ item: ResourceSnapshot, images: CoreResourceImageGallery?) -> some View {
        let input = CoreResourceActionInput(target: item.metadata.reference.object, lifecycleSnapshot: item, generation: resources.listGeneration)
        return VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(item.metadata.name).font(DaybookType.body).textSelection(.enabled)
            if !item.metadata.notes.isEmpty { Text(item.metadata.notes).font(DaybookType.caption).textSelection(.enabled) }
            metadata(item)
            HStack {
                if item.metadata.isRecycled {
                    Button("resources.action.inspect-recycled") { workspace.invokeResource(.inspect, input: input) }
                        .accessibilityIdentifier("resources.recycled.inspect")
                    Button("resources.action.restore") { workspace.invokeResource(.restore, input: input) }
                        .accessibilityIdentifier("resources.recycled.restore")
                } else {
                    Button("resources.action.edit") { workspace.invokeResource(.edit, input: input) }
                    Button("resources.action.open") {
                        workspace.invokeResource(.open, input: .init(target: item.metadata.reference.object, imageGallery: images))
                    }
                    if resources.supportsRecycling {
                        Button("resources.action.recycle") { workspace.invokeResource(.recycle, input: input) }
                            .accessibilityIdentifier("resources.active.recycle")
                    }
                }
            }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
        }.padding(DaybookSpacing.sm).frame(maxWidth: .infinity, alignment: .leading).daybookSurface(.card)
    }
}
