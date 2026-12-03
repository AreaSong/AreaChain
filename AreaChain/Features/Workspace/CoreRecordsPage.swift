import ApplicationCore
import CoreContracts
import SwiftUI

/// 记录页直接呈现聚合会话；选择和草稿由服务持有，页面只保留输入焦点。
struct CoreRecordsPage: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Bindable var records: CoreRecordSession
    @Environment(\.locale) private var locale
    @Environment(\.ordinaryLibraryWorkspace) private var ordinaryLibrary
    @State private var titleFocused = false
    @State private var dayFocused = false
    @State private var listDayText = ""
    @State private var listDayFocused = false

    init(workspace: CoreWorkspaceSession) {
        self.workspace = workspace
        records = workspace.records
    }

    private var editor: CoreDocumentEditorSession { records.activeDraft?.document ?? records.creator.document }
    private var isDirty: Bool { records.activeDraft?.isDirty ?? records.creator.isDirty }

    private var showsEditor: Bool {
        records.recycling.mode == .active && (records.activeDraft != nil || !records.isCreatorHeld)
    }

    var body: some View {
        DaybookPage(title: "window.diary", systemImage: "note.text", minWidth: 480, minHeight: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    CoreDashboardBackButton(workspace: workspace)
                    if records.recycling.isAvailable { scopeControls }
                    if showsEditor {
                        editorHeader
                        metadata
                        if let object = records.editing { workspace.tagControls(for: object, kind: .record) }
                    }
                    if workspace.tasks.messageKey != "records.list.refreshNeeded" {
                        Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                            .font(DaybookType.caption)
                            .foregroundStyle(DaybookPalette.text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("records.feedback")
                    }
                    if showsEditor { documentEditor }
                    retainedDrafts
                    pendingRequests
                    DaybookDivider()
                    recordList
                }
            }
        }
        .workspaceHeader(actions: [
            .init(id: "record.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise",
                  perform: { workspace.invokeRecord(.refresh) }),
            .init(id: "record.draft-new", title: "records.new", systemImage: "plus",
                  perform: { workspace.invokeRecord(.draftNew) })
        ])
        .onChange(of: editor.id) {
            titleFocused = false
            dayFocused = false
        }
        .onChange(of: records.listDay, initial: true) { _, day in
            listDayText = day.map(CoreRecordDates.key) ?? ""
        }
    }

    private var retainedDrafts: some View {
        ForEach(records.recycling.heldDrafts.sorted(by: { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }), id: \.self) { object in
            if let draft = records.retainedDrafts(object) {
                let ticket = CoreRecordRetainedDraftTicket(editor: draft.document.id, generation: draft.generation,
                    port: records.documentPortGeneration)
                let navigation = workspace.navigation.tabGeneration
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text("records.draft.retained").font(DaybookType.body)
                    Text(verbatim: draft.title).font(DaybookType.body)
                    Text(verbatim: draft.day).font(DaybookType.caption)
                    CoreDocumentEditor(editor: draft.document, actions: workspace.documentActions(draft.document, save: {}, discard: {}),
                        readOnly: true, allowsLocationOpen: false, showsBlockControls: false)
                    Button("content.draft.discard") {
                        guard navigation == workspace.navigation.tabGeneration else { return }
                        workspace.invokeRecord(.draftDiscard, input: .init(target: object, retainedDraft: ticket))
                    }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("records.retained-draft.discard")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("records.retained-draft")
            }
        }
    }

    private var scopeControls: some View {
        HStack(spacing: DaybookSpacing.sm) {
            Button("records.list.active") { workspace.invokeRecord(.list) }
                .buttonStyle(DaybookButtonStyle(records.recycling.mode == .active ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("records.mode.active")
                .accessibilityAddTraits(records.recycling.mode == .active ? [.isSelected] : [])
            Button("records.list.recycled") { workspace.invokeRecord(.list, input: .init(recycled: true)) }
                .buttonStyle(DaybookButtonStyle(records.recycling.mode == .recycled ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("records.mode.recycled")
                .accessibilityAddTraits(records.recycling.mode == .recycled ? [.isSelected] : [])
        }
    }

    private var editorStatus: LocalizedStringKey {
        if editor.pending != nil { return "records.pending" }
        if isDirty { return "records.editor.unsaved" }
        return records.activeDraft == nil ? "records.editor.ready" : "records.editor.saved"
    }

    private var editorHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
            Text(records.activeDraft == nil ? "records.editor.new" : "records.editor.editing")
                .font(DaybookType.title)
            Spacer(minLength: DaybookSpacing.sm)
            Text(editorStatus)
                .font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)
        }
        .accessibilityIdentifier("records.editor.status")
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text("records.title.optional").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            DaybookInputShell(kind: .editor, focused: titleFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: title, placeholder: L10n.string("records.title.optional", locale: locale),
                    focus: $titleFocused, onSubmit: save, allowsShiftNewline: false)
                    .accessibilityLabel(Text("records.title.optional"))
                    .accessibilityIdentifier("records.title")
            }, trailing: { EmptyView() })
            Text("records.day").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            DaybookInputShell(kind: .editor, focused: dayFocused, leading: { EmptyView() }, field: {
                DaybookTextField(text: day, placeholder: L10n.string("records.day", locale: locale),
                    focus: $dayFocused, onSubmit: save, allowsShiftNewline: false)
                    .accessibilityLabel(Text("records.day"))
                    .accessibilityIdentifier("records.day")
            }, trailing: { EmptyView() })
            Text("records.day.hint")
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let value = records.activeDraft?.baseline.metadata {
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    HStack {
                        Text("records.created")
                        Text(value.createdAt.value, style: .date)
                        Text(value.createdAt.value, style: .time)
                    }
                    HStack {
                        Text("records.modified")
                        Text(value.modifiedAt.value, style: .date)
                        Text(value.modifiedAt.value, style: .time)
                    }
                }
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
        }
    }

    private var documentEditor: some View {
        let current = editor
        let object = current.baseline.owner.object
        let submit = { workspace.invokeRecord(.draftSave, input: .init(target: object)) }
        return CoreDocumentEditor(editor: current, actions: workspace.documentActions(current,
            save: { _ = submit() }, discard: { workspace.invokeRecord(.draftDiscard, input: .init(target: object)) }))
            .background {
                if let ordinaryLibrary {
                    OrdinaryRecordSaveKey(library: ordinaryLibrary, workspace: workspace, editor: current, submit: submit)
                }
            }
            .id(current.id)
    }

    private var title: Binding<String> {
        if let draft = records.activeDraft { return Binding(get: { draft.title }, set: { draft.title = $0 }) }
        let draft = records.creator
        return Binding(get: { draft.title }, set: { draft.title = $0 })
    }

    private var day: Binding<String> {
        if let draft = records.activeDraft { return Binding(get: { draft.dayText }, set: { draft.dayText = $0 }) }
        let draft = records.creator
        return Binding(get: { draft.dayText }, set: { draft.dayText = $0 })
    }

    @ViewBuilder private var pendingRequests: some View {
        if !records.pendingReferences.isEmpty {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                DaybookSectionHeader(title: "records.pending", icon: "clock", count: records.pendingReferences.count)
                Text("records.pending.explanation")
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(records.pendingReferences.enumerated()), id: \.element) { index, object in
                    VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                        Text(L10n.format("records.pending.number", locale: locale, index + 1))
                            .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        Text(pendingTitle(object)).font(DaybookType.body).lineLimit(2)
                        if let summary = records.pendingBodySummary(object) {
                            Text(summary).font(DaybookType.caption).lineLimit(3).textSelection(.enabled)
                        }
                        HStack(spacing: DaybookSpacing.sm) {
                            Button("core.task.resolve") { workspace.invokeRecord(.resolve, input: .init(target: object)) }
                            Button("core.task.retry") { workspace.invokeRecord(.retry, input: .init(target: object)) }
                        }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    }
                    .padding(DaybookSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .daybookSurface(.card)
                }
            }
            .accessibilityIdentifier("records.pending")
        }
    }

    private var recordList: some View {
        LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "records.list", icon: "note.text")
            if records.recycling.mode == .active { recordDayFilter }
            if records.messageKey == "records.list.refreshNeeded" {
                Text("records.list.refreshNeeded")
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("records.list.feedback")
            }
            if records.visibleItems.isEmpty {
                DaybookEmptyState(title: listEmptyTitle,
                    systemImage: "note.text", compact: true, alignment: .leading)
            }
            ForEach(records.visibleItems, id: \.metadata.reference.object) { value in
                recordRow(value)
            }
            if records.recycling.mode == .recycled ? records.recycling.next != nil : records.listHasMore {
                Button("core.task.more") { workspace.invokeRecord(.more) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("records.more")
            }
        }
        .accessibilityIdentifier("records.list")
    }

    private var listEmptyTitle: LocalizedStringKey {
        if records.recycling.mode == .recycled { return "records.recycled.empty" }
        if !records.listItems.isEmpty { return "records.list.searchEmpty" }
        return records.listDay == nil ? "records.list.empty" : "records.list.dayEmpty"
    }

    private var recordDayFilter: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack(spacing: DaybookSpacing.sm) {
                DaybookInputShell(kind: .search, focused: listDayFocused, leading: { EmptyView() }, field: {
                    DaybookTextField(text: $listDayText, placeholder: L10n.string("records.list.dateField", locale: locale),
                        focus: $listDayFocused, onSubmit: applyListDay, allowsShiftNewline: false)
                        .accessibilityLabel(Text("records.list.dateField"))
                        .accessibilityIdentifier("records.list.dateField")
                }, trailing: { EmptyView() })
                Button("records.list.filter", action: applyListDay)
                    .disabled(listDayText.isEmpty)
                    .accessibilityIdentifier("records.list.filter")
                if records.listDay != nil {
                    Button("records.list.all") { workspace.invokeRecord(.list) }
                        .accessibilityIdentifier("records.list.all")
                }
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            HStack(spacing: DaybookSpacing.sm) {
                if let day = records.listDay {
                    Text(L10n.format("records.list.dateScope", locale: locale, CoreRecordDates.key(day)))
                } else {
                    Text("records.list.all")
                }
                Text(L10n.format("records.list.loaded", locale: locale, records.listItems.count))
            }
            .font(DaybookType.caption)
            .foregroundStyle(DaybookPalette.text.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("records.list.scope")
        }
    }

    private func applyListDay() {
        workspace.invokeRecord(.list, input: .init(fields: ["day": listDayText]))
    }

    private func recordRow(_ value: RecordAggregateSnapshot) -> some View {
        let object = value.metadata.reference.object
        let archived = value.metadata.isRecycled
        let selected = !archived && records.editing == object
        let input = CoreRecordActionInput(target: object, snapshot: value, generation: records.recycling.generation,
            portGeneration: records.documentPortGeneration)
        let tab = workspace.navigation.tabGeneration
        return HStack(spacing: DaybookSpacing.sm) {
            Button {
                guard workspace.navigation.tabGeneration == tab else { return }
                workspace.invokeRecord(archived ? .inspectRecycled : .open, input: input)
            } label: {
                HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                    Image(systemName: "note.text").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                        Text(CoreRecordSession.displayTitle(value)).font(DaybookType.body).lineLimit(2)
                        Text(CoreRecordDates.key(value.metadata.day))
                            .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                        if records.drafts[object]?.isDirty == true {
                            Text("records.editor.unsaved").font(DaybookType.caption)
                        }
                    }
                    Spacer(minLength: DaybookSpacing.sm)
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DaybookSpacing.sm)
                .daybookSurface(.row, isSelected: selected)
            }
            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier(archived ? "records.recycled.inspect" : "records.active.open")
            if records.recycling.isAvailable {
                Button(archived ? "records.action.restore" : "records.action.recycle") {
                    guard workspace.navigation.tabGeneration == tab else { return }
                    workspace.invokeRecord(archived ? .restore : .recycle, input: input)
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier(archived ? "records.recycled.restore" : "records.active.recycle")
            }
        }
    }

    private func pendingTitle(_ object: ObjectRef) -> String {
        if let metadata = records.pendingMetadata(object) {
            let title = metadata.title ?? L10n.string("content.untitled", locale: locale)
            return title + " · " + CoreRecordDates.key(metadata.day)
        }
        if object == records.creator.document.baseline.owner.object {
            return records.creator.title.isEmpty ? L10n.string("records.new", locale: locale) : records.creator.title
        }
        if let draft = records.drafts[object], !draft.title.isEmpty { return draft.title }
        if let value = records.items.first(where: { $0.metadata.reference.object == object }) {
            return CoreRecordSession.displayTitle(value)
        }
        return L10n.string("records.pending", locale: locale)
    }

    private func save() { workspace.invokeRecord(.draftSave, input: .init(target: editor.baseline.owner.object)) }
}
