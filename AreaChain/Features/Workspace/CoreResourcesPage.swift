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
                    if resources.activeDraft != nil || workspace.resourceSourceReader != nil { editor }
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
        let gallery = workspace.resourceListImageGallery()
        return LazyVStack(alignment: .leading, spacing: DaybookSpacing.md) {
            DaybookSectionHeader(title: "resources.list", icon: "doc", count: resources.items.count)
            if resources.items.isEmpty { DaybookEmptyState(title: "resources.empty", compact: true, alignment: .leading) }
            ForEach(resources.items, id: \.metadata.reference.object) { item in
                VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                    Text(item.metadata.name).font(DaybookType.body).textSelection(.enabled)
                    if !item.metadata.notes.isEmpty { Text(item.metadata.notes).font(DaybookType.caption).textSelection(.enabled) }
                    metadata(item)
                    HStack {
                        Button("resources.action.edit") { workspace.invokeResource(.edit, input: .init(target: item.metadata.reference.object)) }
                        Button("resources.action.open") {
                            workspace.invokeResource(.open, input: .init(target: item.metadata.reference.object, imageGallery: gallery))
                        }
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).disabled(busy)
                }.padding(DaybookSpacing.sm).frame(maxWidth: .infinity, alignment: .leading).daybookSurface(.card)
            }
            if resources.next != nil {
                Button("core.task.more") { workspace.invokeResource(.more) }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
    }
}
